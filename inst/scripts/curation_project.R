# Optional local SQLite store. Source this file into a private environment.
# Use a newly created project directory on a single machine. Only trusted
# local databases can provide typed R snapshots. JSONL input is always text.
scalar_sql <- function(con, sql) DBI::dbGetQuery(con, sql)[[1]][[1]]

sqlite_write <- function(con, expr) {
  # Retry acquisition only. Never replay an operation with an uncertain commit.
  for (attempt in 1:3) {
    ready <- tryCatch(
      {
        DBI::dbExecute(con, "BEGIN IMMEDIATE")
        TRUE
      },
      error = function(e) {
        if (attempt == 3L || !grepl("database is locked", conditionMessage(e), fixed = TRUE)) {
          stop(e)
        }
        FALSE
      }
    )
    if (ready) break
  }
  on.exit(if (RSQLite::sqliteIsTransacting(con)) DBI::dbRollback(con))
  value <- force(expr)
  DBI::dbCommit(con)
  value
}

check_sqlite_paths <- function(path) {
  # Different names for one writable file can use different WALs. Inspect
  # the links themselves so a dangling link cannot create a new target.
  paths <- paste0(path, c("", "-wal", "-shm", "-journal"))
  files <- fs::file_info(paths, follow = FALSE, fail = FALSE)
  if (any(files$type %in% "symlink") || any(files$hard_links > 1L, na.rm = TRUE)) {
    stop("Refusing linked database or journal paths")
  }
  paths
}

open_sqlite_store <- function(path, kind, create = FALSE, settings = NULL) {
  version <- if (kind == "local") 2L else 1L
  id <- switch(kind, cache = 17501L, project = 17502L, local = 11901L, stop("Unexpected database type"))
  if (kind == "cache" && (getRversion() < "4.5.0" || !"zstd" %in% names(extSoftVersion()))) {
    stop("SQLite lookup blocks require R with Zstandard support")
  }
  if (numeric_version(RSQLite::rsqliteVersion()[["library"]]) < "3.51.3") {
    stop("Require the WAL-reset fix")
  }
  if (create) {
    # Reserve the name across the existence check and schema commit. Opening a
    # fresh main file can otherwise discard a stopped writer's recoverable WAL.
    lock <- paste0(path, ".creating")
    if (!dir.create(lock, mode = "0700", showWarnings = FALSE)) {
      stop("Database initialization path unavailable or already reserved")
    }
    on.exit(unlink(lock, recursive = TRUE, expand = FALSE))
  }
  paths <- check_sqlite_paths(path)
  if (create && any(file.exists(paths))) {
    stop("Use a fresh path. Preserve existing database files and journals for recovery.")
  }
  if (!create && (!file.exists(path) || !isTRUE(file.size(path) > 0))) {
    stop("Database does not exist or is empty")
  }
  con <- DBI::dbConnect(
    RSQLite::SQLite(),
    dbname = path,
    synchronous = "full",
    flags = if (create) RSQLite::SQLITE_RWC else RSQLite::SQLITE_RW
  )
  ready <- FALSE
  on.exit(if (!ready) DBI::dbDisconnect(con), add = TRUE, after = FALSE)
  RSQLite::sqliteSetBusyHandler(con, 125L)
  DBI::dbExecute(con, "PRAGMA foreign_keys = ON")
  if (create) {
    stopifnot(scalar_sql(con, "PRAGMA journal_mode = WAL") == "wal")
    sqlite_write(con, {
      DBI::dbExecute(con, sprintf("PRAGMA application_id = %d", id))
      DBI::dbExecute(con, sprintf("PRAGMA user_version = %d", version))
      if (kind == "cache") {
        create_lookup_tables(con)
      } else {
        create_project_tables(con)
        if (kind == "local") {
          create_run_catalog(con)
          DBI::dbExecute(con, "UPDATE project SET settings=? WHERE id=1", params = list(settings))
        }
      }
    })
  }
  stopifnot(
    scalar_sql(con, "PRAGMA application_id") == id,
    scalar_sql(con, "PRAGMA user_version") == version,
    scalar_sql(con, "PRAGMA journal_mode") == "wal",
    scalar_sql(con, "PRAGMA synchronous") == 2L,
    scalar_sql(con, "PRAGMA foreign_keys") == 1L,
    scalar_sql(con, "PRAGMA quick_check") == "ok"
  )
  # Verify the entire decision log on reconnect, outside any writer lock.
  if (!create && kind != "cache") {
    store_history(con)
  }
  if (kind == "cache") {
    attr(con, "concert_lookup_pid") <- Sys.getpid()
    attr(con, "concert_lookup_path") <- normalizePath(path, mustWork = TRUE)
  }
  ready <- TRUE
  con
}

# Check before the first SQLite call, including for callbacks already installed
# by a parent process. A child must open its own connection.
check_lookup_process <- function(con) {
  if (!identical(attr(con, "concert_lookup_pid", exact = TRUE), Sys.getpid())) {
    stop("Open the lookup store in the current process")
  }
}

create_lookup_tables <- function(con) {
  DBI::dbExecute(
    con,
    "CREATE TABLE blocks (
    id INTEGER PRIMARY KEY, batch INTEGER NOT NULL, payload BLOB NOT NULL, checksum TEXT NOT NULL
  ) STRICT"
  )
  DBI::dbExecute(
    con,
    "CREATE TABLE answers (
    source TEXT NOT NULL, query TEXT NOT NULL, block_id INTEGER NOT NULL REFERENCES blocks,
    PRIMARY KEY(source, query)
  ) STRICT, WITHOUT ROWID"
  )
  DBI::dbExecute(con, "CREATE INDEX by_block ON answers(block_id)")
}

# Index small groups of responses. Keep nested, typed multi-candidate records
# together. The source is the release's source/context filename, including its hash.
cache_write <- function(con, path, queried, rows, invalidate = character()) {
  check_lookup_process(con)
  if (is.null(path) || (!length(queried) && !length(invalidate))) {
    return(invisible(NULL))
  }
  source <- basename(path)
  queries <- unique(queried)
  which_block <- (seq_along(queries) - 1L) %/% 256L + 1L
  keys <- split(queries, which_block)
  # A key with no responses is a confirmed miss. Failed queries have no entry.
  index <- match(rows$.query, queries)
  indices <- split(seq_along(index), factor(which_block[index], levels = seq_along(keys)))
  blobs <- Map(
    function(batch, pos) {
      record <- list(source = source, queries = batch, pos = pos, rows = if (length(pos)) rows[pos, , drop = FALSE])
      memCompress(serialize(record, NULL), "zstd")
    },
    keys,
    indices
  )
  hashes <- vapply(blobs, digest::digest, character(1), algo = "sha256", serialize = FALSE)
  sqlite_write(con, {
    if (length(invalidate)) {
      DBI::dbExecute(
        con,
        "DELETE FROM answers WHERE source = ? AND query = ?",
        params = list(rep_len(source, length(invalidate)), invalidate)
      )
    }
    if (length(queries)) {
      base <- scalar_sql(con, "SELECT COALESCE(MAX(id), 0) FROM blocks")
      DBI::dbExecute(
        con,
        "INSERT INTO blocks VALUES (?, ?, ?, ?)",
        params = list(base + seq_along(blobs), rep_len(base, length(blobs)), unname(blobs), unname(hashes))
      )
      DBI::dbExecute(
        con,
        "INSERT INTO answers VALUES (?, ?, ?)
        ON CONFLICT(source, query) DO UPDATE SET block_id = excluded.block_id",
        params = list(rep_len(source, length(queries)), queries, base + which_block)
      )
    }
    DBI::dbExecute(con, "DELETE FROM blocks WHERE NOT EXISTS (SELECT 1 FROM answers WHERE block_id = blocks.id)")
  })
  invisible(NULL)
}

