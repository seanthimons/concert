source("scripts/session-benchmark/recovery.R", local = TRUE)

testthat::test_that("a failed rerun never replaces a reviewed project or publishes rejected evidence", {
  source("tests/testthat/helper-curation-worker.R", local = TRUE)
  local_inline_curation()
  root <- withr::local_tempdir()
  local_registry()
  withr::local_envvar(ctx_api_key = "synthetic")
  input_path <- file.path(root, "samples.csv")
  df <- review_fixture()
  readr::write_csv(df[c("chemical", "source_key")], input_path)
  p <- open_curation_project(file.path(root, "project"), basename(input_path), "trial", TRUE)
  withr::defer(close_curation_project(p))
  app <- new.env(parent = globalenv())
  sys.source(system.file("app", "app.R", package = "concert", mustWork = TRUE), envir = app)
  service <- new.env()
  service$mode <- "ok"
  service$seen <- character()
  testthat::local_mocked_bindings(
    run_curation_pipeline = function(...) {
      if (service$mode == "pipeline") {
        stop("Injected pipeline failure")
      }
      rows <- df
      if (service$mode == "drift") {
        rows$dtxsid_chemical[1] <- "DTXSID90000002"
      }
      list(
        results = rows,
        consensus_summary = concert:::recalc_consensus_summary(rows),
        search_summary = list(n_cas_valid = 0L, n_exact = 1L, n_starts_with = 0L, n_wqx = 0L, n_miss = 0L),
        dedup_summary = list(n_cas = 0L)
      )
    },
    postprocess_curation_candidates = function(resolution_state, ...) {
      if (service$mode == "enrichment") {
        stop("Injected enrichment failure")
      }
      concert:::empty_postprocess_result(resolution_state, NULL, character())
    },
    perform_unicode_qc = function(...) {
      if (service$mode == "qc") {
        stop("Injected QC failure")
      }
      list(rows_with_non_ascii = 0L)
    },
    notify_user = function(message, ...) service$seen <- c(service$seen, message),
    .package = "concert"
  )
  with_curation_project(
    p,
    shiny::testServer(app$server, {
      session$setInputs(`upload-detection_mode` = "manual", `upload-manual_header_row` = 1L)
      session$setInputs(
        `upload-file_upload` = data.frame(
          name = basename(input_path),
          size = file.size(input_path),
          type = "text/csv",
          datapath = input_path
        )
      )
      session$setInputs(`upload-selected_columns` = names(data_store$clean))
      session$setInputs(`tags-tag_chemical` = "Name", `tags-tag_source_key` = "", `tags-apply_tags` = 1L)
      session$setInputs(`curation-run_curation` = 1L)
      session$setInputs(`results-expert_override_click` = list(row = 1L))
      session$setInputs(
        `results-identity_scope_target` = "1",
        `results-identity_scope_action` = "retain_unresolved",
        `results-identity_scope_kind` = "aggregate",
        `results-identity_scope_conflict` = "scope",
        `results-identity_scope_id` = "",
        `results-identity_scope_correspondence` = FALSE,
        `results-identity_scope_reason` = "Keep separate",
        `results-identity_scope_reference` = "fixture:1",
        `results-identity_scope_save` = 1L
      )
      session$elapse(1500)
      current <- project_view(p)
      testthat::expect_length(current$records, 1L)
      reviewed <- function() {
        list(
          data_store$resolution_state,
          data_store$script_baseline_state,
          data_store$consensus_summary,
          data_store$review_decision_evidence,
          data_store$identity_decisions,
          data_store$project_view
        )
      }
      saved <- reviewed()
      for (mode in c("pipeline", "drift")) {
        service$mode <- mode
        session$setInputs(`curation-run_curation` = if (mode == "pipeline") 2L else 3L)
        session$elapse(1500)
        testthat::expect_identical(data_store$curation_status, "failed")
        testthat::expect_identical(project_view(p), current)
        testthat::expect_identical(reviewed(), saved)
      }
      testthat::expect_true(any(grepl("evidence changed", service$seen)))
      service$mode <- "ok"
      session$setInputs(`curation-run_curation` = 4L)
      testthat::expect_identical(data_store$curation_status, "completed")
      testthat::expect_identical(data_store$resolution_state, saved[[1L]])
      testthat::expect_identical(project_view(p), current)
      testthat::expect_true(file.exists(output[["results-download_csv"]]))
      service$mode <- "enrichment"
      suppressWarnings(session$setInputs(`curation-run_curation` = 5L))
      testthat::expect_true(any(grepl("Enrichment failed", service$seen)))
      testthat::expect_identical(data_store$curation_status, "completed")
      testthat::expect_false(is.null(data_store$pending_search))
      service$mode <- "qc"
      session$setInputs(`curation-resume_curation` = 1L)
      testthat::expect_true(any(grepl("Injected QC failure", service$seen)))
      testthat::expect_identical(data_store$curation_status, "completed")
      testthat::expect_null(data_store$curation_error)
      testthat::expect_null(data_store$pending_search)
      testthat::expect_null(data_store$qc_results)
      testthat::expect_identical(project_view(p), current)
    })
  )
})
