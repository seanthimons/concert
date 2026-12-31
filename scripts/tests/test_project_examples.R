source("scripts/session-benchmark/retention.R", local = TRUE)

testthat::test_that("the installed skill can create, reopen, publish and restore a project", {
  skill <- readLines("inst/skills/concert-curate/SKILL.md")
  a <- match("## Optional local review projects", skill)
  b <- match("## Optional read-only DuckDB snapshots", skill)
  testthat::expect_true(!is.na(a) && a < b)
  examples <- skill[a:b]
  code <- function(title) {
    after <- seq_along(examples) > match(title, examples)
    begin <- min(which(after & examples == "```r"))
    end <- min(which(seq_along(examples) > begin & examples == "```"))
    parse(text = examples[(begin + 1L):(end - 1L)])
  }
  root <- withr::local_tempdir()
  seed <- snapshot_fixture_run(file.path(root, "seed"), 19L)
  input_path <- file.path(seed, "input.csv")
  decisions_path <- file.path(seed, "decisions.R")
  recorded_by <- "first reviewer"
  project_dir <- file.path(root, "project")
  out_dir <- file.path(root, "review")
  backup_dir <- file.path(root, "backup")
  restore_dir <- file.path(root, "restored")
  key <- "source_key"
  eval(code("### Create or reopen a review"))
  with_session_responses(root, eval(code("### Run a headless review")))
  testthat::expect_true(iteration$done)
  eval(code("### Publish and back up a project"))
  testthat::expect_identical(status, "advanced")
  testthat::expect_true(file.exists(receipt$manifest))
  eval(code("### Restore a separate copy"))
  testthat::expect_identical(store$current_project_snapshot(restored)$run_id, run_id)
  testthat::expect_identical(store$project_view(restored), in_review_project(store$project_view))
  store$close_curation_project(restored)
  testthat::expect_null(getOption("concert.local_project"))
})