cache_read <- function(con, path, queries = NULL, refresh = FALSE) {
  check_lookup_process(con)
  empty <- list(queried = character(), rows = NULL)
  if (is.null(path) || !is.null(queries) && !length(queries)) {
    return(empty)
  }
  if (!is.null(queries) && isTRUE(refresh)) {
    cache_write(con, path, character(), NULL, invalidate = queries)
    return(empty)
  }
  source <- basename(path)
  sql <- "SELECT query, block_id FROM answers WHERE source = ?"
  args <- list(source)
  if (!is.null(queries)) {
    sql <- paste(sql, "AND query IN (SELECT value FROM json_each(?))")
    args[[2]] <- as.character(jsonlite::toJSON(queries))
  }
  DBI::dbWithTransaction(con, {
    keys <- DBI::dbGetQuery(con, sql, params = args)
    if (nrow(keys)) {
      chunks <- DBI::dbGetQuery(
        con,
        "SELECT * FROM blocks WHERE id IN (SELECT value FROM json_each(?)) ORDER BY id",
        params = list(as.character(jsonlite::toJSON(unique(keys$block_id))))
      )
    }
  })
  if (!nrow(keys)) {
    return(empty)
  }
  stopifnot(setequal(keys$block_id, chunks$id))
  wanted <- split(keys$query, factor(keys$block_id, levels = chunks$id))
  frames <- lapply(seq_len(nrow(chunks)), function(i) {
    bytes <- chunks$payload[[i]]
    if (digest::digest(bytes, algo = "sha256", serialize = FALSE) != chunks$checksum[i]) {
      stop("Bad cache checksum")
    }
    item <- unserialize(memDecompress(bytes, "zstd"))
    stopifnot(identical(item$source, source), all(wanted[[i]] %in% item$queries))
    keep <- which(item$rows$.query %in% wanted[[i]])
    list(pos = item$pos[keep], rows = if (length(keep)) item$rows[keep, , drop = FALSE])
  })
  rows <- do.call(concert:::bind_lookup_rows, lapply(frames, "[[", "rows"))
  if (NROW(rows) && length(frames) > 1L) {
    pos <- lapply(frames, "[[", "pos")
    ord <- order(rep(chunks$batch, lengths(pos)), unlist(pos, use.names = FALSE))
    rows <- rows[ord, , drop = FALSE]
  }
  list(queried = if (is.null(queries)) keys$query else intersect(queries, keys$query), rows = if (NROW(rows)) rows)
}

# Keep the batch checksum. The shared evidence lives in SQLite for this connection.
# Verify the stored answers before reusing a checkpoint based on local ties.
lookup_checksums <- function(con, shared_dir) {
  batch <- unname(tools::md5sum(file.path(shared_dir, "lookups.rds")))
  path <- concert:::chemical_cache_path("search_equal_by_query")
  if (is.null(path)) {
    return(batch)
  }
  evidence <- cache_read(con, path)
  shared <- if (length(evidence$queried)) digest::digest(evidence, "sha256") else NA_character_
  c(shared, batch)
}

# Cached answers are replaceable. A failed read or write disables this
# connection for the remainder of the scope. Benchmarks use strict mode.
lookup_methods <- function(con, allow_bypass) {
  disabled <- FALSE
  access <- function(expr, skipped) {
    if (!allow_bypass) {
      return(force(expr))
    }
    if (disabled) {
      return(skipped)
    }
    tryCatch(force(expr), error = function(e) {
      disabled <<- TRUE
      warning("Lookup cache disabled for this run. Requests will continue without it.", call. = FALSE)
      skipped
    })
  }
  list(
    worker = list(path = attr(con, "concert_lookup_path", exact = TRUE), allow_bypass = allow_bypass),
    read_chemical_cache = function(path, queries = NULL, refresh = concert:::.lookup_cache$refresh) {
      access(cache_read(con, path, queries, refresh), list(queried = character(), rows = NULL))
    },
    checkpoint_chemicals = function(path, queried, rows, invalidate = character()) {
      access(cache_write(con, path, queried, rows, invalidate), invisible(NULL))
    },
    search_evidence_checksums = function(shared_dir) {
      # After bypass, an unverified cache cannot identify a reusable checkpoint.
      access(lookup_checksums(con, shared_dir), project_request())
    }
  )
}

with_lookup_store <- function(con, code, allow_bypass = TRUE) {
  check_lookup_process(con)
  stopifnot(scalar_sql(con, "PRAGMA application_id") == 17501L)
  withr::local_options(list(concert.lookup_store = lookup_methods(con, allow_bypass)))
  force(code)
}

create_project_tables <- function(con) {
  DBI::dbExecute(
    con,
    "CREATE TABLE project (
    id INTEGER PRIMARY KEY CHECK(id=1), revision INTEGER NOT NULL, run TEXT NOT NULL,
    checkpoint INTEGER NOT NULL, settings TEXT NOT NULL CHECK(json_valid(settings))
  ) STRICT"
  )
  DBI::dbExecute(con, "INSERT INTO project VALUES (1, 0, 'initial', 0, '{}')")
  DBI::dbExecute(
    con,
    "CREATE TABLE events (
    revision INTEGER PRIMARY KEY, request TEXT NOT NULL UNIQUE, run TEXT NOT NULL,
    payload TEXT NOT NULL CHECK(json_valid(payload)), checksum TEXT NOT NULL
  ) STRICT"
  )
}

store_head <- function(con) {
  sql <- "SELECT revision, run, checkpoint, settings FROM project
     WHERE id=1 AND checkpoint=revision AND revision=(SELECT coalesce(max(revision), 0) FROM events)"
  local <- scalar_sql(con, "PRAGMA application_id") == 11901L
  if (local) {
    # Check the current pointer in the same read as the revision. An old
    # completed run can remain current across any number of subsequent edits.
    sql <- paste(
      sql,
      "AND (run='initial' OR EXISTS (
      SELECT 1 FROM jobs WHERE run_id=project.run AND status='advanced' AND revision<=project.revision))
      AND NOT EXISTS (SELECT 1 FROM jobs WHERE prior=project.run AND status='advanced')"
    )
  }
  state <- DBI::dbGetQuery(con, sql)
  if (nrow(state) != 1L) {
    stop("Incomplete history")
  }
  if (local) {
    config <- jsonlite::parse_json(state$settings)
    if (!identical(config$checksum, event_checksum(0L, config$id, config$source, ""))) {
      stop("Project settings mismatch")
    }
  }
  state
}

# Use CONCERT's own selector, evidence, and validation rules before taking a lock.
prepare_event <- function(df, choice, actor) {
  concert::apply_identity_decisions(list(resolution_state = df), list(choice))
  reviewed_record(df, concert:::gui_identity_row(df, choice$selector), choice, actor)
}

reviewed_record <- function(df, row, choice, actor) {
  choice$evidence <- concert:::identity_evidence_snapshot(df, row)
  choice$recorded_by <- concert:::ledger_who(actor)
  choice$recorded_at <- concert:::ledger_now()
  enc2utf8(concert:::ledger_json(choice))
}

event_checksum <- function(revision, request, run, payload) {
  digest::digest(list(revision, request, run, enc2utf8(payload)), "sha256")
}

verify_event_checksums <- function(events) {
  if (nrow(events)) {
    checks <- mapply(event_checksum, events$revision, events$request, events$run, events$payload, USE.NAMES = FALSE)
    if (!identical(events$checksum, checks)) stop("Decision checksum mismatch")
  }
}

# Under the writer lock, verify the indexed head before moving either
# pointer. A later commit must not cover an inconsistent checkpoint.
verify_store_head <- function(con) {
  stopifnot(RSQLite::sqliteIsTransacting(con))
  store_head(con)
  verify_event_checksums(DBI::dbGetQuery(con, "SELECT * FROM events ORDER BY revision DESC LIMIT 1"))
}

