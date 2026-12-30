source("scripts/session-benchmark/project-retention.R", local = TRUE)

testthat::test_that("the storage measurement uses real complete and unresolved iterations and preserves their pointers", {
  for (rows in c(19L, 20L)) {
    root <- file.path(withr::local_tempdir(), "case")
    snapshot_fixture_run(root, rows, project = TRUE)
    report <- project_retention_trial(root, rows, 1L)
    testthat::expect_true(report$verified)
    testthat::expect_identical(report$status, if (rows == 19L) "advanced" else "reconcile")
    testthat::expect_equal(report$pending, rows %/% 20L)
    testthat::expect_equal(report$rows, rows)
    testthat::expect_gt(report$archived_bytes, 0)
    testthat::expect_gt(report$plain_bytes, 0)
    testthat::expect_error(project_retention_trial(root, rows, 1L), "fresh")
  }
})
