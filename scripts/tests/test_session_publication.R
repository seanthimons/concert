source("scripts/session-benchmark/publication.R")

testthat::test_that("a reader survives worker death, duplicate requests, late builds and later edits", {
  root <- withr::local_tempdir()
  result <- publication_trial(root)
  testthat::expect_identical(result$current, "D")
  testthat::expect_identical(result$revision, 1L)
  testthat::expect_equal(result$registered, 6L)
  testthat::expect_equal(result$advanced, 3L)
  testthat::expect_equal(result$reconcile, 3L)
  testthat::expect_equal(result$events, 1L)
  testthat::expect_true(result$old_reader)
  testthat::expect_true(result$recovered)
})
