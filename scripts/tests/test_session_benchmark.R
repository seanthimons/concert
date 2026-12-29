# Source from the project root with the release build on .libPaths().
source("scripts/session-benchmark/session.R")

testthat::test_that("fixed responses preserve source keys and leave conflicting candidates available", {
  root <- withr::local_tempdir()
  path <- file.path(root, "sample.csv")
  write_session_input(path, 100L)
  first <- run_session("headless", path, root)
  testthat::expect_equal(first$rows, 100L)
  testthat::expect_equal(first$conflicts, 5L)
  testthat::expect_identical(first$first_key, "00000001")
  testthat::expect_gt(first$lookups, 0L)
  testthat::expect_true(file.exists(file.path(root, "session.xlsx")))
  warm <- run_session("headless", path, root)
  testthat::expect_identical(first$identity, warm$identity)
  testthat::expect_equal(warm$lookups, 0L)
})

testthat::test_that("the installed Shiny app and headless stages agree on the synthetic candidates", {
  root <- withr::local_tempdir()
  path <- file.path(root, "sample.csv")
  write_session_input(path, 1020L)
  app <- run_session("shiny", path, root)
  testthat::expect_equal(app$rows, 1020L)
  testthat::expect_equal(app$conflicts, 51L)
  testthat::expect_equal(app$page, 25L)
  testthat::expect_equal(app$groups, 1000L)
  testthat::expect_gt(file.size(file.path(root, "session.xlsx")), 0L)
  script <- run_session("headless", path, root)
  testthat::expect_identical(app$identity, script$identity)
})

testthat::test_that("a completed iteration exports and restores the same row hashes and evidence", {
  source("scripts/session-benchmark/retention.R", local = TRUE)
  # The first conflict is row 20. Let the release decide completion.
  root <- file.path(withr::local_tempdir(), "completed")
  snapshot_fixture_run(root, 19L)
  iteration <- readRDS(file.path(root, "iteration.rds"))
  testthat::expect_true(iteration$done)
  testthat::expect_true(iteration$review_complete)
  original <- file.path(root, "run.duckdb")
  published <- benchmark_publication(root, file.path(root, "decisions.R"), "source_key", "done", original)
  testthat::expect_true(snapshot_eligible(verify_snapshot(original)))
  testthat::expect_equal(published$accepted, 19L)
  testthat::expect_equal(published$pending, 0L)
  copy <- file.path(root, "copy.duckdb")
  restored <- benchmark_restore(original, file.path(root, "archive"), copy)
  testthat::expect_true(restored$parity)
  db <- analytical_db(copy, read_only = TRUE)
  withr::defer(DBI::dbDisconnect(db, shutdown = TRUE))
  hashes <- DBI::dbGetQuery(db, "SELECT source_hash FROM toxval ORDER BY snapshot_row")
  testthat::expect_identical(hashes$source_hash, iteration$state$toxval_output$source_hash)
  keys <- DBI::dbGetQuery(
    db,
    'SELECT e.source_key FROM evidence e JOIN "rows" r USING (run_id, source_key, snapshot_row)
     WHERE e.field = \'source_key\' AND e.value = r.source_key ORDER BY e.snapshot_row'
  )
  testthat::expect_identical(keys$source_key, iteration$state$resolution_state$source_key)
})
