# Disposable experiments only. Never attach an existing project or a user's cache.
scalar_sql <- function(con, sql) DBI::dbGetQuery(con, sql)[[1]][[1]]

trial_write <- function(con, expr) {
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

open_trial_db <- function(path, kind, create = FALSE) {
  id <- switch(kind, cache = 17501L, project = 17502L, stop("Unexpected database type"))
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
  # Different names for one writable file can use different WALs. Inspect
  # the links themselves so a dangling link cannot create a new target.
  paths <- paste0(path, c("", "-wal", "-shm", "-journal"))
  files <- fs::file_info(paths, follow = FALSE, fail = FALSE)
  if (any(files$type %in% "symlink") || any(files$hard_links > 1L, na.rm = TRUE)) {
    stop("Refusing linked database or journal paths")
  }
  if (create && any(file.exists(paths))) {
    stop("Use a fresh path. Preserve existing database files and journals for recovery.")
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
    trial_write(con, {
      DBI::dbExecute(con, sprintf("PRAGMA application_id = %d", id))
      DBI::dbExecute(con, "PRAGMA user_version = 1")
      if (kind == "cache") create_lookup_tables(con) else create_project_tables(con)
    })
  }
  stopifnot(
    scalar_sql(con, "PRAGMA application_id") == id,
    scalar_sql(con, "PRAGMA user_version") == 1L,
    scalar_sql(con, "PRAGMA journal_mode") == "wal",
    scalar_sql(con, "PRAGMA synchronous") == 2L,
    scalar_sql(con, "PRAGMA foreign_keys") == 1L,
    scalar_sql(con, "PRAGMA quick_check") == "ok"
  )
  # Verify the entire decision log on reconnect, outside any writer lock.
  if (!create && kind == "project") {
    trial_history(con)
  }
  ready <- TRUE
  con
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
  trial_write(con, {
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

# Keep the batch checksum. The shared evidence lives in SQLite in this trial.
# Verify the stored answers before reusing a checkpoint based on local ties.
trial_search_checksums <- function(con, shared_dir) {
  batch <- unname(tools::md5sum(file.path(shared_dir, "lookups.rds")))
  path <- concert:::chemical_cache_path("search_equal_by_query")
  if (is.null(path)) {
    return(batch)
  }
  evidence <- cache_read(con, path)
  shared <- if (length(evidence$queried)) digest::digest(evidence, "sha256") else NA_character_
  c(shared, batch)
}

# Timings always fail on storage errors. Separately exercise the release's
# ability to run without its disposable cache. Never retry a failed write,
# trust an unreadable block, or handle errors from the service or ledger.
with_cache_trial <- function(con, code, allow_bypass = FALSE) {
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
  testthat::local_mocked_bindings(
    read_chemical_cache = function(path, queries = NULL, refresh = concert:::.lookup_cache$refresh) {
      access(cache_read(con, path, queries, refresh), list(queried = character(), rows = NULL))
    },
    checkpoint_chemicals = function(path, queried, rows, invalidate = character()) {
      access(cache_write(con, path, queried, rows, invalidate), invisible(NULL))
    },
    .package = "concert"
  )
  if (exists("search_evidence_checksums", asNamespace("concert"), inherits = FALSE)) {
    testthat::local_mocked_bindings(
      search_evidence_checksums = function(shared_dir) trial_search_checksums(con, shared_dir),
      .package = "concert"
    )
  } else {
    # The release embeds an RDS path in its key. Check the active options
    # when a checkpoint is used, even if they changed inside the trial.
    tie_version <- concert:::local_tie_version
    testthat::local_mocked_bindings(
      local_tie_version = function() {
        version <- tie_version()
        if (!is.null(version) && !is.null(concert:::cichem_path())) {
          stop("SQLite with local tie checks requires the candidate build")
        }
        version
      },
      .package = "concert"
    )
  }
  force(code)
}

copy_lookup_seed <- function(con, root) {
  files <- list.files(file.path(root, "chemicals-v1"), pattern = "[.]rds$", full.names = TRUE)
  stopifnot(length(files) > 0L)
  for (path in files) {
    stored <- readRDS(path)
    stopifnot(is.character(stored$queried))
    cache_write(con, path, stored$queried, stored$rows)
    restored <- cache_read(con, path, stored$queried)
    if (!identical(stored$queried, restored$queried) || !identical(stored$rows, restored$rows)) {
      stop("Cache round trip changed a response for ", basename(path))
    }
  }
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

trial_state <- function(con) {
  state <- DBI::dbGetQuery(
    con,
    "SELECT revision, run, checkpoint, settings FROM project
     WHERE id=1 AND checkpoint=revision AND revision=(SELECT coalesce(max(revision), 0) FROM events)"
  )
  if (nrow(state) != 1L) {
    stop("Incomplete history")
  }
  state
}

# Use CONCERT's own selector, evidence, and validation rules before taking a lock.
prepare_event <- function(df, choice, actor) {
  concert::apply_identity_decisions(list(resolution_state = df), list(choice))
  row <- concert:::gui_identity_row(df, choice$selector)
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
verify_trial_head <- function(con) {
  stopifnot(RSQLite::sqliteIsTransacting(con))
  trial_state(con)
  verify_event_checksums(DBI::dbGetQuery(con, "SELECT * FROM events ORDER BY revision DESC LIMIT 1"))
}

stage_choice <- function(con, previous, request, payload, hash) {
  verify_trial_head(con)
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
    "UPDATE project SET revision=?, checkpoint=? WHERE id=1 AND revision=? AND run=?",
    params = list(rev, rev, previous$revision, previous$run)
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
  trial_write(con, stage_choice(con, previous, request, payload, hash))
}

trial_history <- function(con) {
  DBI::dbWithTransaction(con, {
    state <- trial_state(con)
    events <- DBI::dbGetQuery(con, "SELECT * FROM events ORDER BY revision")
  })
  if (nrow(events) != state$revision || !identical(events$revision, seq_len(nrow(events)))) {
    stop("Incomplete history")
  }
  verify_event_checksums(events)
  events$payload
}

replay_trial <- function(con, df) {
  ledger <- tempfile(fileext = ".jsonl")
  on.exit(unlink(ledger))
  writeLines(trial_history(con), ledger, useBytes = TRUE)
  concert::apply_identity_decisions(
    list(resolution_state = df),
    concert:::read_identity_ledger(ledger),
    on_drift = "report"
  )
}
