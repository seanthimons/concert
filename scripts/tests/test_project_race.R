source("scripts/session-benchmark/project-race.R", local = TRUE)

testthat::test_that("two reviewers can race across a live backup without duplicating or losing a decision", {
  root <- file.path(withr::local_tempdir(), "race")
  result <- project_race(root, rounds = 4L)
  testthat::expect_equal(result$committed, 4L)
  testthat::expect_equal(result$stale, 4L)
  testthat::expect_equal(result$retries, 4L)
  testthat::expect_equal(result$backup_revision, 3L)
  testthat::expect_equal(result$reader_revision, 1L)
  testthat::expect_equal(result$final_revision, 5L)
  testthat::expect_true(result$verified)
  testthat::expect_error(project_race(root, rounds = 4L), "fresh")
})
