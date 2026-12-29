source("scripts/session-benchmark/recovery.R")

testthat::test_that("a Shiny choice survives headless replay, cache eviction and restart", {
  dir <- withr::local_tempdir()
  result <- review_restart_trial(dir)
  testthat::expect_identical(result$accepted, c("DTXSID90000001", NA_character_))
  testthat::expect_identical(result$observed, 2L)
  testthat::expect_true(result$evidence)
})

testthat::test_that("independent writers, interrupted saves and damaged copies cannot overwrite history", {
  result <- concurrency_trial(withr::local_tempdir(), 8L)
  testthat::expect_identical(result$won, 1L)
  testthat::expect_identical(result$stale, 1L)
  testthat::expect_equal(result$durable, 10L)
  testthat::expect_equal(result$cache_keys, 399L)
  testthat::expect_true(result$restored)
  testthat::expect_true(result$lock_failures == 2L)
})
