# Explicit, offline snapshot operations. Source into a private environment.
# See the curation skill for the required inputs and read-only SQL examples.

# All connections belong to one process. Only a private build may be writable.
analytical_db <- function(path = ":memory:", read_only = FALSE) {
  DBI::dbConnect(duckdb::duckdb(
    dbdir = path,
    read_only = read_only,
    shared_home = FALSE,
    # The default spill directory is beside the database, shared by readers
    # in different processes. Give each connection its own local directory.
    config = list(
      threads = "1",
      memory_limit = "1GB",
      temp_directory = tempfile("concert-spill-"),
      max_temp_directory_size = "2GB",
      autoinstall_known_extensions = "false"
    )
  ))
}

sql_name <- function(con, x) as.character(DBI::dbQuoteIdentifier(con, x))
sql_string <- function(con, x) as.character(DBI::dbQuoteString(con, x))

# Project the existing result. No acceptance or lookup work happens here.
snapshot_json <- function(value) {
  as.character(jsonlite::toJSON(value, auto_unbox = TRUE, null = "null", na = "null", digits = NA))
}

snapshot_frame <- function(df) {
  if (
    !is.data.frame(df) || anyDuplicated(tolower(names(df))) || any(tolower(names(df)) %in% c("run_id", "snapshot_row"))
  ) {
    stop("Ambiguous snapshot columns")
  }
  columns <- lapply(df, function(col) {
    if (is.list(col)) {
      return(vapply(col, snapshot_json, character(1), USE.NAMES = FALSE))
    }
    if (is.factor(col)) {
      return(as.character(col))
    }
    if (is.object(col) && !inherits(col, c("Date", "POSIXct"))) {
      stop("Unsupported snapshot type")
    }
    col
  })
  as.data.frame(columns, optional = TRUE, stringsAsFactors = FALSE)
}

# The release normalizer understands paired PubChem IDs, WQX attribution,
# structured query details, ties and parent suggestions. Apply it once per
# distinct vector of evidence. Direct lookup columns are projected in SQL.
snapshot_candidates <- function(rows, tags) {
  # The review stage also recognizes untagged source_dtxsid as metadata.
  ids <- unique(c("source_dtxsid", names(tags)[unlist(tags, use.names = FALSE) %in% "DTXSID"]))
  wqx <- concert:::wqx_review_columns(rows, "wqx_cas_dtxsid_candidates")
  token <- intersect(
    names(rows),
    c(
      ids,
      wqx,
      grep("^tied_dtxsids($|_)", names(rows), value = TRUE),
      "resolver_dtxsid_candidate",
      "resolver_query_details",
      "pubchem_dtxsid_candidates",
      "pubchem_query_details",
      "parent_dtxsid_candidates"
    )
  )
  active <- rep(FALSE, nrow(rows))
  for (field in token) {
    value <- rows[[field]]
    active <- active | (!is.na(value) & nzchar(value))
  }
  selected <- which(active)
  template <- cbind(data.frame(source_key = character()), concert:::review_candidate_table())
  if (!length(selected)) {
    return(template)
  }
  fields <- intersect(
    names(rows),
    c(
      token,
      "resolver_query",
      "pubchem_query",
      "parent_name_candidate",
      "lookup_evidence_columns",
      sub("^wqx_cas_dtxsid_candidates", "wqx_cas", wqx)
    )
  )
  group <- vctrs::vec_group_loc(rows[selected, fields, drop = FALSE])$loc
  projection <- rows[unique(c(fields, concert::find_dtxsid_cols(rows)))]
  answers <- lapply(group, function(index) {
    source <- projection[selected[index[1]], , drop = FALSE]
    record <- concert:::normalize_review_candidates(source, 1L, ids)
    if (!nrow(record)) {
      return(NULL)
    }
    take <- rep(seq_len(nrow(record)), times = length(index))
    cbind(source_key = rep(rows$source_key[selected[index]], each = nrow(record)), record[take, , drop = FALSE])
  })
  dplyr::bind_rows(template, answers)
}

