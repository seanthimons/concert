source("scripts/tests/snapshot_fixture.R")
source("inst/scripts/curation_snapshots.R", local = TRUE)

testthat::test_that("a verified archive reproduces the complete SQL comparison and evidence", {
  root <- withr::local_tempdir()
  a <- do.call(write_run_snapshot, fixture_snapshot(root, "a"))
  new <- fixture_snapshot(root, "b", c("00004", "00001", "00002"))
  new$iteration$state$resolution_state$consensus_status[3] <- "manual"
  b <- do.call(write_run_snapshot, new)
  report <- compare_snapshots(a$path, b$path)
  testthat::expect_identical(report$change, c("changed", "removed", "added"))
  testthat::expect_identical(report$source_key, c("00002", "00003", "00004"))
  archive <- archive_snapshot(b$path, file.path(root, "archive"))
  restored <- restore_snapshot(archive$path, archive$sha256, file.path(root, "restore.duckdb"))
  testthat::expect_identical(restored$content, b$content)
  testthat::expect_identical(report, compare_snapshots(a$path, restored$path))
  testthat::expect_true(file.exists(b$path))
  testthat::expect_true(check_restoration(b$path, restored$path))
})

testthat::test_that("missing or corrupt tables and invalid manifests cannot be restored", {
  root <- withr::local_tempdir()
  a <- do.call(write_run_snapshot, fixture_snapshot(root, "safe"))
  archive <- archive_snapshot(a$path, file.path(root, "archive"))
  target <- file.path(root, "bad.duckdb")
  testthat::expect_error(restore_snapshot(archive$path, "wrong", target), "manifest")
  part <- file.path(archive$path, "rows.parquet")
  Sys.chmod(part, "0600")
  writeBin(as.raw(1:10), part)
  testthat::expect_error(restore_snapshot(archive$path, archive$sha256, target), "checksum")
  unlink(part)
  testthat::expect_error(restore_snapshot(archive$path, archive$sha256, target), "checksum")
  testthat::expect_false(file.exists(target))
  testthat::expect_identical(verify_snapshot(a$path), a)
})

testthat::test_that("archive candidates exclude the newest completed, protected and unfinished runs", {
  # Receipt order follows completion time within a project, newest first.
  ids <- c("incomplete", "latest", "recovery", "current", "older", "reader", "baseline", "archive", "unreviewed")
  receipts <- lapply(ids, function(id) {
    list(
      run_id = id,
      done = id != "incomplete",
      review_complete = id != "unreviewed",
      recovery = as.integer(id == "recovery")
    )
  })
  protect <- c("current", "reader", "baseline")
  testthat::expect_identical(snapshot_archive_candidates(receipts, 1L, protect), receipts[c(5, 8)])
  testthat::expect_identical(snapshot_archive_candidates(receipts, 3L, protect), receipts[8])
  testthat::expect_length(snapshot_archive_candidates(receipts, 20L, protect), 0L)
  testthat::expect_error(snapshot_archive_candidates(receipts, 0L, protect))
  testthat::expect_error(snapshot_archive_candidates(c(receipts, receipts[1]), 1L, protect))
  testthat::expect_error(snapshot_archive_candidates(receipts, 1L, "unknown"))
})
