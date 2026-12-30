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
fixture_choice <- function(df = review_fixture(), row = 1L) {
  list(
    selector = list(original_row_id = row, chemical = "Mixture A"),
    action = "retain_unresolved",
    scope = "aggregate",
    conflict = "scope",
    reason = "No registry match",
    evidence_reference = "fixture:review",
    evidence_fingerprint = concert::identity_evidence_fingerprint(df, row)
  )
}

testthat::test_that("a durable decision is idempotent, rejects stale edits and reports changed evidence", {
  root <- withr::local_tempdir()
  df <- review_fixture()
  p <- local_project(root)
  v <- project_checkpoint(p, project_view(p), fixture_input(root), list(chemical = "Name"))
  other <- local_project(root, "another reviewer", FALSE)
  first <- project_decision(p, v, df, fixture_choice(), "request-1")
  competing <- project_decision(other, v, df, fixture_choice(df, 2L), "request-2")
  testthat::expect_identical(commit_project_event(p, first), 2L)
  testthat::expect_identical(commit_project_event(other, first), 2L)
  testthat::expect_error(commit_project_event(other, competing), "Stale")
  testthat::expect_error(
    commit_project_event(other, project_decision(other, v, df, fixture_choice(df, 2L), "request-1")),
    "reused"
  )
  latest <- project_view(other)
  testthat::expect_length(latest$records, 1L)
  replayed <- project_replay(latest, df)
  expected <- concert::apply_identity_decisions(list(resolution_state = df), list(fixture_choice()))
  testthat::expect_identical(replayed$resolution_state, expected$resolution_state)
  df$dtxsid_chemical[1] <- "DTXSID90000002"
  testthat::expect_error(project_decision(p, latest, df, fixture_choice(), "changed"), "evidence changed")
  testthat::expect_equal(nrow(project_replay(latest, df, "report")$identity_drift), 1L)
  testthat::expect_identical(project_view(p), latest)
})
