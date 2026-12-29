# Standalone, opt-in writer for a trusted curate_iterate() result and its final
# run_lock.json. It has no project catalog and never opens a live cache.
source("scripts/snapshots/db.R")
source("scripts/snapshots/tables.R")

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
  if (
    length(required) != 2L ||
      !all(file.exists(paths)) ||
      !all(normalizePath(required, mustWork = TRUE) %in% normalizePath(paths)) ||
      !all(vapply(paths, file_sha256, character(1)) == files)
  ) {
    stop("Files changed since the run lock")
  }
  text
}

# Hash typed columns individually so checking a large frame never requires
# serializing a second complete copy of it.
frame_checksum <- function(df) value_sha256(vapply(df, value_sha256, character(1)))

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
  text <- snapshot_lock(iteration, lock, decisions)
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
    run_lock = text,
    source_key_column = key,
    source_sha256 = file_sha256(iteration$state$input_path),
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

verify_snapshot <- function(path, expected = NULL) {
  if (nzchar(Sys.readlink(path)) || bitwAnd(file.mode(path), as.octmode("222")) != 0L) {
    stop("Expected a sealed snapshot")
  }
  path <- normalizePath(path, mustWork = TRUE)
  if (file.exists(paste0(path, ".wal"))) {
    stop("Unexpected snapshot journal")
  }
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
    df <- DBI::dbGetQuery(con, paste("SELECT * FROM", sql_name(con, table), "ORDER BY snapshot_row"))
    if (
      nrow(df) != checks$records[i] ||
        !identical(df$snapshot_row, seq_len(nrow(df))) ||
        !identical(df$run_id, rep(runs$run_id, nrow(df)))
    ) {
      stop("Incomplete snapshot rows")
    }
    df$snapshot_row <- df$run_id <- NULL
    if (!identical(frame_checksum(df), checks$checksum[i])) {
      stop("Snapshot checksum mismatch: ", table)
    }
    rm(df)
  }
  list(
    path = path,
    run_id = runs$run_id,
    revision = runs$decision_revision,
    done = runs$done,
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
  if (file.exists(paste0(path, ".wal"))) {
    stop("Unexpected snapshot journal")
  }
  if (!file.exists(path)) {
    private <- tempfile(".building-", tmpdir = parent)
    stopifnot(dir.create(private, mode = "0700"))
    on.exit(unlink(private, recursive = TRUE, expand = FALSE), add = TRUE)
    stage <- file.path(private, "run.duckdb")
    build(stage)
    stopifnot(Sys.chmod(stage, "0400"))
    verified <- verify_snapshot(stage, expected)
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
