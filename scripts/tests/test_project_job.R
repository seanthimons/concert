source("scripts/session-benchmark/session.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)

testthat::test_that("a cancelled search cannot resume against an intervening project revision", {
  root <- withr::local_tempdir()
  path <- file.path(root, "input.csv")
  write_session_input(path, 5L)
  p <- open_curation_project(file.path(root, "project"), basename(path), "first", TRUE)
  withr::defer(close_curation_project(p))
  other <- open_curation_project(p$path, p$source, "second")
  withr::defer(close_curation_project(other))
  input <- concert::stage_ingest(path, list(chemical = "Name"), header_row = 1L)
  session <- shiny::MockShinySession$new()
  withr::defer(session$close())
  with_curation_project(
    p,
    shiny::withReactiveDomain(
      session,
      shiny::isolate({
        store <- shiny::reactiveValues(
          project = getOption("concert.local_project"),
          file_info = data.frame(name = basename(path), datapath = path),
          clean = input$clean_data,
          detection = input$detection,
          column_tags = input$tag_map
        )
        controller <- concert:::curation_controller(store, session)
        controller$submit()
        controller$cancel()
        pending <- store$pending_search
        view <- project_checkpoint(other, project_view(other), path, input$tag_map)
        testthat::expect_error(controller$submit(resume = TRUE), "project")
        testthat::expect_false(store$curation_busy)
        testthat::expect_identical(store$pending_search, pending)
        testthat::expect_identical(project_view(p), view)
        # Starting explicitly after the edit adopts the newer revision.
        controller$submit()
        controller$cancel()
        controller$submit(resume = TRUE)
        testthat::expect_true(store$curation_busy)
        controller$cancel()
      })
    )
  )
})

testthat::test_that("a worker can prepare a review but only a current submission can commit it", {
  root <- withr::local_tempdir()
  path <- file.path(root, "input.csv")
  write_session_input(path, 5L)
  p <- open_curation_project(file.path(root, "project"), "input.csv", "tester", TRUE)
  withr::defer(close_curation_project(p))
  state <- concert::stage_ingest(path, list(chemical = "Name"), header_row = 1L)
  store <- new.env(parent = emptyenv())
  store$file_info <- data.frame(name = basename(path), datapath = path)
  store$clean <- state$clean_data
  store$detection <- state$detection
  store$column_tags <- state$tag_map
  with_curation_project(
    p,
    with_session_responses(root, {
      store$project <- getOption("concert.local_project")
      request <- concert:::prepare_curation_job(store)
      reject_handle <- function(x) stop("captured a live handle")
      serialized <- serialize(request$job, NULL, refhook = reject_handle)
      testthat::expect_false(length(grepRaw("synthetic", serialized)) > 0L)
      steps <- character()
      answer <- concert:::compute_curation_job(unserialize(serialized), function(stage, msg) steps <<- c(steps, stage))
      testthat::expect_true(is.raw(serialize(answer, NULL, refhook = reject_handle)))
      testthat::expect_true(all(c("dedup", "enrichment", "review") %in% steps))
      testthat::expect_identical(project_view(p)$head$revision, 0L)
      testthat::expect_null(store$resolution_state)
      store$detection$header_rows <- 2:3
      testthat::expect_error(concert:::commit_curation_job(store, request, answer), "changed")
      testthat::expect_identical(project_view(p)$head$revision, 0L)
      testthat::expect_null(store$resolution_state)
      store$detection <- state$detection
      concert:::commit_curation_job(store, request, answer)
      testthat::expect_identical(project_view(p)$head$revision, 1L)
      testthat::expect_identical(store$project_view, project_view(p))
      testthat::expect_identical(store$resolution_state$consensus_dtxsid, session_vocabulary(5L)$dtxsid)
      fresh <- concert:::prepare_curation_job(store)
      late <- concert:::compute_curation_job(fresh$job, function(...) NULL)
      save_project_fields(p, project_view(p), list(flags = NULL), "another reviewer")
      testthat::expect_error(concert:::commit_curation_job(store, fresh, late), "Stale")
      testthat::expect_identical(store$project_view$head$revision, 1L)
      list()
    })
  )
})
