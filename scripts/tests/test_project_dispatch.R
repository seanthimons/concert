source("scripts/session-benchmark/session.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)
source("inst/scripts/curation_snapshots.R", local = TRUE)

publish_newer_run <- function(root, recipe, id) {
  source("scripts/session-benchmark/session.R", local = TRUE)
  source("inst/scripts/curation_project.R", local = TRUE)
  source("inst/scripts/curation_snapshots.R", local = TRUE)
  p <- open_curation_project(file.path(root, "project"), "input.csv", "second")
  on.exit(close_curation_project(p))
  out <- file.path(root, id)
  run <- with_session_responses(out, with_curation_project(p, concert::curate_iterate(recipe, out, verbose = FALSE)))
  job <- prepare_project_snapshot(p, run, file.path(out, "run_lock.json"), recipe, "source_key", id)
  list(status = finish_project_snapshot(p, job), first = run$state$accepted_identity_state$accepted_dtxsid[1])
}

testthat::test_that("a later publication during search cannot become the earlier run's predecessor", {
  root <- withr::local_tempdir()
  input <- file.path(root, "input.csv")
  write_session_input(input, 5L)
  recipe <- file.path(root, "decisions.R")
  newer <- file.path(root, "corrections.R")
  writeLines(
    c(
      paste("input_path <-", deparse(input)),
      'tag_map <- list(chemical="Name", casrn="CASRN", result="Result", unit="Unit")',
      "header_row <- 1L",
      "harmonize <- TRUE"
    ),
    recipe
  )
  vocab <- session_vocabulary(10L)
  changes <- data.frame(
    column = c("chemical", "casrn"),
    pattern = c(vocab$chemical[1], vocab$casrn[1]),
    replacement = c(vocab$chemical[10], vocab$casrn[10]),
    match_mode = "literal_exact"
  )
  writeLines(c(readLines(recipe), paste("value_corrections <-", paste(deparse(changes), collapse = "\n"))), newer)
  p <- open_curation_project(file.path(root, "project"), basename(input), "first", TRUE)
  withr::defer(close_curation_project(p))
  tags <- list(chemical = "Name", casrn = "CASRN", result = "Result", unit = "Unit")
  initial <- project_checkpoint(p, project_view(p), input, tags)
  out <- file.path(root, "earlier")
  # Force a deterministic interleaving during search, before the first review.
  search <- concert:::search_cas_columns
  during_search <- function() {
    testthat::local_mocked_bindings(
      search_cas_columns = function(...) {
        answer <- callr::r(publish_newer_run, list(root, newer, "newer"), user_profile = FALSE)
        testthat::expect_identical(answer$status, "advanced")
        testthat::expect_identical(answer$first, "DTXSID90000010")
        search(...)
      },
      .package = "concert"
    )
    with_session_responses(root, with_curation_project(p, concert::curate_iterate(recipe, out, verbose = FALSE)))
  }
  testthat::expect_error(during_search(), "Stale project")
  testthat::expect_false(file.exists(file.path(out, "run_lock.json")))
  testthat::expect_identical(current_project_snapshot(p)$run_id, "newer")
  testthat::expect_identical(project_view(p)$head$revision, initial$head$revision)
  # After observing the newer head, an intentional run may advance it.
  latest <- publish_newer_run(root, recipe, "intentional")
  testthat::expect_identical(latest$status, "advanced")
  testthat::expect_identical(latest$first, "DTXSID90000001")
  testthat::expect_identical(current_project_snapshot(p)$run_id, "intentional")
})
