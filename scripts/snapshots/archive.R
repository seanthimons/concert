source("scripts/snapshots/publish.R")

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

# Both physical copies have passed full column-by-column verification. Also
# compare the derived views as multisets so repeated candidates are counted.
check_restoration <- function(before, after) {
  stopifnot(identical(verify_snapshot(before)$content, verify_snapshot(after)$content))
  db <- attach_snapshots(before, after)
  on.exit(DBI::dbDisconnect(db, shutdown = TRUE))
  for (table in c("candidates", "evidence")) {
    name <- sql_name(db, table)
    a <- paste0("SELECT * FROM prior.", name)
    b <- paste0("SELECT * FROM current_run.", name)
    diff <- paste0("(", a, " EXCEPT ALL ", b, ") UNION ALL (", b, " EXCEPT ALL ", a, ") LIMIT 1")
    if (nrow(DBI::dbGetQuery(db, diff))) stop("Restored view changed: ", table)
  }
  TRUE
}