stage_choice <- function(con, previous, request, payload, hash) {
  verify_store_head(con)
  found <- DBI::dbGetQuery(con, "SELECT * FROM events WHERE request=?", params = list(request))
  rev <- previous$revision + 1L
  if (nrow(found)) {
    if (
      !identical(found$revision, rev) ||
        !identical(found$run, previous$run) ||
        !identical(found$checksum, hash) ||
        !identical(found$payload, payload)
    ) {
      stop("Request id reused")
    }
    return(found$revision)
  }
  changed <- DBI::dbExecute(
    con,
    "UPDATE project SET revision=?, checkpoint=? WHERE id=1 AND revision=? AND run=? AND settings=?",
    params = list(rev, rev, previous$revision, previous$run, previous$settings)
  )
  if (changed != 1L) {
    stop("Stale edit. Reload the current evidence.")
  }
  DBI::dbExecute(
    con,
    "INSERT INTO events VALUES (?, ?, ?, ?, ?)",
    params = list(rev, request, previous$run, payload, hash)
  )
  rev
}

save_choice <- function(con, previous, request, payload) {
  # Force the prepared record before BEGIN, including any service validation.
  hash <- event_checksum(previous$revision + 1L, request, previous$run, payload)
  sqlite_write(con, stage_choice(con, previous, request, payload, hash))
}

read_store <- function(con) {
  DBI::dbWithTransaction(con, {
    state <- store_head(con)
    events <- DBI::dbGetQuery(con, "SELECT * FROM events ORDER BY revision")
  })
  if (nrow(events) != state$revision || !identical(events$revision, seq_len(nrow(events)))) {
    stop("Incomplete history")
  }
  verify_event_checksums(events)
  list(head = state, events = events)
}

store_history <- function(con) read_store(con)$events$payload

create_run_catalog <- function(db) {
  DBI::dbExecute(
    db,
    "CREATE TABLE jobs (
    run_id TEXT PRIMARY KEY, path TEXT NOT NULL UNIQUE, prior TEXT NOT NULL, revision INTEGER NOT NULL,
    status TEXT NOT NULL CHECK(status IN ('building','advanced','reconcile')),
    sha256 TEXT, content TEXT, CHECK((status='building') = (sha256 IS NULL))
  ) STRICT"
  )
  DBI::dbExecute(db, "CREATE UNIQUE INDEX run_successor ON jobs(prior) WHERE status='advanced'")
}

start_run_job <- function(db, id, path, expected = NULL, content = NA_character_) {
  sqlite_write(db, {
    head <- store_head(db)
    if (!is.null(expected) && !identical(head, expected)) {
      stop("Stale project revision")
    }
    # A worker may die with a sealed file but before recording its
    # receipt. Only reconstruct an identical job on its original base.
    existing <- DBI::dbGetQuery(db, "SELECT * FROM jobs WHERE run_id=?", params = list(id))
    if (nrow(existing)) {
      if (
        is.null(expected) ||
          !identical(existing$path, path) ||
          !identical(existing$prior, head$run) ||
          !identical(existing$revision, head$revision) ||
          !identical(existing$content, content)
      ) {
        stop("Conflicting project job")
      }
    } else {
      DBI::dbExecute(
        db,
        "INSERT INTO jobs SELECT ?, ?, run, revision, 'building', NULL, ? FROM project WHERE id=1",
        params = list(id, path, content)
      )
    }
    head$revision
  })
}

register_run_snapshot <- function(db, receipt) {
  # Re-open and verify on disk before trying to lock the project.
  checked <- verify_snapshot(receipt$path, receipt$content)
  if (!identical(checked, receipt)) {
    stop("Snapshot receipt changed")
  }
  path <- checked$path
  local <- scalar_sql(db, "PRAGMA application_id") == 11901L
  if (local) {
    name <- project_run_name(checked$run_id)
    if (!identical(path, file.path(dirname(DBI::dbGetInfo(db)$dbname), name))) {
      stop("Unexpected run path")
    }
    path <- name
  }
  sqlite_write(db, {
    verify_store_head(db)
    job <- DBI::dbGetQuery(
      db,
      "SELECT * FROM jobs WHERE run_id=? AND path=? AND revision=?",
      params = list(checked$run_id, path, checked$revision)
    )
    if (nrow(job) != 1L || (local && !identical(job$content, checked$content))) {
      stop("Unexpected job")
    }
    status <- job$status
    if (status == "building") {
      advanced <- snapshot_eligible(checked) &&
        DBI::dbExecute(
          db,
          "UPDATE project SET run=? WHERE id=1 AND run=? AND revision=?",
          params = list(checked$run_id, job$prior, job$revision)
        ) ==
          1L
      status <- if (advanced) "advanced" else "reconcile"
      DBI::dbExecute(
        db,
        "UPDATE jobs SET status=?, sha256=? WHERE run_id=?",
        params = list(status, checked$sha256, checked$run_id)
      )
    } else if (job$sha256 != checked$sha256) {
      stop("Conflicting prior registration")
    }
    status
  })
}


# A directory belongs to exactly one logical input. Each opener supplies the
# expected source name, and each process owns a separate connection.
open_curation_project <- function(path, source, recorded_by, create = FALSE) {
  actor <- concert:::ledger_who(recorded_by)
  stopifnot(is.character(source), length(source) == 1L, !is.na(source), nzchar(source), source == basename(source))
  if (create && !dir.create(path, mode = "0700", showWarnings = FALSE)) {
    stop("Create the project at a fresh local directory")
  }
  if (!dir.exists(path)) {
    stop("Project directory does not exist")
  }
  path <- normalizePath(path, mustWork = TRUE)
  settings <- NULL
  if (create) {
    id <- digest::digest(list(path, Sys.time(), Sys.getpid(), tempfile()), "sha256")
    settings <- concert:::ledger_json(list(id = id, source = source, checksum = event_checksum(0L, id, source, "")))
  }
  con <- open_sqlite_store(file.path(path, "state.sqlite"), "local", create, settings)
  ready <- FALSE
  on.exit(if (!ready) DBI::dbDisconnect(con))
  config <- jsonlite::parse_json(store_head(con)$settings)
  if (!identical(config$source, source)) {
    stop("Project source or settings mismatch")
  }
  project <- list(db = con, path = path, id = config$id, source = source, actor = actor, pid = Sys.getpid())
  ready <- TRUE
  project
}

project_db <- function(project) {
  if (!identical(project$pid, Sys.getpid()) || !DBI::dbIsValid(project$db)) {
    stop("Open this project in the current process")
  }
  project$db
}

close_curation_project <- function(project) DBI::dbDisconnect(project_db(project))

# Small, typed configuration snapshots retain order, classes, NA and empty
# tables across R versions. They are read only from this private checked log.
pack_settings <- function(fields) {
  jsonlite::base64_enc(memCompress(serialize(fields, NULL, version = 3L), "gzip"))
}

unpack_settings <- function(text) {
  unserialize(memDecompress(jsonlite::base64_dec(text), "gzip"))
}

project_view <- function(project) {
  log <- read_store(project_db(project))
  events <- lapply(log$events$payload, jsonlite::parse_json, simplifyVector = FALSE)
  fields <- list()
  for (event in events) {
    if (!identical(event$project, project$id)) {
      stop("Unexpected project history")
    }
    if (!is.null(event$fields)) {
      changes <- unpack_settings(event$fields)
      if (!event$action %in% c("checkpoint", "import")) {
        validate_project_fields(changes)
      }
      fields[names(changes)] <- changes
    }
  }
  records <- as.character(unlist(lapply(events, "[[", "records"), use.names = FALSE))
  list(id = project$id, head = log$head, fields = fields, records = records)
}

