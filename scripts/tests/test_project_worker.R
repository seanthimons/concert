source("scripts/session-benchmark/session.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)
source("inst/scripts/curation_snapshots.R", local = TRUE)

# Real ComptoxR in a child R process. The parent can only serve these
# loopback requests if control has returned to Shiny's event loop.
local_search_service <- function(env = parent.frame()) {
  api <- new.env(parent = emptyenv())
  api$calls <- list()
  api$block <- 2L
  api$other <- character()
  vocab <- session_vocabulary(5L)
  reply <- function(rows) {
    list(
      status = 200L,
      headers = list("Content-Type" = "application/json"),
      body = as.character(jsonlite::toJSON(rows))
    )
  }
  call <- function(req) {
    body <- rawToChar(req$rook.input$read())
    if (grepl("/chemical/search/equal", req$PATH_INFO)) {
      queries <- strsplit(body, "\n", fixed = TRUE)[[1]]
      api$calls <- c(api$calls, list(queries))
      i <- match(tolower(queries), tolower(vocab$chemical))
      response <- reply(data.frame(
        searchValue = queries,
        dtxsid = vocab$dtxsid[i],
        preferredName = vocab$chemical[i],
        searchName = "EXACT",
        rank = 9L
      ))
      if (length(api$calls) == api$block) {
        return(promises::promise(function(resolve, reject) {
          api$release <- function() resolve(response)
        }))
      }
      return(response)
    }
    api$other <- c(api$other, req$PATH_INFO)
    ids <- unlist(jsonlite::fromJSON(body), use.names = FALSE)
    i <- match(ids, vocab$dtxsid)
    if (grepl("/chemical/detail/", req$PATH_INFO)) {
      return(reply(data.frame(
        dtxsid = ids,
        preferredName = vocab$chemical[i],
        casrn = vocab$casrn[i],
        molecularWeight = 100,
        rank = 9L,
        isMarkush = FALSE
      )))
    }
    reply(data.frame(dtxsid = ids))
  }
  port <- httpuv::randomPort()
  server <- httpuv::startServer("127.0.0.1", port, list(call = call))
  # Drain disconnected sockets before the later event loop is finalized.
  withr::defer(
    {
      server$stop()
      httpuv::service(100L)
      invisible(gc())
      httpuv::service(50L)
    },
    envir = env
  )
  withr::local_envvar(
    c(ctx_api_key = "only-for-local-fixture", batch_limit = "200", no_proxy = "localhost,127.0.0.1"),
    .local_envir = env
  )
  url <- sprintf("http://127.0.0.1:%d/ctx-api/", port)
  withr::local_options(
    list(
      ComptoxR.ctx_burl = url,
      ComptoxR.chemi_burl = url,
      ComptoxR.pubchem_burl = url,
      concert.ctx_concurrency = 1L,
      concert.checkpoint_rows = 2L,
      concert.chemical_cache = FALSE,
      concert.cichem_path = FALSE,
      concert.pubchem_path = FALSE,
      concert.dsstox_install = FALSE
    ),
    .local_envir = env
  )
  launch <- concert:::launch_curation_worker
  testthat::local_mocked_bindings(
    launch_curation_worker = function(job, directory) {
      api$private_path <- directory
      api$child <- launch(job, directory)
      api$child
    },
    .package = "concert",
    .env = env
  )
  api
}

pump_worker <- function(session, store, done) {
  end <- Sys.time() + 45
  while (!done() && isTRUE(store$curation_busy) && Sys.time() < end) {
    httpuv::service(30L)
    session$elapse(250L)
  }
  if (!done()) {
    stop(paste(store$curation_status, store$curation_error, collapse = " "))
  }
}

submit_input <- function(session, path) {
  session$setInputs(`upload-detection_mode` = "manual", `upload-manual_header_row` = 1L)
  session$setInputs(
    `upload-file_upload` = data.frame(
      name = basename(path),
      size = file.size(path),
      type = "text/csv",
      datapath = path
    )
  )
  session$setInputs(`upload-selected_columns` = c("chemical", "source_key"))
  session$setInputs(`tags-tag_chemical` = "Name", `tags-tag_source_key` = "", `tags-apply_tags` = 1L)
  session$setInputs(`curation-run_curation` = 1L)
}

testthat::test_that("disconnect stops the child and a live backup resumes only missing answers", {
  root <- withr::local_tempdir()
  path <- file.path(root, "input.csv")
  write_session_input(path, 5L)
  p <- open_curation_project(file.path(root, "project"), basename(path), "tester", TRUE)
  withr::defer(close_curation_project(p))
  api <- local_search_service()
  app <- new.env(parent = globalenv())
  sys.source(system.file("app", "app.R", package = "concert", mustWork = TRUE), app)
  with_curation_project(
    p,
    shiny::testServer(app$server, {
      submit_input(session, path)
      pump_worker(session, data_store, function() {
        length(api$calls) == 2L && identical(data_store$curation_counts$covered, 2L)
      })
      testthat::expect_true(api$child$is_alive())
      testthat::expect_null(data_store$resolution_state)
      testthat::expect_match(output[["curation-curation_progress"]]$html, "2 of 5 rows")
      testthat::expect_identical(project_view(p)$head$revision, 0L)
      testthat::expect_identical(project_session_index(p)$draft$details$search, data_store$pending_search$signature)
      api$receipt <- backup_curation_project(p, file.path(root, "while-running"), archive = TRUE)
      testthat::expect_true(api$child$is_alive())
      testthat::expect_true(file.exists(api$receipt$manifest))
    })
  )
  testthat::expect_false(api$child$is_alive())
  testthat::expect_false(dir.exists(api$private_path))
  testthat::expect_length(concert:::.curation_queue$waiting, 0L)
  api$release()
  api$release <- NULL
  httpuv::service(100L)
  unlink(path)
  api$calls <- list()
  api$block <- -1L
  copy <- restore_curation_project(api$receipt$manifest, api$receipt$sha256, file.path(root, "restored"), "tester")
  withr::defer(close_curation_project(copy))
  testthat::expect_identical(project_view(copy)$head$revision, 0L)
  testthat::expect_identical(project_session_index(copy), project_session_index(p))
  with_curation_project(
    copy,
    shiny::testServer(app$server, {
      session$flushReact()
      testthat::expect_match(output[["project_resume"]]$html, "2 of 5 rows")
      session$setInputs(resume_project = 1L)
      testthat::expect_match(output[["curation-curation_progress"]]$html, "Resume curation")
      testthat::expect_true(file.exists(data_store$file_info$datapath))
      session$setInputs(`curation-resume_curation` = 1L)
      pump_worker(session, data_store, function() !isTRUE(data_store$curation_busy))
      testthat::expect_identical(data_store$curation_status, "completed")
      testthat::expect_identical(data_store$resolution_state$consensus_dtxsid, session_vocabulary(5L)$dtxsid)
      testthat::expect_identical(tolower(unlist(api$calls)), tolower(session_vocabulary(5L)$chemical[3:5]))
      testthat::expect_null(data_store$pending_search)
      testthat::expect_identical(project_view(copy)$head$revision, 1L)
      testthat::expect_identical(project_view(p)$head$revision, 0L)
    })
  )
})

testthat::test_that("a stopped selected retry resumes on the saved occurrence in a new browser", {
  root <- withr::local_tempdir()
  path <- file.path(root, "input.csv")
  write_session_input(path, 5L)
  p <- open_curation_project(file.path(root, "project"), basename(path), "tester", TRUE)
  withr::defer(close_curation_project(p))
  api <- local_search_service()
  api$block <- 1L
  shared <- file.path(root, "shared")
  db <- open_sqlite_store(file.path(root, "lookups.sqlite"), "cache", TRUE)
  withr::defer(DBI::dbDisconnect(db))
  withr::local_options(list(concert.chemical_cache = shared, concert.lookup_store = lookup_methods(db, FALSE)))
  app <- new.env(parent = globalenv())
  sys.source(system.file("app", "app.R", package = "concert", mustWork = TRUE), app)
  with_curation_project(
    p,
    shiny::testServer(app$server, {
      withr::with_options(
        list(concert.lookup_session = concert:::lookup_session(TRUE, FALSE)),
        submit_input(session, path)
      )
      pump_worker(session, data_store, function() !isTRUE(data_store$curation_busy))
      testthat::expect_identical(data_store$curation_status, "completed")
      testthat::expect_false(is.null(data_store$pending_search))
      # This search committed its own initial source checkpoint.
      testthat::expect_identical(data_store$pending_search$head, project_view(p)$head)
      before <- data_store$resolution_state
      session$setInputs(`results-filter_errors` = 1L)
      session$setInputs(`results-curation_table_selected_rows` = 2L)
      session$setInputs(`results-retag_selected` = 1L)
      session$setInputs(`results-apply_retag_trigger` = list(tags = data_store$column_tags, t = 1L))
      pump_worker(session, data_store, function() length(api$calls) == 1L)
      testthat::expect_identical(tolower(api$calls[[1L]]), "analyte 0002")
      session$setInputs(`results-cancel_curation` = 1L)
      testthat::expect_false(api$child$is_alive())
      testthat::expect_identical(data_store$resolution_state, before)
      testthat::expect_match(output[["results-retry_progress"]]$html, "Resume selected rows")
    })
  )
  api$release()
  api$release <- NULL
  httpuv::service(100L)
  unlink(path)
  with_curation_project(
    p,
    shiny::testServer(app$server, {
      session$flushReact()
      session$setInputs(resume_project_review = 1L)
      testthat::expect_equal(data_store$pending_search$rows, 2L)
      session$setInputs(`results-resume_curation` = 1L)
      pump_worker(session, data_store, function() !isTRUE(data_store$curation_busy))
      testthat::expect_identical(data_store$curation_status, "completed")
      testthat::expect_identical(data_store$resolution_state$consensus_dtxsid, c(NA, "DTXSID90000002", NA, NA, NA))
      testthat::expect_identical(
        data_store$resolution_state$consensus_dtxsid,
        data_store$script_baseline_state$consensus_dtxsid
      )
      testthat::expect_null(data_store$pending_search)
      testthat::expect_identical(tolower(unlist(api$calls)), rep("analyte 0002", 2L))
      testthat::expect_false(dir.exists(shared))
      cached <- cache_read(db, concert:::chemical_cache_path("search_equal_bulk"))
      testthat::expect_identical(tolower(cached$queried), "analyte 0002")
    })
  )
})
