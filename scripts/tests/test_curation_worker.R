# Two live Shiny domains in one R process. The first child has no network
# access. Delaying the parent's poll makes the queue test deterministic.
source("scripts/session-benchmark/session.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)

wait_for_worker <- function(session, done, seconds = 45) {
  until <- Sys.time() + seconds
  while (!done() && Sys.time() < until) {
    Sys.sleep(0.05)
    session$elapse(250L)
  }
  testthat::expect_true(done())
}

testthat::test_that("one supervised worker services two sessions and honours pending cancellation", {
  root <- withr::local_tempdir()
  path <- file.path(root, "input.csv")
  write_session_input(path, 5L)
  p <- open_curation_project(file.path(root, "project"), basename(path), "tester", TRUE)
  withr::defer(close_curation_project(p))
  data <- concert::stage_ingest(path, list(chemical = "Name"), header_row = 1L)
  with_session_responses(root, {
    # Populate the shared disk cache in the parent. No process-local mock or
    # lookup environment will follow the request into the new R process.
    seed <- concert:::run_curation_pipeline(data$clean_data, data$tag_map, original_data = data$clean_data)
    concert:::postprocess_curation_candidates(seed$results, data$tag_map)
    testthat::expect_identical(seed$results$consensus_dtxsid, session_vocabulary(5L)$dtxsid)
    list()
  })
  withr::local_options(list(
    concert.chemical_cache = file.path(root, "lookup"),
    ComptoxR.ctx_burl = "https://example.org/ctx-api/",
    concert.cichem_path = FALSE,
    concert.pubchem_path = FALSE,
    concert.lookup_session = concert:::lookup_session(TRUE, FALSE)
  ))
  withr::local_envvar(ctx_api_key = "synthetic")
  worker <- new.env(parent = emptyenv())
  launch <- concert:::launch_curation_worker
  testthat::local_mocked_bindings(
    launch_curation_worker = function(job, directory) {
      worker$child <- launch(job, directory)
      worker$child
    },
    .package = "concert"
  )
  first <- shiny::MockShinySession$new()
  second <- shiny::MockShinySession$new()
  withr::defer(first$close())
  withr::defer(second$close())
  init <- function(session) {
    shiny::withReactiveDomain(session, {
      store <- shiny::reactiveValues(
        file_info = data.frame(name = basename(path), datapath = path),
        clean = data$clean_data,
        column_tags = data$tag_map,
        detection = data$detection
      )
      concert::mod_run_curation_server("curation", store)
      session$flushReact()
      store
    })
  }
  a <- init(first)
  b <- init(second)
  shiny::isolate({
    with_curation_project(p, a$project <- getOption("concert.local_project"))
    first$setInputs(`curation-run_curation` = 1)
    testthat::expect_true(a$curation_busy)
    testthat::expect_null(a$resolution_state)
    second$setInputs(`curation-run_curation` = 1)
    testthat::expect_match(b$curation_status, "Queued")
    second$setInputs(`curation-cancel_curation` = 1)
    testthat::expect_false(b$curation_busy)
    testthat::expect_identical(b$curation_status, "cancelled")
    second$setInputs(`curation-resume_curation` = 1)
    testthat::expect_match(b$curation_status, "Queued")
    wait_for_worker(first, function() !a$curation_busy)
    testthat::expect_identical(a$curation_status, "completed")
    testthat::expect_identical(a$resolution_state$consensus_dtxsid, session_vocabulary(5L)$dtxsid)
    testthat::expect_identical(project_view(p)$head$revision, 1L)
    testthat::expect_null(a$pending_search)
    wait_for_worker(second, function() !b$curation_busy)
    testthat::expect_identical(b$curation_status, "completed")
    testthat::expect_identical(a$resolution_state$consensus_dtxsid, b$resolution_state$consensus_dtxsid)
    testthat::expect_length(concert:::.curation_queue$waiting, 0L)

    reviewed <- a$resolution_state
    baseline <- a$script_baseline_state
    checkpoint <- project_view(p)
    first$setInputs(`curation-run_curation` = 2)
    worker$child$kill()
    wait_for_worker(first, function() !a$curation_busy)
    testthat::expect_identical(a$curation_status, "failed")
    testthat::expect_match(a$curation_error, "stopped unexpectedly")
    testthat::expect_identical(a$resolution_state, reviewed)
    testthat::expect_identical(a$script_baseline_state, baseline)
    testthat::expect_identical(a$project_view, checkpoint)
    first$setInputs(`curation-resume_curation` = 1)
    testthat::expect_true(worker$child$is_alive())
    first$setInputs(`curation-cancel_curation` = 1)
    testthat::expect_false(worker$child$is_alive())
    testthat::expect_identical(a$curation_status, "cancelled")
    first$setInputs(`curation-resume_curation` = 2)
    changed <- reviewed
    changed$row_flag[1] <- "BAD"
    a$resolution_state <- changed
    wait_for_worker(first, function() !a$curation_busy)
    testthat::expect_identical(a$curation_status, "failed")
    testthat::expect_match(a$curation_error, "review changed")
    testthat::expect_identical(a$resolution_state, changed)
    testthat::expect_identical(project_view(p), checkpoint)
    testthat::expect_length(concert:::.curation_queue$waiting, 0L)
  })
})