# Do not commit executable overrides or unusable mappings. Reuse the
# release's own evidence, validation and override contracts.
validate_project_fields <- function(fields) {
  allowed <- c(
    "flags",
    "flag_inputs",
    "review_overrides",
    "review_decision_evidence",
    "candidate_validation",
    "unit_map",
    "corrections",
    "media_map"
  )
  if (
    !is.list(fields) ||
      anyDuplicated(names(fields)) ||
      (length(fields) && is.null(names(fields))) ||
      !all(names(fields) %in% allowed)
  ) {
    stop("Unsupported project setting")
  }
  required <- list(
    flags = c("original_row_id", "row_flag", "row_flag_reason"),
    flag_inputs = c("name", "flag"),
    unit_map = c("from_unit", "to_unit", "multiplier"),
    corrections = c("pattern", "replacement"),
    media_map = c("term", "canonical")
  )
  for (field in intersect(names(required), names(fields))) {
    value <- fields[[field]]
    if (is.null(value)) {
      next
    }
    if (
      !is.data.frame(value) ||
        anyDuplicated(names(value)) ||
        !all(required[[field]] %in% names(value)) ||
        !all(vapply(value, is.atomic, logical(1)))
    ) {
      stop("Invalid project table: ", field)
    }
  }
  flags <- fields$flags
  if (!is.null(flags)) {
    keys <- setdiff(names(flags), c("row_flag", "row_flag_reason"))
    if (
      length(keys) < 2L ||
        anyNA(flags$original_row_id) ||
        !all(flags$row_flag %in% concert:::valid_row_flags()) ||
        anyDuplicated(flags[keys])
    ) {
      stop("Invalid project flag scope or value")
    }
  }
  if (!is.null(fields$review_overrides)) {
    concert:::validate_review_override_spec(fields$review_overrides)
  }
  if (!is.null(fields$review_decision_evidence)) {
    concert:::validate_review_evidence(fields$review_decision_evidence)
  }
  if (!is.null(fields$candidate_validation)) {
    concert:::normalize_review_validation(fields$candidate_validation)
  }
  invisible(TRUE)
}

# Prepare once. A retry uses exactly these bytes and the original base revision.
project_event <- function(project, view, action, reason, request, fields = NULL, records = NULL) {
  stopifnot(
    identical(project$id, view$id),
    is.character(request),
    length(request) == 1L,
    !is.na(request),
    nzchar(trimws(request)),
    is.character(reason),
    length(reason) == 1L,
    !is.na(reason),
    nzchar(trimws(reason))
  )
  event <- list(
    project = project$id,
    source = project$source,
    input = view$fields$checkpoint$sha256,
    action = action,
    reason = reason,
    recorded_by = project$actor,
    recorded_at = concert:::ledger_now()
  )
  if (length(fields)) {
    if (!action %in% c("checkpoint", "import")) {
      validate_project_fields(fields)
    }
    event$fields <- pack_settings(fields)
  }
  if (length(records)) {
    event$records <- as.list(unname(records))
  }
  list(id = project$id, head = view$head, request = request, payload = enc2utf8(concert:::ledger_json(event)))
}

commit_project_event <- function(project, event) {
  stopifnot(identical(event$id, project$id))
  save_choice(project_db(project), event$head, event$request, event$payload)
}

project_request <- function() digest::digest(list(Sys.getpid(), Sys.time(), tempfile()), "sha256")

project_checkpoint <- function(
  project,
  view,
  input,
  tags,
  accept_changed = FALSE,
  source = basename(input),
  sheet = NULL
) {
  if (!identical(source, project$source)) {
    stop("Unexpected project source")
  }
  tags <- unlist(tags, use.names = TRUE)
  tags <- tags[!is.na(tags) & nzchar(tags)]
  if (!length(tags) || is.null(names(tags)) || anyDuplicated(names(tags))) {
    stop("Expected named project tags")
  }
  checkpoint <- list(sha256 = digest::digest(file = input, algo = "sha256"), tags = tags[order(names(tags))])
  # Recorded only when it is not the workbook's first sheet, which is what
  # projects made before this field always read
  if (tolower(tools::file_ext(input)) %in% c("xlsx", "xls")) {
    info <- concert:::excel_sheet_info(input)
    sheet <- concert:::resolve_excel_sheet(info, sheet)
    checkpoint$sheet <- if (!identical(sheet, info$name[[1]])) sheet
  }
  previous <- view$fields$checkpoint
  if (identical(previous, checkpoint)) {
    return(view)
  }
  if (!is.null(previous) && !isTRUE(accept_changed)) {
    stop("Input, sheet or tags changed. Review the new source before accepting a new checkpoint.")
  }
  event <- project_event(
    project,
    view,
    "checkpoint",
    "Source and column tags",
    project_request(),
    fields = list(checkpoint = checkpoint)
  )
  revision <- commit_project_event(project, event)
  view$head$revision <- view$head$checkpoint <- revision
  view$fields$checkpoint <- checkpoint
  view
}

project_choices <- function(view) {
  concert:::live_identity_decisions(concert:::parse_identity_records(view$records))
}

project_replay <- function(view, df, on_drift = "stop") {
  concert::apply_identity_decisions(list(resolution_state = df), project_choices(view), on_drift = on_drift)
}

# Keep application validation and evidence capture outside the writer lock.
# Call commit_project_event() with the same prepared event after an uncertain commit.
project_decision <- function(project, view, df, choice, request = project_request(), fields = NULL) {
  if (is.null(view$fields$checkpoint)) {
    stop("Review the input before recording a decision")
  }
  if (identical(choice$action, "withdraw")) {
    keys <- vapply(project_choices(view), function(x) concert:::ledger_key(x$selector), character(1))
    if (!concert:::ledger_key(choice$selector) %in% keys) {
      stop("Nothing to withdraw")
    }
    line <- concert:::ledger_json(list(
      selector = choice$selector,
      action = "withdraw",
      reason = choice$reason,
      recorded_by = project$actor,
      recorded_at = concert:::ledger_now()
    ))
  } else {
    line <- prepare_event(df, choice, project$actor)
  }
  project_event(project, view, choice$action, choice$reason, request, fields, line)
}

# An extending ledger may revise a previous choice. For a fork, accept only
# independent selectors. A shorter, older export must never remove a decision.
merge_project_records <- function(existing, incoming) {
  common <- min(length(existing), length(incoming))
  shared <- seq_len(common)
  mismatch <- which(existing[shared] != incoming[shared])
  if (!length(mismatch)) {
    return(incoming[seq_along(incoming) > common])
  }
  if (all(incoming %in% existing)) {
    return(character())
  }
  after <- function(x) x[seq_along(x) >= mismatch[1]]
  keys <- function(x) {
    vapply(concert:::parse_identity_records(x), function(d) concert:::ledger_key(d$selector), character(1))
  }
  extra <- after(incoming)
  overlap <- keys(extra) %in% keys(after(existing))
  if (any(overlap & !extra %in% existing)) {
    stop("Conflicting project decisions. Review and merge the ledger first.")
  }
  extra[!overlap]
}

import_project_decisions <- function(project, view, df, from) {
  if (is.null(view$fields$checkpoint)) {
    stop("Review the input before importing decisions")
  }
  if (is.list(from)) {
    incoming <- unname(vapply(from, concert:::ledger_json, character(1)))
  } else {
    stopifnot(is.character(from), length(from) == 1L, file.exists(from))
    incoming <- readLines(from, encoding = "UTF-8", warn = FALSE)
    incoming <- incoming[nzchar(trimws(incoming))]
  }
  incoming <- enc2utf8(incoming)
  records <- concert:::parse_identity_records(incoming)
  for (d in records) {
    if (
      !length(d$selector) ||
        anyDuplicated(names(d$selector)) ||
        !"original_row_id" %in% names(d$selector) ||
        length(d$action) != 1L ||
        !d$action %in% c("accept", "retain_unresolved", "withdraw") ||
        !is.character(d$reason) ||
        length(d$reason) != 1L ||
        is.na(d$reason) ||
        !nzchar(trimws(d$reason))
    ) {
      stop("Malformed decision history")
    }
  }
  extra <- merge_project_records(view$records, incoming)
  if (!length(extra)) {
    return(view)
  }
  candidate <- view
  candidate$records <- c(view$records, extra)
  # Validate the complete final interpretation, including earlier local
  # decisions. All lines in the batch become visible at the same revision.
  before <- project_replay(candidate, df)
  if (is.list(from) && !length(view$records)) {
    direct <- concert::apply_identity_decisions(list(resolution_state = df), from)
    if (!identical(before$resolution_state, direct$resolution_state)) {
      stop("List replay changed after ledger conversion")
    }
  }
  live <- project_choices(candidate)
  snapshots <- lapply(live, function(d) {
    row <- concert:::gui_identity_row(df, d$selector)
    list(selector = d$selector, evidence = concert:::identity_evidence_snapshot(df, row))
  })
  prepared <- project_event(
    project,
    view,
    "import",
    "Verified decision exchange",
    project_request(),
    records = extra,
    fields = list(import_evidence = snapshots)
  )
  commit_project_event(project, prepared)
  project_view(project)
}

