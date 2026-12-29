source("scripts/tests/snapshot_fixture.R")
source("scripts/snapshots/publish.R")

testthat::test_that("an explicit snapshot preserves source attribution and review status without touching the ledger", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "run-a")
  desc <- do.call(write_run_snapshot, args)
  testthat::expect_equal(desc$revision, 2)
  testthat::expect_false(desc$done)
  testthat::expect_identical(desc, do.call(write_run_snapshot, args))
  testthat::expect_false(file.exists(paste0(desc$path, ".wal")))
  db <- analytical_db(desc$path, read_only = TRUE)
  withr::defer(DBI::dbDisconnect(db, shutdown = TRUE))
  select <- function(sql) DBI::dbGetQuery(db, sql)
  testthat::expect_identical(select("SELECT source_key FROM pending")$source_key, "00001")
  testthat::expect_identical(
    select("SELECT source_key FROM decisions_applied WHERE row_flag='FOLLOW-UP'")$source_key,
    "00001"
  )
  testthat::expect_equal(select("SELECT count(*) AS n FROM drift")$n, 0)
  testthat::expect_equal(select("SELECT count(*) AS n FROM candidates")$n, 6)
  testthat::expect_identical(
    select("SELECT role FROM candidates WHERE dtxsid='DTXSID888'")$role,
    "vocabulary_name_candidate"
  )
  testthat::expect_identical(select("SELECT cid FROM candidates WHERE source='pubchem'")$cid, "123")
  testthat::expect_identical(
    select("SELECT value FROM evidence WHERE source_key='00003' AND field='chemical'")$value,
    "Sample"
  )
  testthat::expect_error(DBI::dbExecute(db, 'DELETE FROM "rows"'), "read-only|read.only")
})

testthat::test_that("invalid locks, shifted keys and conflicting publications fail closed", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "run-b")
  bad <- args
  bad$iteration$state$resolution_state$key <- c("a", "a", "b")
  testthat::expect_error(do.call(write_run_snapshot, bad), "source key")
  bad$iteration$state$resolution_state$key <- c("a", "", "b")
  testthat::expect_error(do.call(write_run_snapshot, bad), "source key")
  bad <- args
  bad$iteration$done <- TRUE
  testthat::expect_error(do.call(write_run_snapshot, bad), "lock")
  bad <- args
  bad$iteration$pending$row_index <- 1L
  testthat::expect_error(do.call(write_run_snapshot, bad), "lineage")
  testthat::expect_false(file.exists(args$path))
  desc <- do.call(write_run_snapshot, args)
  changed <- args
  changed$iteration$state$resolution_state$chemical[1] <- "changed"
  testthat::expect_error(do.call(write_run_snapshot, changed), "conflict")
  cat("# stale", file = args$decisions, append = TRUE)
  testthat::expect_error(do.call(write_run_snapshot, args), "lock")
  testthat::expect_identical(desc$sha256, digest::digest(file = desc$path, algo = "sha256"))
})

testthat::test_that("an unsealed or changed snapshot cannot be trusted for publication", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "damaged")
  args$iteration$state$review_decision_evidence <- list(decisions = list(list(reason = "Kept for review")))
  desc <- do.call(write_run_snapshot, args)
  Sys.chmod(desc$path, "0600")
  testthat::expect_error(verify_snapshot(desc$path), "sealed")
  db <- analytical_db(desc$path)
  tryCatch(
    {
      testthat::expect_match(DBI::dbReadTable(db, "review_evidence")$record, "Kept for review")
      DBI::dbExecute(db, 'UPDATE "rows" SET chemical = NULL WHERE snapshot_row = 1')
      DBI::dbExecute(db, "CHECKPOINT")
    },
    finally = DBI::dbDisconnect(db, shutdown = TRUE)
  )
  Sys.chmod(desc$path, "0400")
  testthat::expect_error(verify_snapshot(desc$path), "checksum")
  testthat::expect_error(do.call(write_run_snapshot, args), "checksum")
})