snapshot_decisions <- function(rows) {
  field <- function(name) {
    if (name %in% names(rows)) rows[[name]] else rep(NA_character_, nrow(rows))
  }
  method <- field(".resolution_method")
  flag <- field("row_flag")
  record <- field("identity_decision_record")
  # The same legacy pick and suggestion methods recognized by mapping_table().
  methods <- c("manual", "manual_wqx", "user-pick", "bulk-accept", "suggested-accept")
  keep <- which(!is.na(flag) | !is.na(record) | field(".pinned") %in% TRUE | method %in% methods)
  data.frame(
    source_key = rows$source_key[keep],
    method = method[keep],
    reason = field(".resolution_reason")[keep],
    row_flag = flag[keep],
    row_flag_reason = field("row_flag_reason")[keep],
    review_note = field("review_note")[keep],
    wqx_override_name = field("wqx_override_name")[keep],
    identity_decision_record = record[keep],
    consensus_dtxsid = rows$consensus_dtxsid[keep],
    accepted_dtxsid = rows$accepted_dtxsid[keep]
  )
}

snapshot_tables <- function(iteration, key) {
  state <- iteration$state
  rows <- state$resolution_state
  identity <- state$accepted_identity_state
  if (
    !is.data.frame(rows) ||
      !nrow(rows) ||
      !is.data.frame(identity) ||
      nrow(identity) != nrow(rows) ||
      !is.data.frame(iteration$recovery) ||
      !ncol(iteration$recovery) ||
      !all(c("original_row_id", "consensus_status", "consensus_dtxsid") %in% names(rows)) ||
      !"accepted_dtxsid" %in% names(identity)
  ) {
    stop("Incomplete resolution state")
  }
  accepted <- iteration$accepted_identity_rows
  if (!is.null(accepted) && !isTRUE(accepted == sum(identity$identity_eligible))) {
    stop("Inconsistent accepted identity count")
  }
  if (
    length(key) != 1L ||
      !key %in% names(rows) ||
      key == "original_row_id" ||
      ("source_key" %in% names(rows) && key != "source_key")
  ) {
    stop("Specify a stable source key")
  }
  keys <- as.character(rows[[key]])
  if (anyNA(keys) || !all(nzchar(trimws(keys))) || anyDuplicated(keys)) {
    stop("Missing or duplicate source key")
  }
  rows$source_key <- keys
  for (field in names(identity)) {
    if (field %in% names(rows) && !identical(rows[[field]], identity[[field]])) {
      stop("Conflicting identity projection")
    }
    rows[[field]] <- identity[[field]]
  }
  link <- function(df, column) {
    if (!is.data.frame(df) || !column %in% names(df)) {
      stop("Missing review lineage")
    }
    id <- df[[column]]
    # Pending rows in the release carry the original source ID, not an R index.
    index <- match(id, rows$original_row_id)
    if (anyNA(index) || anyNA(id) || anyDuplicated(rows$original_row_id[rows$original_row_id %in% id])) {
      stop("Ambiguous review lineage")
    }
    df$source_key <- keys[index]
    df
  }
  pending <- link(iteration$pending, "row_index")
  drift <- iteration$identity_drift
  if (!NROW(drift)) {
    drift <- data.frame(
      original_row_id = integer(),
      multi_analyte_part_index = integer(),
      action = character(),
      scope = character(),
      selected_dtxsid = character(),
      reason = character(),
      evidence_reference = character(),
      recorded_fingerprint = character(),
      current_fingerprint = character(),
      changed_columns = character(),
      decision = character(),
      current_evidence = character()
    )
  }
  tables <- list(
    rows = rows,
    candidate_details = snapshot_candidates(rows, state$merged_chemical_tags),
    decisions_applied = snapshot_decisions(rows),
    pending = pending,
    drift = link(drift, "original_row_id"),
    recovery = iteration$recovery,
    raw = state$raw_df,
    clean = state$clean_data,
    cleaned = state$cleaning_result$cleaned_data,
    cleaning_audit = state$cleaning_result$audit_trail,
    harmonized = state$harmonization_runtime_result$data,
    harmonization_audit = state$harmonization_runtime_result$harmonize_audit,
    toxval = state$toxval_output
  )
  extra <- intersect(
    names(state),
    c(
      "cas_evidence",
      "source_identifier_evidence",
      "identifier_diagnostics",
      "tie_shadow",
      "candidate_evidence",
      "candidate_validation",
      "candidate_review",
      "review_reconciliation",
      "cas_shadow",
      "cas_only_shadow",
      "name_ambiguity",
      "scope_shadow",
      "review_row_flags"
    )
  )
  # A reviewer may have recorded evidence for a pick, a flag, or an
  # acknowledgment even if there is no row-scoped identity override.
  evidence <- state$review_decision_evidence
  if (length(evidence$decisions) || length(evidence$acknowledgments)) {
    tables$review_evidence <- data.frame(record = snapshot_json(evidence))
  }
  tables <- c(tables, state[extra])
  lapply(Filter(function(x) !is.null(x) && NCOL(x) > 0L, tables), snapshot_frame)
}

