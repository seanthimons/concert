source("scripts/session-benchmark/session.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)
source("inst/scripts/curation_snapshots.R", local = TRUE)

resume_in_new_process <- function(path, slot = "review") {
  source("inst/scripts/curation_project.R", local = TRUE)
  p <- open_curation_project(path, "input.csv", "operator")
  on.exit(close_curation_project(p))
  app <- new.env(parent = globalenv())
  sys.source(system.file("app", "app.R", package = "concert", mustWork = TRUE), envir = app)
  options(concert.chemical_cache = FALSE, concert.dsstox_install = FALSE)
  Sys.unsetenv("ctx_api_key")
  testthat::local_mocked_bindings(
    run_curation_pipeline = function(...) stop("unexpected re-curation"),
    .package = "concert"
  )
  result <- NULL
  with_curation_project(
    p,
    shiny::testServer(app$server, {
      session$setInputs(`upload-preview_rows` = 10L, `upload-detection_mode` = "auto")
      session$flushReact()
      stopifnot(is.null(data_store$file_info), grepl("Resume", output$project_resume$html))
      if (slot == "draft") {
        session$setInputs(resume_project = 1L)
      } else {
        session$setInputs(resume_project_review = 1L)
      }
      session$flushReact()
      stopifnot(file.exists(data_store$file_info$datapath))
      result <<- list(
        source = digest::digest(file = data_store$file_info$datapath, algo = "sha256"),
        location = data_store$file_info$datapath,
        raw = data_store$raw,
        detection = data_store$detection,
        tags = data_store$column_tags,
        selected = data_store$selected_columns,
        cleaned = data_store$cleaned_data,
        audit = data_store$cleaning_audit,
        data = data_store$resolution_state,
        baseline = data_store$script_baseline_state,
        evidence = data_store$source_identifier_evidence,
        enrichment = data_store$enrichment_cache,
        toxval = data_store$toxval_output,
        view = data_store$project_view,
        stale = data_store$harmonize_results_stale
      )
    })
  )
  result
}

testthat::test_that("a restored project resumes exact reviewed chemistry after loss of upload and caches", {
  root <- withr::local_tempdir()
  input <- file.path(root, "input.csv")
  write_session_input(input, 19L)
  p <- open_curation_project(file.path(root, "local"), "input.csv", "operator", TRUE)
  withr::defer(close_curation_project(p))
  stages <- character()
  measure <- function(stage, expr) {
    value <- force(expr)
    index <- project_session_index(p)
    stages[[stage]] <<- (index$draft %||% index$review)$details$stage %||% "missing"
    value
  }
  with_curation_project(p, run_session("shiny", input, root, measure))
  testthat::expect_identical(
    unname(stages[c("upload", "tag", "clean", "curate", "harmonize")]),
    c("uploaded", "tagged", "cleaned", "reviewed", "harmonized")
  )
  original <- load_project_session(p, project_session_index(p), "review")
  initial <- project_view(p)
  hash <- digest::digest(file = input, algo = "sha256")
  receipt <- backup_curation_project(p, file.path(root, "backup"), archive = TRUE)
  copy <- restore_curation_project(receipt$manifest, receipt$sha256, file.path(root, "copy"), "operator")
  withr::defer(close_curation_project(copy))
  stopifnot(unlink(input) == 0L, unlink(file.path(root, "lookup"), recursive = TRUE) == 0L)
  resumed <- callr::r(resume_in_new_process, list(copy$path), user_profile = FALSE)
  testthat::expect_false(file.exists(resumed$location))
  testthat::expect_identical(resumed$source, hash)
  testthat::expect_identical(resumed$view, initial)
  testthat::expect_identical(resumed$raw, original$source$raw)
  testthat::expect_identical(resumed$detection, original$source$detection)
  testthat::expect_identical(resumed$tags, original$settings$column_tags)
  testthat::expect_identical(resumed$cleaned, original$cleaning$cleaned_data)
  testthat::expect_identical(resumed$audit, original$cleaning$cleaning_audit)
  testthat::expect_identical(resumed$data, original$review$resolution_state)
  testthat::expect_identical(resumed$baseline, original$review$script_baseline_state)
  testthat::expect_identical(resumed$evidence, original$review$source_identifier_evidence)
  testthat::expect_identical(resumed$enrichment, original$evidence$enrichment_cache)
  testthat::expect_identical(resumed$toxval, original$harmonization$toxval_output)
  testthat::expect_identical(nrow(resumed$toxval), 19L)
  flagged <- concert:::set_row_flags(resumed$data, 2L, "BAD", "inspect")
  view <- save_project_fields(copy, initial, list(flags = project_flags(flagged, resumed$tags)), "flag")
  latest <- callr::r(resume_in_new_process, list(copy$path), user_profile = FALSE)
  testthat::expect_identical(latest$view, view)
  testthat::expect_identical(latest$data$row_flag, flagged$row_flag)
  testthat::expect_null(latest$toxval)
  testthat::expect_true(latest$stale)
  current <- project_session_index(copy)
  testthat::expect_identical(current$review$head, view$head)
  saved <- load_project_session(copy, current, "review")
  testthat::expect_identical(saved$review$resolution_state$row_flag, flagged$row_flag)
  testthat::expect_null(saved$harmonization$toxval_output)
})

testthat::test_that("a browser restores the selected columns, tags, header and tab of an unfinished draft", {
  root <- withr::local_tempdir()
  input_path <- file.path(root, "input.csv")
  write_session_input(input_path, 5L)
  writeLines(c("Front matter,,,,", readLines(input_path)), input_path)
  p <- open_curation_project(file.path(root, "local"), "input.csv", "operator", TRUE)
  withr::defer(close_curation_project(p))
  app <- new.env(parent = globalenv())
  sys.source(system.file("app", "app.R", package = "concert", mustWork = TRUE), envir = app)
  selected <- c("chemical", "casrn", "result")
  with_curation_project(
    p,
    shiny::testServer(app$server, {
      session$setInputs(`upload-detection_mode` = "manual", `upload-manual_header_row` = 2L)
      session$setInputs(
        `upload-file_upload` = data.frame(
          name = basename(input_path),
          size = file.size(input_path),
          type = "text/csv",
          datapath = input_path
        )
      )
      session$setInputs(`upload-selected_columns` = selected)
      session$setInputs(
        `tags-tag_chemical` = "Name",
        `tags-tag_casrn` = "CASRN",
        `tags-tag_result` = "Result",
        `tags-apply_tags` = 1L
      )
      prior <- project_session_index(p)$draft
      session$setInputs(main_tabs = "tag_columns")
      after <- project_session_index(p)$draft
      testthat::expect_identical(after$details$tab, "tag_columns")
      testthat::expect_identical(prior$checks, after$checks)
    })
  )
  stopifnot(unlink(input_path) == 0L)
  draft <- callr::r(resume_in_new_process, list(p$path, "draft"), user_profile = FALSE)
  testthat::expect_identical(draft$selected, selected)
  testthat::expect_equal(draft$detection$header_row, 2L)
  testthat::expect_identical(draft$tags, list(chemical = "Name", casrn = "CASRN"))
  testthat::expect_null(draft$data)
  testthat::expect_null(draft$view)
  testthat::expect_identical(project_view(p)$head$revision, 0L)
})