export_project_decisions <- function(project, path) {
  records <- project_view(project)$records
  staged <- tempfile(".ledger-", tmpdir = dirname(path))
  on.exit(unlink(staged), add = TRUE)
  writeLines(records, staged, useBytes = TRUE)
  stopifnot(identical(readLines(staged, encoding = "UTF-8"), records))
  if (!suppressWarnings(file.link(staged, path))) {
    stop("Use a fresh ledger path on a local filesystem")
  }
  invisible(path)
}

reconfirm_project_decision <- function(project, view, df, drift, note, request = project_request()) {
  if (!is.character(note) || length(note) != 1L || is.na(note) || !nzchar(trimws(note))) {
    stop("A note is required to reconfirm a decision")
  }
  current <- project_replay(view, df, "report")$identity_drift
  if (
    NROW(drift) != 1L || !any(vapply(seq_len(nrow(current)), function(i) identical(current[i, ], drift), logical(1)))
  ) {
    stop("Evidence changed since this review. Check the current decision first.")
  }
  decision <- drift$decision[[1]]
  decision$replaces <- drift$recorded_fingerprint
  decision$evidence_fingerprint <- drift$current_fingerprint
  decision$evidence <- drift$current_evidence[[1]]
  decision$note <- trimws(note)
  project_decision(project, view, df, decision, request)
}

# Store only flagged rows, using the same lineage and tagged columns as the
# Shiny source decision dialog. Names alone may describe several occurrences.
project_flags <- function(df, tags) {
  idx <- which(!is.na(df$row_flag))
  if (!length(idx)) {
    return(NULL)
  }
  keys <- concert:::identity_selector_columns(df, tags)
  if (length(keys) < 2L || !"original_row_id" %in% keys) {
    stop("Row flags require stable source scope")
  }
  df[idx, c(keys, "row_flag", "row_flag_reason"), drop = FALSE]
}

apply_project_flags <- function(df, flags) {
  if (!NROW(flags)) {
    return(df)
  }
  keys <- setdiff(names(flags), c("row_flag", "row_flag_reason"))
  if (!all(keys %in% names(df))) {
    stop("Row flag scope changed")
  }
  ids <- df[keys]
  idx <- vctrs::vec_match(flags[keys], ids)
  if (anyNA(idx) || anyDuplicated(idx) || any(vctrs::vec_duplicate_detect(ids)[idx])) {
    stop("Row flag scope changed or became ambiguous")
  }
  df <- concert:::init_resolution_state(df)
  df$row_flag[idx] <- flags$row_flag
  df$row_flag_reason[idx] <- flags$row_flag_reason
  df
}

same_project_flags <- function(before, after) {
  identical(before$row_flag, after$row_flag) && identical(before$row_flag_reason, after$row_flag_reason)
}

# Migrate a reviewed content-keyed flag table only after replaying it on
# the original automated rows. Keep both the rule and its exact source scope.
import_project_flags <- function(project, view, state, row_flags) {
  if (!identical(view, project_view(project))) {
    stop("Stale project revision")
  }
  if (is.null(view$fields$checkpoint) || !NROW(row_flags) || is.null(state$review_automated_state)) {
    stop("Flag import needs a checkpoint and a reviewed baseline")
  }
  project_checkpoint(project, view, state$input_path, state$tag_map, sheet = state$detection$sheet)
  probe <- state[c("clean_data", "tag_map", "merged_chemical_tags", "group_review")]
  probe$resolution_state <- state$review_automated_state
  checked <- concert::stage_review(probe, row_flags = row_flags)
  if (length(checked$unmatched_decisions) || !same_project_flags(checked$resolution_state, state$resolution_state)) {
    stop("Flag replay differs from the reviewed source")
  }
  flags <- project_flags(checked$resolution_state, state$merged_chemical_tags)
  if (!NROW(flags)) {
    stop("No source flags to import")
  }
  apply_project_flags(probe$resolution_state, flags)
  if (identical(view$fields$flag_inputs, row_flags) && identical(view$fields$flags, flags)) {
    return(view)
  }
  if ("flags" %in% names(view$fields)) {
    stop("Resolve existing project flags before importing")
  }
  save_project_fields(project, view, list(flags = flags, flag_inputs = row_flags), "Verified flag import")
}

# This is also the Shiny replay path. An unedited Shiny upload already has
# a complete automated baseline and needs no second postprocessing pass.
review_project <- function(
  project,
  state,
  accept_changed = FALSE,
  on_identity_drift = "stop",
  shiny = FALSE,
  prepare = FALSE
) {
  view <- project_view(project)
  input <- state$input_path
  dispatch <- state$project_dispatch
  if (
    !is.null(dispatch) &&
      (!identical(dispatch$head, view$head) ||
        !identical(dispatch$sha256, digest::digest(file = input, algo = "sha256")))
  ) {
    stop("Stale project or input changed during curation. Re-run against the current source.")
  }
  source <- state$file_info$name %||% basename(input)
  if (!identical(source, project$source)) {
    stop("Unexpected project source")
  }
  fields <- view$fields
  edits <- fields[intersect(names(fields), c("review_overrides", "review_decision_evidence", "candidate_validation"))]
  if (!shiny || length(view$records) || length(edits) || NROW(fields$flags)) {
    expected <- apply_project_flags(state$resolution_state, fields$flags)
    if (is.null(fields$flag_inputs)) {
      state$resolution_state <- expected
    } else {
      edits$row_flags <- fields$flag_inputs
    }
    # The release omits unused portable inputs. An empty list would add
    # an identity_decisions record to the Session State sheet.
    choices <- project_choices(view)
    args <- c(list(state = state, on_identity_drift = on_identity_drift), edits)
    if (length(choices)) {
      args$identity_decisions <- choices
    }
    state <- do.call(concert::stage_review, args)
    if (!is.null(fields$flag_inputs) && !same_project_flags(expected, state$resolution_state)) {
      stop("Imported flag scope changed. Review the affected source rows.")
    }
  }
  if (length(state$unmatched_decisions)) {
    stop("Unmatched project decisions. Review the source scope.")
  }
  state$project_view <- view
  if (prepare) {
    return(state)
  }
  state <- confirm_project_review(project, state, accept_changed)
  if (!is.null(dispatch)) {
    state$project_dispatch$head <- state$project_view$head
  }
  state
}

# The worker can only preview a review. Confirm its source and complete
# predecessor again here, just as we do after replay in a headless run.
confirm_project_review <- function(project, state, accept_changed) {
  view <- state$project_view
  input <- state$input_path
  source <- state$file_info$name %||% basename(input)
  if (
    !identical(view$id, project$id) ||
      !identical(view$head, store_head(project_db(project))) ||
      (!is.null(state$project_dispatch) &&
        !identical(state$project_dispatch$sha256, digest::digest(file = input, algo = "sha256")))
  ) {
    stop("Stale project or input changed during curation. Re-run against the current source.")
  }
  state$project_view <- project_checkpoint(
    project,
    view,
    input,
    state$tag_map,
    accept_changed,
    source,
    sheet = state$detection$sheet
  )
  state
}