# Keep the wide inputs once. These views expose queryable long form.
snapshot_views <- function(con, lookup, evidence, temporary = FALSE) {
  create <- if (temporary) "CREATE TEMP VIEW" else "CREATE VIEW"
  unpivot <- function(fields, label) {
    cols <- sql_name(con, fields)
    # An input named source_key is itself chemical evidence. Keep a distinct
    # copy for joins so UNPIVOT cannot consume or rename the published key.
    key <- make.unique(c(tolower(fields), "source_key"))[length(fields) + 1L]
    key_sql <- sql_name(con, key)
    query <- paste0(
      "(UNPIVOT (SELECT run_id, source_key",
      if (key != "source_key") paste(" AS", key_sql) else "",
      ", snapshot_row, ",
      paste0(cols, "::VARCHAR AS ", cols, collapse = ", "),
      ' FROM "rows") ON ',
      # DuckDB persists the UNPIVOT list as string literals on checkpoint.
      paste(sql_string(con, fields), collapse = ", "),
      " INTO NAME field VALUE ",
      label,
      ")"
    )
    if (key == "source_key") {
      return(query)
    }
    paste0("(SELECT run_id, ", key_sql, " AS source_key, snapshot_row, field, ", label, " FROM ", query, ")")
  }
  DBI::dbExecute(con, paste(create, "evidence AS SELECT * FROM", unpivot(evidence, "value")))
  candidates <- "SELECT run_id, source_key, source, query, cid, dtxsid, role FROM candidate_details"
  if (length(lookup)) {
    candidates <- paste(
      candidates,
      "UNION ALL SELECT run_id, source_key, field, NULL, NULL, dtxsid, 'lookup' FROM",
      unpivot(lookup, "dtxsid"),
      "WHERE dtxsid <> ''"
    )
  }
  DBI::dbExecute(con, paste(create, "candidates AS", candidates))
}

# Standalone, opt-in writer for a trusted curate_iterate() result and its final
# run_lock.json. It has no project catalog and never opens a live cache.

file_sha256 <- function(path) digest::digest(file = path, algo = "sha256")
value_sha256 <- function(x) digest::digest(x, algo = "sha256", serializeVersion = 2L)

snapshot_lock <- function(iteration, lock, decisions) {
  text <- paste(readLines(lock, warn = FALSE, encoding = "UTF-8"), collapse = "\n")
  record <- jsonlite::parse_json(text)
  files <- unlist(record$files, use.names = TRUE)
  if (
    !is.logical(record$done) ||
      length(record$done) != 1L ||
      !identical(record$done, iteration$done) ||
      !all(c("concert", "ComptoxR", "dsstox") %in% names(record$versions)) ||
      !length(files) ||
      anyDuplicated(names(files)) ||
      !all(grepl("^[0-9a-f]{64}$", files)) ||
      (record$done && (NROW(iteration$pending) || NROW(iteration$identity_drift)))
  ) {
    stop("Incomplete or inconsistent run lock")
  }
  paths <- file.path(dirname(normalizePath(decisions, mustWork = TRUE)), names(files))
  required <- c(decisions, iteration$state$input_path)
  positions <- match(normalizePath(required, mustWork = TRUE), normalizePath(paths, mustWork = FALSE))
  if (
    length(required) != 2L ||
      !all(file.exists(paths)) ||
      anyNA(positions) ||
      !all(vapply(paths, file_sha256, character(1)) == files)
  ) {
    stop("Files changed since the run lock")
  }
  # A later run can replace the input while we project this iteration.
  list(text = text, source_sha256 = files[[positions[2L]]])
}

# Hash typed columns individually so checking a large frame never requires
# serializing a second complete copy of it.
column_checksums <- function(df) vapply(df, value_sha256, character(1))
frame_checksum <- function(df) value_sha256(column_checksums(df))

