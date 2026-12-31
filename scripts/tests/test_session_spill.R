source("inst/scripts/curation_snapshots.R", local = TRUE)

testthat::test_that("readers spill to private temporary storage away from the published file", {
  root <- withr::local_tempdir()
  path <- file.path(root, "published.duckdb")
  writer <- analytical_db(path)
  DBI::dbExecute(writer, "CREATE TABLE source_rows AS SELECT 1 AS source_key")
  DBI::dbDisconnect(writer, shutdown = TRUE)
  Sys.chmod(path, "0400")

  # Hold one reader open while another process actually spills to disk.
  reader <- analytical_db(path, TRUE)
  withr::defer(DBI::dbDisconnect(reader, shutdown = TRUE))
  sql <- "SELECT current_setting('temp_directory') AS dir"
  here <- DBI::dbGetQuery(reader, sql)$dir
  testthat::expect_identical(dirname(here), tempdir())

  other <- callr::r(
    function(path, sql) {
      source("inst/scripts/curation_snapshots.R", local = TRUE)
      db <- analytical_db(path, TRUE)
      on.exit(DBI::dbDisconnect(db, shutdown = TRUE))
      dir <- DBI::dbGetQuery(db, sql)$dir
      DBI::dbExecute(db, "SET memory_limit='24MB'")
      DBI::dbExecute(
        db,
        "CREATE TEMP TABLE exercise AS SELECT hash(i) AS x, hash(i+1) AS y, hash(i+2) AS z, hash(i+3) AS w
         FROM range(1200000) t(i)"
      )
      files <- DBI::dbGetQuery(db, "SELECT * FROM duckdb_temporary_files()")
      stopifnot(nrow(files) > 0L, all(dirname(files$path) == dir), sum(files$size) > 0)
      DBI::dbDisconnect(db, shutdown = TRUE)
      on.exit(NULL)
      list(dir = dir, cleaned = !length(list.files(dir)))
    },
    list(path, sql),
    user_profile = FALSE
  )
  testthat::expect_false(identical(here, other$dir))
  testthat::expect_true(other$cleaned)
  testthat::expect_identical(list.files(root, all.files = TRUE, no.. = TRUE), basename(path))
  testthat::expect_identical(DBI::dbGetQuery(reader, "SELECT * FROM source_rows")$source_key, 1L)
})