# Apply only this process's committed delta to the displayed revision. A
# subsequent concurrent commit must still be observed as a separate refresh.
save_project_fields <- function(project, view, fields, reason, df = NULL, review = NULL, request = project_request()) {
  if (is.null(view$fields$checkpoint)) {
    stop("Run curation before saving project changes")
  }
  if (!is.list(fields) || (!length(fields) && is.null(review))) {
    stop("Missing project changes")
  }
  if ("flags" %in% names(fields) && !"flag_inputs" %in% names(fields) && !is.null(view$fields$flag_inputs)) {
    fields["flag_inputs"] <- list(NULL)
  }
  event <- if (!is.null(review)) {
    # The modal has just run apply_identity_decisions(), including live
    # membership validation. Capture that result against the inspected row.
    row <- review$row
    choice <- review$identity_decisions[[length(review$identity_decisions)]]
    applied <- review$resolution_state
    # Both decisions review the source scope. Only an acceptance may be
    # current for use as an accepted identity.
    if (
      !isTRUE(applied$identity_scope_reviewed[row]) ||
        !identical(applied$identity_decision_current[row], choice$action == "accept") ||
        !identical(applied$identity_decision_fingerprint[row], concert::identity_evidence_fingerprint(applied, row)) ||
        !identical(choice$evidence_fingerprint, concert::identity_evidence_fingerprint(df, row))
    ) {
      stop("Source evidence changed before saving")
    }
    line <- reviewed_record(df, row, choice, project$actor)
    project_event(project, view, choice$action, choice$reason, request, fields, line)
  } else {
    project_event(project, view, "settings", reason, request, fields)
  }
  revision <- commit_project_event(project, event)
  view$head$revision <- view$head$checkpoint <- revision
  view$fields[names(fields)] <- fields
  if (!is.null(review)) {
    view$records <- c(view$records, jsonlite::parse_json(event$payload, simplifyVector = TRUE)$records)
  }
  view
}

# Publishing a run changes its pointer without changing the review.
project_stamp <- function(view) {
  digest::digest(list(view$id, view$head$revision, view$fields, view$records), "sha256")
}

# An optional table in state.sqlite keeps an in-progress upload separate from
# the last reviewed result. Each save replaces only dirty sections and their
# checksummed manifest. It never advances the shared decision revision.
encode_session_section <- function(value) {
  codec <- if (getRversion() >= "4.5.0" && "zstd" %in% names(extSoftVersion())) "zstd" else "gzip"
  memCompress(serialize(value, NULL, version = 3L), codec)
}

session_digest <- function(bytes) digest::digest(bytes, "sha256", serialize = FALSE)

decode_session_section <- function(bytes, checksum) {
  if (!identical(session_digest(bytes), checksum)) {
    stop("Session checksum mismatch")
  }
  unserialize(memDecompress(bytes, "unknown"))
}

project_session_index <- function(project) {
  con <- project_db(project)
  if (!DBI::dbExistsTable(con, "browser_state")) {
    return(list())
  }
  rows <- DBI::dbGetQuery(
    con,
    "SELECT slot, payload, checksum FROM browser_state
    WHERE actor=? AND section='manifest' ORDER BY slot",
    params = list(project$actor)
  )
  index <- list()
  for (i in seq_len(nrow(rows))) {
    item <- decode_session_section(rows$payload[[i]], rows$checksum[i])
    if (
      !identical(item$version, 1L) ||
        !identical(item$id, project$id) ||
        !identical(item$actor, project$actor) ||
        !identical(item$slot, rows$slot[i])
    ) {
      stop("Unexpected project session")
    }
    index[[item$slot]] <- item
  }
  index
}

check_session_index <- function(project, expected) {
  if (!identical(project_session_index(project), expected)) {
    stop("A newer session was saved in another browser. Reopen the project to resume it.")
  }
}

save_project_session <- function(project, expected, slot, head, details, parts, finish_draft = TRUE) {
  con <- project_db(project)
  stopifnot(slot %in% c("draft", "review"), is.list(parts), !anyDuplicated(names(parts)), !"manifest" %in% names(parts))
  blobs <- lapply(parts, encode_session_section)
  checks <- expected[[slot]]$checks %||% list()
  checks[names(blobs)] <- lapply(blobs, session_digest)
  manifest <- list(
    version = 1L,
    id = project$id,
    actor = project$actor,
    slot = slot,
    generation = project_request(),
    head = head,
    details = details,
    checks = checks
  )
  blobs$manifest <- encode_session_section(manifest)
  hashes <- c(unlist(checks[names(parts)], use.names = FALSE), session_digest(blobs$manifest))
  sqlite_write(con, {
    if (!identical(head, store_head(con))) {
      stop("Stale project. Reload before saving the session.")
    }
    DBI::dbExecute(
      con,
      "CREATE TABLE IF NOT EXISTS browser_state (
      actor TEXT NOT NULL, slot TEXT NOT NULL CHECK(slot IN ('draft','review')),
      section TEXT NOT NULL, payload BLOB NOT NULL, checksum TEXT NOT NULL,
      PRIMARY KEY(actor,slot,section)
    ) STRICT, WITHOUT ROWID"
    )
    check_session_index(project, expected)
    DBI::dbExecute(
      con,
      "INSERT INTO browser_state VALUES(?,?,?,?,?)
        ON CONFLICT(actor,slot,section) DO UPDATE SET payload=excluded.payload, checksum=excluded.checksum",
      params = list(rep(project$actor, length(blobs)), rep(slot, length(blobs)), names(blobs), unname(blobs), hashes)
    )
    if (slot == "review" && finish_draft) {
      DBI::dbExecute(con, "DELETE FROM browser_state WHERE actor=? AND slot='draft'", params = list(project$actor))
    }
    project_session_index(project)
  })
}

load_project_session <- function(project, expected, slot) {
  con <- project_db(project)
  item <- expected[[slot]]
  if (is.null(item)) {
    stop("No saved project session")
  }
  rows <- DBI::dbWithTransaction(con, {
    check_session_index(project, expected)
    DBI::dbGetQuery(
      con,
      "SELECT section, payload, checksum FROM browser_state
      WHERE actor=? AND slot=? AND section!='manifest'",
      params = list(project$actor, slot)
    )
  })
  if (!setequal(rows$section, names(item$checks))) {
    stop("Incomplete project session")
  }
  result <- list()
  for (i in seq_len(nrow(rows))) {
    name <- rows$section[i]
    if (!identical(item$checks[[name]], rows$checksum[i])) {
      stop("Session checksum mismatch")
    }
    result[[name]] <- decode_session_section(rows$payload[[i]], rows$checksum[i])
  }
  result
}

verify_project_sessions <- function(project) {
  con <- project_db(project)
  if (!DBI::dbExistsTable(con, "browser_state")) {
    return(invisible(NULL))
  }
  for (actor in DBI::dbGetQuery(con, "SELECT DISTINCT actor FROM browser_state")$actor) {
    project$actor <- actor
    index <- project_session_index(project)
    slots <- DBI::dbGetQuery(con, "SELECT DISTINCT slot FROM browser_state WHERE actor=?", params = list(actor))$slot
    if (!setequal(slots, names(index))) {
      stop("Incomplete project session")
    }
    for (slot in slots) {
      load_project_session(project, index, slot)
    }
  }
}