# Keep roughly 64 MB of column slots per read, plus strings and provenance.
# Hash every typed column in its recorded order, including empty tables.
snapshot_table_checksum <- function(con, table, records, run_id) {
  keys <- c("snapshot_row", "run_id")
  fields <- setdiff(DBI::dbListFields(con, table), keys)
  width <- max(1L, 8000000L %/% max(1L, records))
  groups <- split(fields, (seq_along(fields) - 1L) %/% width)
  hashes <- lapply(groups, function(batch) {
    columns <- paste(sql_name(con, c(batch, keys)), collapse = ", ")
    df <- DBI::dbGetQuery(con, paste("SELECT", columns, "FROM", sql_name(con, table)))
    # The writer normally inserts in order. An archive may have a different
    # physical order. Always check the ordinal before trusting the values.
    if (is.unsorted(df$snapshot_row, na.rm = TRUE)) {
      df <- df[order(df$snapshot_row), , drop = FALSE]
    }
    if (
      nrow(df) != records ||
        !identical(df$snapshot_row, seq_len(records)) ||
        !identical(df$run_id, rep(run_id, records))
    ) {
      stop("Incomplete snapshot rows")
    }
    column_checksums(df[batch])
  })
  value_sha256(do.call(base::c, unname(hashes)))
}

# Adding the digest column can change the order of R data-frame attributes.
# Hash the ordered, named, typed columns independently of those attributes.
snapshot_checksum <- function(runs, checks) value_sha256(c(frame_checksum(runs), frame_checksum(checks)))

snapshot_plan <- function(iteration, lock, decisions, key, revision, run_id) {
  stopifnot(
    length(run_id) == 1L,
    is.character(run_id),
    grepl("^[A-Za-z0-9_-]+$", run_id),
    length(revision) == 1L,
    is.numeric(revision),
    revision >= 0,
    as.integer(revision) == revision
  )
  verified <- snapshot_lock(iteration, lock, decisions)
  tables <- snapshot_tables(iteration, key)
  checks <- data.frame(
    run_id = run_id,
    table_name = names(tables),
    records = vapply(tables, nrow, integer(1), USE.NAMES = FALSE),
    checksum = vapply(tables, frame_checksum, character(1), USE.NAMES = FALSE)
  )
  original <- iteration$state$resolution_state
  runs <- data.frame(
    run_id,
    schema_version = 1L,
    decision_revision = as.integer(revision),
    done = iteration$done,
    review_complete = isTRUE(iteration$review_complete),
    run_lock = verified$text,
    source_key_column = key,
    source_sha256 = verified$source_sha256,
    lookup_columns = as.character(jsonlite::toJSON(concert::find_dtxsid_cols(original))),
    evidence_columns = as.character(jsonlite::toJSON(concert:::identity_evidence_columns(original))),
    row_count = nrow(original),
    pending_count = nrow(iteration$pending),
    recovery_count = NROW(iteration$recovery)
  )
  runs$content_sha256 <- snapshot_checksum(runs, checks)
  list(tables = tables, runs = runs, checks = checks)
}

create_snapshot_views <- function(con, runs, temporary = FALSE) {
  fields <- function(text) as.character(jsonlite::parse_json(text, simplifyVector = TRUE))
  snapshot_views(con, fields(runs$lookup_columns), fields(runs$evidence_columns), temporary)
}

verify_snapshot_views <- function(con, runs) {
  if (
    !identical(DBI::dbListFields(con, "evidence"), c("run_id", "source_key", "snapshot_row", "field", "value")) ||
      !identical(
        DBI::dbListFields(con, "candidates"),
        c("run_id", "source_key", "source", "query", "cid", "dtxsid", "role")
      )
  ) {
    stop("Invalid snapshot view columns")
  }
  # Compare DuckDB's canonical SQL against fresh connection-local definitions.
  # This also detects an empty or substituted view without expanding every row.
  create_snapshot_views(con, runs, temporary = TRUE)
  definitions <- DBI::dbGetQuery(
    con,
    "SELECT temporary, sql FROM duckdb_views()
    WHERE NOT internal AND view_name IN ('candidates', 'evidence') ORDER BY view_name"
  )
  expected <- sub("^CREATE TEMP VIEW ", "CREATE VIEW ", definitions$sql[definitions$temporary])
  if (length(expected) != 2L || !identical(definitions$sql[!definitions$temporary], expected)) {
    stop("Invalid snapshot view definition")
  }
}

