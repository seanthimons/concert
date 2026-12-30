source("scripts/session-benchmark/recovery.R")
source("inst/scripts/curation_project.R", local = TRUE)

local_project <- function(root, actor = "reviewer", create = TRUE, env = parent.frame()) {
  path <- file.path(root, "review")
  project <- open_curation_project(path, "samples.csv", actor, create = create)
  withr::defer(close_curation_project(project), envir = env)
  project
}

fixture_input <- function(root) {
  file <- file.path(root, "samples.csv")
  utils::write.csv(review_fixture()[c("chemical", "source_key")], file, row.names = FALSE)
  file
}

testthat::test_that("only an explicitly created project can own the review for this source", {
  root <- withr::local_tempdir()
  input <- fixture_input(root)
  path <- file.path(root, "review")
  testthat::expect_error(local_project(root, create = FALSE), "exist")
  p <- local_project(root)
  testthat::expect_true(file.exists(file.path(path, "state.sqlite")))
  testthat::expect_error(local_project(root), "fresh")
  testthat::expect_error(open_curation_project(path, "another.csv", "analyst"), "source")
  testthat::expect_error(open_curation_project(path, "samples.csv", " "), "recorded_by")
  v <- project_view(p)
  testthat::expect_identical(v$head$revision, 0L)
  v <- project_checkpoint(p, v, input, list(chemical = "Name"))
  testthat::expect_identical(v$head$revision, 1L)
  other <- local_project(root, "analyst", FALSE)
  testthat::expect_identical(project_view(other), v)
  testthat::expect_identical(project_checkpoint(other, v, input, list(chemical = "Name")), v)
  cat("new,003\n", file = input, append = TRUE)
  testthat::expect_error(project_checkpoint(other, v, input, list(chemical = "Name")), "changed")
  newer <- project_checkpoint(other, v, input, list(chemical = "Name"), accept_changed = TRUE)
  testthat::expect_identical(newer$head$revision, 2L)
  testthat::expect_identical(project_view(p), newer)
})