# Search evidence belongs to a specific input, plan and runtime. It is part
# of project backup, independent of the disposable cross-project lookup cache.
# Row zero is a small manifest. Its digest is also the compare-and-swap token.
read_search_journal <- function(con, key, summary_only = FALSE) {
  if (!DBI::dbExistsTable(con, "search_journal")) {
    return(NULL)
  }
  sql <- "SELECT seq, payload, checksum FROM search_journal WHERE job=?"
  rows <- DBI::dbGetQuery(con, paste(sql, if (summary_only) "AND seq=0" else "ORDER BY seq"), params = list(key))
  if (!nrow(rows)) {
    return(NULL)
  }
  info <- decode_session_section(rows$payload[[1]], rows$checksum[1])
  if (!identical(rows$seq[1], 0L) || !identical(info$key, key) || !identical(info$version, 1L)) {
    stop("Invalid search checkpoint")
  }
  if (summary_only) {
    return(info$progress)
  }
  if (!identical(rows$seq, seq.int(0L, info$count))) {
    stop("Incomplete search checkpoint")
  }
  batches <- vector("list", info$count)
  previous <- key
  for (i in seq_len(info$count)) {
    part <- decode_session_section(rows$payload[[i + 1L]], rows$checksum[i + 1L])
    if (!identical(part$previous, previous)) {
      stop("Search checkpoint order mismatch")
    }
    batches[[i]] <- part$batch
    previous <- rows$checksum[i + 1L]
  }
  if (!identical(info$last, previous)) {
    stop("Search checkpoint checksum mismatch")
  }
  list(batches = batches, info = info, token = rows$checksum[1])
}

project_search_key <- function(project, signature) {
  digest::digest(list(project$id, project$actor, signature), "sha256")
}

open_project_search <- function(project, signature, reset = FALSE) {
  con <- project_db(project)
  key <- project_search_key(project, signature)
  sqlite_write(con, {
    DBI::dbExecute(
      con,
      "CREATE TABLE IF NOT EXISTS search_journal (
      job TEXT NOT NULL, seq INTEGER NOT NULL, payload BLOB NOT NULL, checksum TEXT NOT NULL,
      PRIMARY KEY(job,seq)
    ) STRICT, WITHOUT ROWID"
    )
    if (reset) {
      DBI::dbExecute(con, "DELETE FROM search_journal WHERE job=?", params = list(key))
    }
    if (!nrow(DBI::dbGetQuery(con, "SELECT 1 FROM search_journal WHERE job=? LIMIT 1", params = list(key)))) {
      bytes <- encode_session_section(list(version = 1L, key = key, epoch = project_request(), count = 0L, last = key))
      DBI::dbExecute(
        con,
        "INSERT INTO search_journal VALUES(?,0,?,?)",
        params = list(key, list(bytes), session_digest(bytes))
      )
    }
  })
  saved <- read_search_journal(con, key)
  info <- saved$info
  token <- saved$token
  append <- function(batch) {
    con <- project_db(project)
    body <- encode_session_section(list(previous = info$last, batch = batch))
    updated <- info
    updated$count <- info$count + 1L
    updated$last <- session_digest(body)
    updated$progress <- batch$progress
    manifest <- encode_session_section(updated)
    checksum <- session_digest(manifest)
    sqlite_write(con, {
      changed <- DBI::dbExecute(
        con,
        "UPDATE search_journal SET payload=?,checksum=? WHERE job=? AND seq=0 AND checksum=?",
        params = list(list(manifest), checksum, key, token)
      )
      if (changed != 1L) {
        stop("Stale search checkpoint. Resume the latest saved progress.")
      }
      DBI::dbExecute(
        con,
        "INSERT INTO search_journal VALUES(?,?,?,?)",
        params = list(key, updated$count, list(body), updated$last)
      )
    })
    info <<- updated
    token <<- checksum
  }
  list(batches = saved$batches, append = append)
}

verify_project_searches <- function(con) {
  if (DBI::dbExistsTable(con, "search_journal")) {
    for (key in DBI::dbGetQuery(con, "SELECT DISTINCT job FROM search_journal")$job) {
      read_search_journal(con, key)
    }
  }
}

# Keep the output lease on a separate database. It serializes writers to
# this directory without locking the review ledger during curation. A killed
# writer releases its lease automatically. Respect the legacy directory guard.
project_output_lease <- function(out_dir) {
  path <- file.path(out_dir, ".concert-writing")
  busy <- "Project output directory is busy. Use a separate output directory."
  if (dir.exists(path)) {
    stop(busy)
  }
  check_sqlite_paths(path)
  con <- DBI::dbConnect(RSQLite::SQLite(), path)
  tryCatch(DBI::dbExecute(con, "BEGIN IMMEDIATE"), error = function(e) {
    DBI::dbDisconnect(con)
    stop(busy)
  })
  function() {
    on.exit(DBI::dbDisconnect(con))
    DBI::dbRollback(con)
  }
}

# The application reads these callbacks once per session. Each browser keeps
# its own expected revision, even when several sessions use this R process.
with_curation_project <- function(project, code, accept_changed = FALSE) {
  check_head <- function(view) {
    if (!identical(view$id, project$id) || !identical(view$head, store_head(project_db(project)))) {
      stop("Stale project. Replay before exporting.")
    }
  }
  binding <- list(
    worker = project[c("path", "id", "source", "actor")],
    head = function() store_head(project_db(project)),
    source = project$source,
    view = function() project_view(project),
    session_index = function() project_session_index(project),
    save_session = function(...) save_project_session(project, ...),
    load_session = function(...) load_project_session(project, ...),
    open_search = function(signature, reset = FALSE) open_project_search(project, signature, reset),
    search_progress = function(signature) {
      read_search_journal(project_db(project), project_search_key(project, signature), TRUE)
    },
    output_lease = project_output_lease,
    preview = function(state, refresh) review_project(project, state, shiny = TRUE, prepare = TRUE),
    confirm = function(state) confirm_project_review(project, state, isTRUE(accept_changed))$project_view,
    review = function(state, refresh) review_project(project, state, !refresh && isTRUE(accept_changed), shiny = TRUE),
    review_headless = function(state, drift) review_project(project, state, accept_changed, drift),
    harmonize = function(state, ...) harmonize_project(project, state, ...),
    stamp = function(view = project_view(project)) {
      check_head(view)
      project_stamp(view)
    },
    publish = function(view, promote) {
      sqlite_write(project_db(project), {
        check_head(view)
        promote()
      })
    },
    flags = project_flags,
    save = function(view, fields, reason, df = NULL, review = NULL) {
      save_project_fields(project, view, fields, reason, df, review)
    }
  )
  withr::local_options(list(concert.local_project = binding))
  force(code)
}

harmonize_project <- function(project, state, ..., harmonize = TRUE) {
  if (
    !identical(state$project_view$id, project$id) ||
      !identical(store_head(project_db(project)), state$project_view$head)
  ) {
    stop("Stale project. Replay the current review before harmonizing.")
  }
  settings <- state$project_view$fields
  maps <- settings[intersect(names(settings), c("unit_map", "corrections", "media_map"))]
  args <- Filter(Negate(is.null), list(...))
  if (any(sub("_snapshot$", "", names(args)) %in% names(maps))) {
    stop("Conflicting project harmonization inputs")
  }
  do.call(concert::stage_harmonize, c(list(state = state, harmonize = harmonize), maps, args))
}

# Source curation_snapshots.R into the same environment for these operations.
# Catalog names are relative so a verified backup is independent of its origin.
project_run_name <- function(id) {
  if (!is.character(id) || length(id) != 1L || is.na(id) || !grepl("^[A-Za-z0-9_-]+$", id) || id == "initial") {
    stop("Invalid run id")
  }
  paste0("run-", id, ".duckdb")
}

prepare_project_snapshot <- function(project, iteration, lock, decisions, key, run_id = project_request()) {
  name <- project_run_name(run_id)
  view <- iteration$state$project_view
  dispatch <- iteration$state$project_dispatch
  if (
    !identical(view, project_view(project)) ||
      (!is.null(dispatch) && !identical(dispatch$head, view$head))
  ) {
    stop("Stale project revision")
  }
  if (!identical(basename(iteration$state$input_path), project$source)) {
    stop("Unexpected project source")
  }
  plan <- snapshot_plan(iteration, lock, decisions, key, view$head$revision, run_id)
  recorded <- jsonlite::parse_json(plan$runs$run_lock)$versions$project
  if (!identical(recorded, project_stamp(view))) {
    stop("Review changed since the run lock")
  }
  if (!identical(plan$runs$source_sha256, view$fields$checkpoint$sha256)) {
    stop("Snapshot source changed")
  }
  start_run_job(project_db(project), run_id, name, view$head, plan$runs$content_sha256)
  list(id = project$id, plan = plan)
}