build_snapshot <- function(path, plan) {
  db <- analytical_db(path)
  on.exit(DBI::dbDisconnect(db, shutdown = TRUE))
  DBI::dbWriteTable(db, "runs", plan$runs)
  DBI::dbWriteTable(db, "table_checks", plan$checks)
  for (table in names(plan$tables)) {
    df <- plan$tables[[table]]
    df$run_id <- rep(plan$runs$run_id, nrow(df))
    df$snapshot_row <- seq_len(nrow(df))
    DBI::dbWriteTable(db, table, df)
    count <- DBI::dbGetQuery(db, paste("SELECT count(*) AS n FROM", sql_name(db, table)))$n
    if (count != nrow(df)) stop("Incomplete snapshot table")
  }
  create_snapshot_views(db, plan$runs)
  DBI::dbExecute(db, "CHECKPOINT")
}

check_snapshot_journal <- function(path) {
  wal <- paste0(path, ".wal")
  if (file.exists(wal) || isTRUE(nzchar(Sys.readlink(wal), keepNA = TRUE))) {
    stop("Unexpected snapshot journal")
  }
}

verify_snapshot <- function(path, expected = NULL) {
  if (nzchar(Sys.readlink(path)) || bitwAnd(file.mode(path), as.octmode("222")) != 0L) {
    stop("Expected a sealed snapshot")
  }
  path <- normalizePath(path, mustWork = TRUE)
  check_snapshot_journal(path)
  con <- analytical_db(path, read_only = TRUE)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  runs <- DBI::dbReadTable(con, "runs")
  checks <- DBI::dbReadTable(con, "table_checks")
  if (
    nrow(runs) != 1L ||
      runs$schema_version != 1L ||
      !nrow(checks) ||
      anyDuplicated(checks$table_name) ||
      !all(checks$run_id == runs$run_id) ||
      !all(
        c("rows", "candidate_details", "decisions_applied", "pending", "drift", "recovery") %in% checks$table_name
      ) ||
      !setequal(DBI::dbListTables(con), c("runs", "table_checks", checks$table_name, "candidates", "evidence"))
  ) {
    stop("Invalid snapshot schema")
  }
  content <- runs$content_sha256
  runs$content_sha256 <- NULL
  if (
    !identical(content, snapshot_checksum(runs, checks)) ||
      (!is.null(expected) && !identical(content, expected))
  ) {
    stop("Snapshot conflict or invalid manifest")
  }
  stopifnot(
    identical(jsonlite::parse_json(runs$run_lock)$done, runs$done),
    runs$row_count == checks$records[checks$table_name == "rows"],
    runs$pending_count == checks$records[checks$table_name == "pending"],
    runs$recovery_count == checks$records[checks$table_name == "recovery"]
  )
  verify_snapshot_views(con, runs)
  for (i in seq_len(nrow(checks))) {
    table <- checks$table_name[i]
    actual <- snapshot_table_checksum(con, table, checks$records[i], runs$run_id)
    if (!identical(actual, checks$checksum[i])) {
      stop("Snapshot checksum mismatch: ", table)
    }
  }
  list(
    path = path,
    run_id = runs$run_id,
    revision = runs$decision_revision,
    done = runs$done,
    review_complete = runs$review_complete,
    recovery = runs$recovery_count,
    content = content,
    sha256 = file_sha256(path)
  )
}

# Private sibling directories keep staging on the same volume. A hard link
# publishes a closed inode without replacing an existing reader's file.
publish_snapshot <- function(path, expected, build) {
  parent <- normalizePath(dirname(path), mustWork = TRUE)
  if (!endsWith(path, ".duckdb")) {
    stop("Supply an explicit .duckdb path")
  }
  check_snapshot_journal(path)
  if (!file.exists(path)) {
    private <- tempfile(".building-", tmpdir = parent)
    stopifnot(dir.create(private, mode = "0700"))
    on.exit(unlink(private, recursive = TRUE, expand = FALSE), add = TRUE)
    stage <- file.path(private, "run.duckdb")
    build(stage)
    stopifnot(Sys.chmod(stage, "0400"))
    verified <- verify_snapshot(stage, expected)
    # The final path may have acquired a journal during a long build.
    check_snapshot_journal(path)
    if (suppressWarnings(file.link(stage, path))) {
      verified$path <- normalizePath(path, mustWork = TRUE)
      return(verified)
    }
    if (!file.exists(path)) stop("Atomic no-replace publication failed")
  }
  verify_snapshot(path, expected)
}

