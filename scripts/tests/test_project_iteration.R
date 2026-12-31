source("scripts/session-benchmark/retention.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)

testthat::test_that("the same project drives headless runs, iteration locks and immutable snapshot publication", {
  root <- file.path(withr::local_tempdir(), "synthetic")
  snapshot_fixture_run(root, 19L)
  original <- readRDS(file.path(root, "iteration.rds"))
  decisions <- file.path(root, "decisions.R")
  input <- file.path(root, "input.csv")
  work <- file.path(root, "project-run")
  p <- open_curation_project(file.path(root, "local"), "input.csv", "analyst", TRUE)
  withr::defer(close_curation_project(p))
  iterate <- function(check = FALSE) {
    with_session_responses(
      root,
      with_curation_project(p, concert::curate_iterate(decisions, work, verbose = FALSE, check_lock = check))
    )
  }
  first <- iterate()
  testthat::expect_identical(first$state$project_view, project_view(p))
  testthat::expect_identical(first$state$resolution_state, original$state$resolution_state)
  testthat::expect_identical(first$state$toxval_output, original$state$toxval_output)
  testthat::expect_true(iterate(TRUE)$current)
  lock <- file.path(work, "run_lock.json")
  job <- prepare_project_snapshot(p, first, lock, decisions, "source_key", "baseline")
  testthat::expect_identical(finish_project_snapshot(p, job), "advanced")
  testthat::expect_true(iterate(TRUE)$current)
  state <- first$state
  flagged <- concert:::set_row_flags(state$resolution_state, 2L, "FOLLOW-UP", "source check")
  next_view <- save_project_fields(
    p,
    project_view(p),
    list(flags = project_flags(flagged, state$merged_chemical_tags)),
    "flag"
  )
  testthat::expect_false(iterate(TRUE)$current)
  second <- iterate()
  testthat::expect_identical(second$state$project_view, next_view)
  testthat::expect_identical(second$state$resolution_state$row_flag, flagged$row_flag)
  testthat::expect_true(iterate(TRUE)$current)
  testthat::expect_identical(current_project_snapshot(p)$run_id, "baseline")
  plain <- function(...) {
    concert::curate_headless(
      input,
      tag_map = state$tag_map,
      header_row = 1L,
      write_files = FALSE,
      harmonize = TRUE,
      verbose = FALSE,
      ...
    )
  }
  result <- with_session_responses(root, with_curation_project(p, plain()))
  testthat::expect_identical(result$row_data$row_flag, flagged$row_flag)
  testthat::expect_identical(result$data, second$state$toxval_output)
  testthat::expect_error(
    with_session_responses(
      root,
      with_curation_project(p, plain(row_flags = data.frame(name = "Analyte 0002", flag = "BAD")))
    ),
    "project"
  )
  testthat::expect_null(getOption("concert.local_project"))
  testthat::expect_true(all(is.na(with_session_responses(root, plain())$row_data$row_flag)))
  testthat::expect_false(file.exists(file.path(work, "cache", "identity_state.rds")))
  replay <- file.path(work, "replay.R")
  testthat::expect_true(any(grepl("source check", readLines(replay), fixed = TRUE)))
  # The portable output is replayed without SQLite and must match the project.
  with_session_responses(root, {
    env <- new.env(parent = globalenv())
    replayed <- source(replay, local = env)$value
    testthat::expect_identical(replayed$row_data$row_flag, flagged$row_flag)
    list()
  })
})

testthat::test_that("a portable flag never broadens to a second identical name", {
  root <- withr::local_tempdir()
  source("scripts/session-benchmark/recovery.R", local = TRUE)
  df <- review_fixture()
  flag <- concert:::set_row_flags(df, 2L, "FOLLOW-UP", "source check")
  fields <- list(flags = project_flags(flag, list(chemical = "Name")))
  spec <- concert:::project_replay_overrides(list(fields = fields))
  testthat::expect_identical(concert::apply_review_overrides(df, spec)$row_flag, flag$row_flag)
  env <- new.env(parent = globalenv())
  eval(parse(text = concert:::review_overrides_function_literal(spec)), envir = env)
  testthat::expect_identical(env$apply_review_overrides(df[2:1, ])$row_flag, rev(flag$row_flag))
})

testthat::test_that("attached runs refuse a second writer and protect a legacy ledger workspace before changing any file", {
  root <- withr::local_tempdir()
  input <- file.path(root, "sample.csv")
  write_session_input(input, 3L)
  settings <- file.path(root, "decisions.R")
  writeLines(c(paste("input_path <-", deparse(input)), 'tag_map <- list(chemical = "Name")'), settings)
  p <- open_curation_project(file.path(root, "local"), "sample.csv", "analyst", TRUE)
  withr::defer(close_curation_project(p))
  target <- file.path(root, "analysis")
  stopifnot(dir.create(target))
  run <- function() {
    with_session_responses(root, with_curation_project(p, concert::curate_iterate(settings, target, verbose = FALSE)))
  }
  marker <- file.path(target, ".concert-writing")
  stopifnot(dir.create(marker))
  testthat::expect_error(run(), "busy")
  testthat::expect_true(dir.exists(marker))
  stopifnot(unlink(marker, recursive = TRUE) == 0L)
  cache <- file.path(target, "cache")
  stopifnot(dir.create(cache))
  old <- file.path(cache, "identity_state.rds")
  saveRDS("ordinary", old)
  testthat::expect_error(run(), "separate")
  testthat::expect_true(file.exists(old))
  testthat::expect_false(dir.exists(marker))
  testthat::expect_false(file.exists(file.path(target, "status.md")))
})