# All DuckDB work is outside the SQLite writer lock. A retry can finish
# registration after a worker exits between publishing and recording the file.
finish_project_snapshot <- function(project, job) {
  if (!identical(job$id, project$id)) {
    stop("Unexpected project job")
  }
  plan <- job$plan
  path <- file.path(project$path, project_run_name(plan$runs$run_id))
  receipt <- publish_snapshot(path, plan$runs$content_sha256, function(stage) build_snapshot(stage, plan))
  register_run_snapshot(project_db(project), receipt)
}

project_snapshot_receipt <- function(project, job) {
  if (nrow(job) != 1L || !identical(job$path, project_run_name(job$run_id))) {
    stop("Invalid run pointer")
  }
  path <- file.path(project$path, job$path)
  if (!file.exists(path)) {
    stop("Missing published run")
  }
  if (!identical(file_sha256(path), job$sha256)) {
    stop("Published run checksum mismatch")
  }
  validate_project_receipt(job, verify_snapshot(path, job$content))
}

validate_project_receipt <- function(job, receipt) {
  if (
    !identical(receipt$content, job$content) ||
      !identical(receipt$run_id, job$run_id) ||
      !identical(receipt$revision, job$revision) ||
      !identical(receipt$sha256, job$sha256) ||
      (job$status == "advanced" && !snapshot_eligible(receipt))
  ) {
    stop("Invalid published run")
  }
  receipt
}

current_project_snapshot <- function(project) {
  db <- project_db(project)
  id <- store_head(db)$run
  if (id == "initial") {
    return(NULL)
  }
  job <- DBI::dbGetQuery(db, "SELECT * FROM jobs WHERE run_id=? AND status='advanced'", params = list(id))
  project_snapshot_receipt(project, job)
}

# Copy only closed analytical runs referenced by the backed-up catalog.
# In-progress work stays unpublished. The source and expendable lookup cache
# are separate, so neither can overwrite the reviewer history on restore.
verify_project_backup_files <- function(database, directory, original, source, id, archive = FALSE, restore = NULL) {
  con <- open_sqlite_store(database, "local")
  on.exit(DBI::dbDisconnect(con))
  stopifnot(scalar_sql(con, "PRAGMA integrity_check") == "ok", !nrow(DBI::dbGetQuery(con, "PRAGMA foreign_key_check")))
  p <- list(db = con, path = directory, source = source, id = id, pid = Sys.getpid())
  view <- project_view(p)
  verify_project_sessions(p)
  verify_project_searches(con)
  config <- jsonlite::parse_json(view$head$settings)
  if (!identical(config$id, id) || !identical(config$source, source)) {
    stop("Unexpected backup project")
  }
  jobs <- DBI::dbGetQuery(con, "SELECT * FROM jobs WHERE status != 'building' ORDER BY run_id")
  if (!is.null(restore) && !identical(names(restore), jobs$run_id)) {
    stop("Archive list differs from the backup catalog")
  }
  archives <- vector("list", nrow(jobs))
  for (i in seq_len(nrow(jobs))) {
    job <- jobs[i, ]
    name <- project_run_name(job$run_id)
    if (!identical(name, job$path)) {
      stop("Invalid run pointer")
    }
    from <- file.path(original, name)
    to <- file.path(directory, name)
    if (!is.null(restore)) {
      # A rebuilt DuckDB may have a different layout. Check its logical
      # content before updating only the file digest in the private copy.
      part <- paste0(from, ".archive")
      if (isTRUE(nzchar(Sys.readlink(part), keepNA = TRUE))) {
        stop("Linked run archive")
      }
      rebuilt <- restore_snapshot(part, restore[[i]], to)
      job$sha256 <- rebuilt$sha256
      validate_project_receipt(job, rebuilt)
      stopifnot(
        DBI::dbExecute(con, "UPDATE jobs SET sha256=? WHERE run_id=?", params = list(job$sha256, job$run_id)) == 1L
      )
      next
    }
    if (!file.exists(from) || isTRUE(nzchar(Sys.readlink(from), keepNA = TRUE))) {
      stop("Missing or linked run")
    }
    check_snapshot_journal(from)
    if (archive) {
      p$path <- original
      project_snapshot_receipt(p, job)
      part <- archive_snapshot(from, paste0(to, ".archive"))
      archives[[i]] <- part$sha256
      next
    }
    if (!file.copy(from, to, overwrite = FALSE) || !Sys.chmod(to, "0400")) {
      stop("Backup copy failed")
    }
    project_snapshot_receipt(p, job)
  }
  if (!is.null(restore)) {
    stopifnot(scalar_sql(con, "PRAGMA integrity_check") == "ok")
  }
  list(revision = view$head$revision, archives = if (archive && length(archives)) setNames(archives, jobs$run_id))
}

backup_curation_project <- function(project, path, archive = FALSE) {
  src <- project_db(project)
  if (!dir.create(path, mode = "0700", showWarnings = FALSE)) {
    stop("Use a fresh backup directory")
  }
  path <- normalizePath(path, mustWork = TRUE)
  database <- file.path(path, "backup.sqlite")
  dest <- DBI::dbConnect(RSQLite::SQLite(), database, synchronous = "full")
  tryCatch(RSQLite::sqliteCopyDatabase(src, dest), finally = DBI::dbDisconnect(dest))
  copied <- verify_project_backup_files(database, path, project$path, project$source, project$id, archive = archive)
  stopifnot(!file.exists(paste0(database, "-wal")), Sys.chmod(database, "0400"))
  info <- list(
    version = 1L,
    id = project$id,
    source = project$source,
    revision = copied$revision,
    sha256 = file_sha256(database)
  )
  if (length(copied$archives)) {
    info$version <- 2L
    info$archives <- copied$archives
  }
  manifest <- file.path(path, "manifest.json")
  jsonlite::write_json(info, manifest, auto_unbox = TRUE)
  stopifnot(Sys.chmod(manifest, "0400"))
  list(manifest = manifest, sha256 = file_sha256(manifest), revision = copied$revision)
}

restore_curation_project <- function(manifest, sha256, path, recorded_by) {
  actor <- concert:::ledger_who(recorded_by)
  size <- file.size(manifest)
  if (!is.finite(size) || size <= 0 || size > .Machine$integer.max || nzchar(Sys.readlink(manifest))) {
    stop("Invalid backup manifest")
  }
  bytes <- readBin(manifest, "raw", n = as.integer(size))
  if (length(bytes) != size || !identical(digest::digest(bytes, "sha256", serialize = FALSE), sha256)) {
    stop("Backup manifest checksum mismatch")
  }
  info <- jsonlite::parse_json(rawToChar(bytes))
  if (!identical(info$version, if (length(info$archives)) 2L else 1L)) {
    stop("Unknown backup manifest")
  }
  original <- dirname(normalizePath(manifest, mustWork = TRUE))
  if (!dir.create(path, mode = "0700", showWarnings = FALSE)) {
    stop("Use a fresh restore directory")
  }
  path <- normalizePath(path, mustWork = TRUE)
  stage <- file.path(path, ".restoring")
  if (
    !file.copy(file.path(original, "backup.sqlite"), stage, overwrite = FALSE) ||
      !identical(file_sha256(stage), info$sha256) ||
      !Sys.chmod(stage, "0600")
  ) {
    stop("Backup database checksum mismatch")
  }
  copied <- verify_project_backup_files(stage, path, original, info$source, info$id, restore = info$archives)
  # Leave no openable state.sqlite until all copies and checks have succeeded.
  stopifnot(identical(copied$revision, info$revision), !file.exists(paste0(stage, "-wal")))
  stopifnot(file.link(stage, file.path(path, "state.sqlite")), unlink(stage, expand = FALSE) == 0L)
  open_curation_project(path, info$source, actor)
}