write_run_snapshot <- function(iteration, lock, decisions, key, revision, run_id, path) {
  plan <- snapshot_plan(iteration, lock, decisions, key, revision, run_id)
  publish_snapshot(path, plan$runs$content_sha256, function(stage) build_snapshot(stage, plan))
}

attach_snapshots <- function(before, after) {
  con <- analytical_db()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbExecute(con, paste("ATTACH", sql_string(con, normalizePath(before, mustWork = TRUE)), "AS prior (READ_ONLY)"))
  DBI::dbExecute(
    con,
    paste("ATTACH", sql_string(con, normalizePath(after, mustWork = TRUE)), "AS current_run (READ_ONLY)")
  )
  on.exit(NULL)
  con
}

compare_snapshots <- function(before, after) {
  con <- attach_snapshots(before, after)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbGetQuery(
    con,
    r"(
    SELECT coalesce(a.source_key, b.source_key) AS source_key,
           CASE WHEN a.source_key IS NULL THEN 'added'
                WHEN b.source_key IS NULL THEN 'removed' ELSE 'changed' END AS change,
           a.consensus_status AS old_status, b.consensus_status AS new_status,
           a.accepted_dtxsid AS old_id, b.accepted_dtxsid AS new_id,
           a.consensus_dtxsid AS old_consensus, b.consensus_dtxsid AS new_consensus
    FROM prior."rows" a FULL OUTER JOIN current_run."rows" b USING (source_key)
    WHERE a.source_key IS NULL OR b.source_key IS NULL
       OR a.accepted_dtxsid IS DISTINCT FROM b.accepted_dtxsid
       OR a.consensus_status IS DISTINCT FROM b.consensus_status
       OR a.consensus_dtxsid IS DISTINCT FROM b.consensus_dtxsid
    ORDER BY 1)"
  )
}

# A successful export can still have unresolved review or recovery work.
snapshot_eligible <- function(receipt) {
  isTRUE(receipt$done) && isTRUE(receipt$review_complete) && isTRUE(receipt$recovery == 0L)
}

# Dry run only. Supply one project's receipts in completion order, newest first.
# The caller tracks the current run, pinned baselines and active readers.
snapshot_archive_candidates <- function(receipts, keep, protected) {
  ids <- vapply(receipts, "[[", character(1), "run_id")
  stopifnot(
    length(keep) == 1L,
    is.numeric(keep),
    is.finite(keep),
    keep >= 1L,
    keep == floor(keep),
    !anyNA(ids),
    !anyDuplicated(ids),
    all(protected %in% ids)
  )
  complete <- which(vapply(receipts, snapshot_eligible, logical(1)))
  older <- complete[seq_along(complete) > keep]
  receipts[older[!ids[older] %in% protected]]
}

archive_schema <- function(db, name) {
  schema <- DBI::dbGetQuery(db, paste("DESCRIBE", sql_name(db, name)))
  setNames(as.list(schema$column_type), schema$column_name)
}

