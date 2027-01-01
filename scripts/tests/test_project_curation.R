source("scripts/session-benchmark/session.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)

project_app <- function() {
  app <- new.env(parent = globalenv())
  sys.source(system.file("app", "app.R", package = "concert", mustWork = TRUE), envir = app)
  app$server
}

testthat::test_that("retrying a split child keeps its own chemistry through review, export and refresh", {
  root <- withr::local_tempdir()
  input_path <- file.path(root, "split.csv")
  raw <- tibble::tibble(
    chemical = c("Analyte 0001 and Analyte 0002", "Analyte 0003"),
    casrn = c(NA, session_vocabulary(3L)$casrn[3L]),
    source_key = c("A", "B"),
    result = c("1.2", "5.1"),
    unit = "mg/L"
  )
  readr::write_csv(raw, input_path, na = "")
  p <- open_curation_project(file.path(root, "local"), basename(input_path), "trial", TRUE)
  withr::defer(close_curation_project(p))
  with_session_responses(
    root,
    with_curation_project(p, {
      shiny::testServer(project_app(), {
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
        session$setInputs(
          `tags-tag_chemical` = "Name",
          `tags-tag_casrn` = "CASRN",
          `tags-tag_source_key` = "",
          `tags-tag_result` = "Result",
          `tags-tag_unit` = "Unit",
          `tags-apply_tags` = 1L,
          `results-toxval_format` = "parquet"
        )
        session$setInputs(`cleaning-run_pipeline` = 1L)
        session$setInputs(
          `cleaning-step_unicode` = TRUE,
          `cleaning-step_cas` = TRUE,
          `cleaning-step_names` = TRUE,
          `cleaning-step_multi` = TRUE,
          `cleaning-wqx_threshold` = 0.85,
          `cleaning-run_checked` = 1L
        )
        session$setInputs(
          `cleaning-review_table__reactable__selected` = 1L,
          `cleaning-review_name_action` = "split",
          `cleaning-review_name_parts` = "Analyte 0001\nAnalyte 0002",
          `cleaning-review_cas_parts` = "",
          `cleaning-review_pairing` = "broadcast",
          `cleaning-stage_review` = 1L
        )
        session$setInputs(`cleaning-apply_review` = 1L)
        testthat::expect_identical(data_store$cleaned_data$original_row_id, c(1L, 1L, 2L))
        withr::with_options(
          list(concert.chemical_cache = FALSE, concert.lookup_session = concert:::lookup_session(TRUE, FALSE)),
          session$setInputs(`curation-run_curation` = 1L)
        )
        before <- data_store$resolution_state
        testthat::expect_identical(before$consensus_status, rep("error", 3L))
        session$setInputs(`results-filter_errors` = 1L)
        session$setInputs(`results-curation_table_selected_rows` = 2L)
        session$setInputs(`results-retag_selected` = 1L)
        session$setInputs(`results-apply_retag_trigger` = list(tags = data_store$column_tags, t = 1L))
        actual <- data_store$resolution_state
        expected <- c(NA, "DTXSID90000002", NA)
        testthat::expect_identical(concert::identity_review_state(actual)$accepted_dtxsid, expected)
        testthat::expect_identical(actual$multi_analyte_part_index, c(1L, 2L, NA_integer_))
        testthat::expect_identical(actual$source_key, c("A", "A", "B"))
        testthat::expect_identical(actual$consensus_status[c(1, 3)], before$consensus_status[c(1, 3)])
        csv <- readr::read_csv(output[["results-download_csv"]], show_col_types = FALSE)
        testthat::expect_identical(csv$consensus_dtxsid, expected)
        session$setInputs(`harmonize-run_harmonization` = 1L)
        book <- readxl::read_xlsx(output[["results-download_curated"]], sheet = "Curated Data")
        parquet <- arrow::read_parquet(output[["results-download_toxval"]])
        testthat::expect_identical(book$consensus_dtxsid, expected)
        testthat::expect_identical(parquet$dtxsid, expected)
        concert:::restore_project_review(data_store, TRUE)
        testthat::expect_identical(data_store$resolution_state$consensus_dtxsid, expected)
      })
      stopifnot(unlink(input_path) == 0L)
      shiny::testServer(project_app(), {
        session$flushReact()
        session$setInputs(resume_project_review = 1L)
        expected <- c(NA, "DTXSID90000002", NA)
        testthat::expect_identical(data_store$script_baseline_state$consensus_dtxsid, expected)
        testthat::expect_identical(data_store$resolution_state$consensus_dtxsid, expected)
        testthat::expect_identical(data_store$cleaned_data$multi_analyte_part_index, c(1L, 2L, NA_integer_))
        session$setInputs(`cleaning-run_pipeline` = 1L)
        session$setInputs(`cleaning-step_names` = TRUE, `cleaning-run_checked` = 1L)
        testthat::expect_null(data_store$resolution_state)
        testthat::expect_null(data_store$toxval_output)
        saved <- project_session_index(p)
        testthat::expect_identical(saved$draft$details$stage, "cleaned")
        testthat::expect_identical(
          load_project_session(p, saved, "review")$review$resolution_state$consensus_dtxsid,
          expected
        )
      })
      list()
    })
  )
})