archive_snapshot <- function(path, archive) {
  verified <- verify_snapshot(path)
  db <- analytical_db(path, read_only = TRUE)
  on.exit(DBI::dbDisconnect(db, shutdown = TRUE))
  # A fresh directory per attempt. Only a finished directory has a manifest.
  stopifnot(dir.create(archive, mode = "0700"))
  finished <- FALSE
  on.exit(if (!finished) unlink(archive, recursive = TRUE, expand = FALSE), add = TRUE)
  runs <- DBI::dbReadTable(db, "runs")
  checks <- DBI::dbReadTable(db, "table_checks")
  tables <- c("runs", "table_checks", checks$table_name)
  parts <- lapply(tables, function(name) {
    part <- file.path(archive, paste0(name, ".parquet"))
    count <- DBI::dbExecute(
      db,
      paste(
        "COPY (SELECT * FROM",
        sql_name(db, name),
        "ORDER BY rowid) TO",
        sql_string(db, part),
        "(FORMAT PARQUET, COMPRESSION ZSTD)"
      )
    )
    stopifnot(Sys.chmod(part, "0400"))
    list(name = name, records = count, columns = archive_schema(db, name), sha256 = file_sha256(part))
  })
  manifest <- file.path(archive, "manifest.json")
  stage <- file.path(archive, ".manifest")
  jsonlite::write_json(
    list(schema_version = 1L, run = runs, source = verified$sha256, tables = parts),
    stage,
    auto_unbox = TRUE,
    pretty = TRUE
  )
  stopifnot(Sys.chmod(stage, "0400"), file.rename(stage, manifest))
  finished <- TRUE
  list(
    path = normalizePath(archive),
    sha256 = file_sha256(manifest),
    bytes = sum(file.size(list.files(archive, full.names = TRUE)))
  )
}

restore_snapshot <- function(archive, manifest_sha256, path) {
  manifest <- file.path(archive, "manifest.json")
  if (!file.exists(manifest) || !identical(file_sha256(manifest), manifest_sha256)) {
    stop("Invalid archive manifest")
  }
  meta <- jsonlite::read_json(manifest)
  tables <- vapply(meta$tables, "[[", character(1), "name")
  if (
    !identical(meta$schema_version, 1L) ||
      length(meta$run) != 1L ||
      anyDuplicated(tables) ||
      !all(grepl("^[a-z_]+$", tables)) ||
      !all(c("runs", "table_checks", "rows") %in% tables)
  ) {
    stop("Invalid archive schema")
  }
  files <- file.path(archive, paste0(tables, ".parquet"))
  if (
    !all(file.exists(files)) ||
      any(nzchar(Sys.readlink(files))) ||
      !all(vapply(files, file_sha256, character(1)) == vapply(meta$tables, "[[", character(1), "sha256"))
  ) {
    stop("Archive checksum mismatch")
  }
  build <- function(stage) {
    db <- analytical_db(stage)
    on.exit(DBI::dbDisconnect(db, shutdown = TRUE))
    for (i in seq_along(tables)) {
      table <- tables[i]
      count <- DBI::dbExecute(
        db,
        paste0(
          "CREATE TABLE ",
          sql_name(db, table),
          " AS SELECT * FROM read_parquet(",
          sql_string(db, files[i]),
          ")"
        )
      )
      if (count != meta$tables[[i]]$records || !identical(meta$tables[[i]]$columns, archive_schema(db, table))) {
        stop("Restored schema or row count changed")
      }
    }
    create_snapshot_views(db, DBI::dbReadTable(db, "runs"))
    DBI::dbExecute(db, "CHECKPOINT")
  }
  publish_snapshot(path, meta$run[[1]]$content_sha256, build)
}

# Compare exact multiplicities, including duplicate candidates and NULLs.
# Two whole-view EXCEPT ALL operations spill several GiB for 1M input rows.
check_restored_views <- function(db) {
  compare <- function(table, where = "") {
    name <- sql_name(db, table)
    diff <- paste0(
      "SELECT * EXCLUDE (balance) FROM (SELECT *, 1 AS balance FROM prior.",
      name,
      where,
      " UNION ALL SELECT *, -1 AS balance FROM current_run.",
      name,
      where,
      ") GROUP BY ALL HAVING sum(balance) <> 0 LIMIT 1"
    )
    if (nrow(DBI::dbGetQuery(db, diff))) stop("Restored view changed: ", table)
  }
  compare("candidates")
  # Both physical checks verify these ordinals are contiguous and identical.
  # Filter before expanding the wide evidence rows into individual values.
  n <- DBI::dbGetQuery(db, "SELECT row_count FROM prior.runs")$row_count
  batch <- 32768L
  for (first in seq.int(1L, n, by = batch)) {
    compare("evidence", sprintf(" WHERE snapshot_row BETWEEN %d AND %d", first, min(n, first + batch - 1L)))
  }
  TRUE
}

check_restoration <- function(before, after) {
  stopifnot(identical(verify_snapshot(before)$content, verify_snapshot(after)$content))
  db <- attach_snapshots(before, after)
  on.exit(DBI::dbDisconnect(db, shutdown = TRUE))
  check_restored_views(db)
}
