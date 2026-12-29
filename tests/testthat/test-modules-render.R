# Test each module server initializes without error

# Create mock data_store matching app.R's reactiveValues structure
create_test_store <- function() {
  shiny::reactiveValues(
    raw = NULL,
    clean = NULL,
    detection = NULL,
    file_info = NULL,
    selected_columns = NULL,
    column_tags = NULL,
    suggested_column_tags = NULL,
    cleaning_audit = NULL,
    cleaned_data = NULL,
    reference_lists = NULL,
    curation_results = NULL,
    curation_report = NULL,
    curation_status = NULL,
    dedup_preview = NULL,
    consensus_data = NULL,
    consensus_summary = NULL,
    resolution_state = NULL,
    script_baseline_state = NULL,
    dtxsid_cols = NULL,
    priority_order = NULL,
    review_visible_cols = NULL,
    error_filter_active = FALSE,
    display_row_map = NULL,
    selected_error_rows = NULL,
    manual_queue = list(),
    qc_results = NULL,
    enrichment_cache = NULL,
    enrichment_failed = NULL,
    # Phase 33: Extended tag types
    numeric_tags = NULL,
    metadata_tags = NULL,
    study_type_tags = NULL,
    harmonize_results = NULL,
    harmonize_audit = NULL,
    media_results = NULL,
    duration_results = NULL,
    date_results = NULL,
    harmonize_step_mask = NULL,
    harmonize_run_nonce = 0L,
    toxval_output = NULL,
    numeric_correction_queue = tibble::tibble(
      measurement_column = character(),
      original_value = character(),
      pattern = character(),
      replacement = character()
    ),
    prev_chemical_tags = NULL,
    prev_numeric_tags = NULL,
    # Phase 34: Editor working copies
    unit_map_working = NULL,
    corrections_working = NULL,
    media_map_working = NULL,
    harmonize_results_stale = FALSE,
    changed_units = character(0)
  )
}

test_that("mod_file_upload_server initializes without error", {
  shiny::testServer(
    mod_file_upload_server,
    args = list(
      data_store = create_test_store(),
      reset_all_downstream = function() {}
    ),
    {
      session$flushReact()
      expect_true(TRUE) # Reaching here means no init error
    }
  )
})

test_that("mod_data_preview_server initializes without error", {
  shiny::testServer(
    mod_data_preview_server,
    args = list(
      data_store = create_test_store(),
      preview_rows = shiny::reactive(10)
    ),
    {
      session$flushReact()
      expect_true(TRUE)
    }
  )
})

test_that("mod_detection_info_server initializes without error", {
  shiny::testServer(
    mod_detection_info_server,
    args = list(
      data_store = create_test_store()
    ),
    {
      session$flushReact()
      expect_true(TRUE)
    }
  )
})

test_that("mod_raw_data_server initializes without error", {
  shiny::testServer(
    mod_raw_data_server,
    args = list(
      data_store = create_test_store()
    ),
    {
      session$flushReact()
      expect_true(TRUE)
    }
  )
})

test_that("mod_clean_data_server initializes without error", {
  shiny::testServer(
    mod_clean_data_server,
    args = list(
      data_store = create_test_store(),
      on_cleaning_complete = NULL
    ),
    {
      session$flushReact()
      expect_true(TRUE)
    }
  )
})

test_that("mod_clean_data_server renders reference editor accordion with rich titles", {
  data_store <- create_test_store()
  data_store$reference_lists <- list(
    functional_categories = tibble::tibble(term = character(), source = character(), active = logical()),
    stop_words = tibble::tibble(term = character(), source = character(), active = logical()),
    block_patterns = tibble::tibble(term = character(), source = character(), active = logical()),
    strip_terms = tibble::tibble(term = character(), source = character(), active = logical())
  )

  shiny::testServer(
    mod_clean_data_server,
    args = list(
      data_store = data_store,
      on_cleaning_complete = NULL
    ),
    {
      session$flushReact()
      section <- NULL

      expect_error(section <- output$reference_editors_section, NA)
      expect_false(is.null(section))
    }
  )
})

test_that("mod_clean_data_server renders review section with generated CAS column", {
  data_store <- create_test_store()
  data_store$column_tags <- list(
    cas_number = "CASRN",
    cas_extract_cas_number_2 = "CASRN",
    chemical_name = "Name"
  )
  data_store$cleaned_data <- tibble::tibble(
    original_row_id = 1L,
    cas_number = "67-64-1",
    cas_extract_cas_number_2 = "64-17-5",
    chemical_name = "acetone",
    multi_cas = TRUE,
    multi_cas_count = 2L
  )

  shiny::testServer(
    mod_clean_data_server,
    args = list(
      data_store = data_store,
      on_cleaning_complete = NULL
    ),
    {
      session$flushReact()
      section <- NULL

      expect_error(section <- output$review_section, NA)
      expect_false(is.null(section))
    }
  )
})

test_that("mod_tag_columns_server initializes without error", {
  shiny::testServer(
    mod_tag_columns_server,
    args = list(
      data_store = create_test_store(),
      on_tags_applied = NULL
    ),
    {
      session$flushReact()
      expect_true(TRUE)
    }
  )
})

test_that("mod_tag_columns_server suggests tags for selected columns", {
  data_store <- create_test_store()
  clean_df <- tibble::tibble(
    chemical_name = "acetone",
    cas_number = "67-64-1",
    notes = "keep"
  )
  data_store$clean <- clean_df
  data_store$selected_columns <- names(clean_df)

  shiny::testServer(
    mod_tag_columns_server,
    args = list(
      data_store = data_store,
      on_tags_applied = NULL
    ),
    {
      session$setInputs(suggest_tags = 1)
      session$flushReact()

      expect_equal(data_store$suggested_column_tags$chemical_name, "Name")
      expect_equal(data_store$suggested_column_tags$cas_number, "CASRN")
      expect_equal(data_store$suggested_column_tags$notes, "")
    }
  )
})

test_that("mod_tag_columns_server clears assigned and suggested tags", {
  data_store <- create_test_store()
  clean_df <- tibble::tibble(
    chemical_name = "acetone",
    cas_number = "67-64-1",
    result_value = 1
  )
  data_store$clean <- clean_df
  data_store$selected_columns <- names(clean_df)
  data_store$column_tags <- list(chemical_name = "Name", cas_number = "CASRN")
  data_store$numeric_tags <- list(result_value = "Result")
  data_store$metadata_tags <- list(species = "Species")
  data_store$study_type_tags <- list(media = "Media")
  data_store$suggested_column_tags <- list(chemical_name = "Name")
  data_store$dedup_preview <- tibble::tibble(row = 1)
  clear_called <- FALSE

  shiny::testServer(
    mod_tag_columns_server,
    args = list(
      data_store = data_store,
      on_tags_applied = NULL,
      on_tags_cleared = function() clear_called <<- TRUE
    ),
    {
      session$setInputs(clear_tags = 1)
      session$flushReact()

      expect_null(data_store$column_tags)
      expect_null(data_store$numeric_tags)
      expect_null(data_store$metadata_tags)
      expect_null(data_store$study_type_tags)
      expect_null(data_store$suggested_column_tags)
      expect_null(data_store$dedup_preview)
      expect_true(clear_called)
    }
  )
})

test_that("mod_run_curation_server initializes without error", {
  shiny::testServer(
    mod_run_curation_server,
    args = list(
      data_store = create_test_store(),
      on_curation_complete = NULL
    ),
    {
      session$flushReact()
      expect_true(TRUE)
    }
  )
})

test_that("mod_review_results_server initializes without error", {
  shiny::testServer(
    mod_review_results_server,
    args = list(
      data_store = create_test_store()
    ),
    {
      session$flushReact()
      expect_true(TRUE)
    }
  )
})

test_that("mod_harmonize_server initializes without error", {
  shiny::testServer(
    mod_harmonize_server,
    args = list(
      data_store = create_test_store()
    ),
    {
      session$flushReact()
      expect_true(TRUE) # Reaching here means no init error
    }
  )
})

# Note: Return value tests skipped due to testServer() limitations
# Return values (preview_rows, tags_applied, curation_completed) are tested
# implicitly via integration testing and manual smoke tests

# Helper: find mod_review_results.R source from various test contexts
find_mod_review_results <- function() {
  candidates <- c(
    file.path(here::here(), "R", "mod_review_results.R"),
    file.path(getwd(), "R", "mod_review_results.R"),
    file.path(dirname(dirname(testthat::test_path())), "R", "mod_review_results.R")
  )
  for (p in candidates) {
    if (file.exists(p)) return(p)
  }
  NULL
}

find_mod_tag_columns <- function() {
  candidates <- c(
    file.path(here::here(), "R", "mod_tag_columns.R"),
    file.path(getwd(), "R", "mod_tag_columns.R"),
    file.path(dirname(dirname(testthat::test_path())), "R", "mod_tag_columns.R")
  )
  for (p in candidates) {
    if (file.exists(p)) return(p)
  }
  NULL
}

find_mod_file_upload <- function() {
  candidates <- c(
    file.path(here::here(), "R", "mod_file_upload.R"),
    file.path(getwd(), "R", "mod_file_upload.R"),
    file.path(dirname(dirname(testthat::test_path())), "R", "mod_file_upload.R")
  )
  for (p in candidates) {
    if (file.exists(p)) return(p)
  }
  NULL
}

# UIPOL-01: Verify reactable call uses wrap = TRUE (not wrap = FALSE)
test_that("UIPOL-01: review results reactable uses wrap=TRUE", {
  src_path <- find_mod_review_results()
  skip_if(is.null(src_path), "R/mod_review_results.R not found from test context")
  src <- readLines(src_path)
  wrap_true_lines <- grep("wrap\\s*=\\s*TRUE", src)
  expect_true(length(wrap_true_lines) > 0, info = "wrap = TRUE must be present in mod_review_results.R")
  wrap_false_lines <- grep("wrap\\s*=\\s*FALSE", src)
  expect_equal(length(wrap_false_lines), 0, info = "wrap = FALSE must not appear in mod_review_results.R")
})

# UIPOL-02: Verify elementId is not present in the reactable call
test_that("UIPOL-02: review results reactable does not use elementId", {
  src_path <- find_mod_review_results()
  skip_if(is.null(src_path), "R/mod_review_results.R not found from test context")
  src <- readLines(src_path)
  element_id_lines <- grep("elementId", src)
  expect_equal(length(element_id_lines), 0, info = "elementId must not appear in mod_review_results.R")
})

# UIPOL-03: Verify unname() wraps unlist(queue) to prevent jsonlite named vector warning
test_that("UIPOL-03: unlist(queue) is wrapped with unname() to prevent jsonlite warning", {
  src_path <- find_mod_review_results()
  skip_if(is.null(src_path), "R/mod_review_results.R not found from test context")
  src <- readLines(src_path)
  # The fix must be present
  unname_unlist_lines <- grep("unname\\(unlist\\(", src)
  expect_true(length(unname_unlist_lines) > 0, info = "unname(unlist(...)) must be present in mod_review_results.R")
  # The unfixed pattern must NOT be present (bare unlist(queue) without unname)
  bare_unlist_lines <- grep("^\\s*all_dtxsids\\s*<-\\s*unlist\\(queue\\)", src)
  expect_equal(
    length(bare_unlist_lines),
    0,
    info = "bare unlist(queue) without unname() must not be present at the all_dtxsids assignment"
  )
})

test_that("UIPOL-04: re-tag modal uses named list choices to avoid jsonlite warning", {
  src_path <- find_mod_review_results()
  skip_if(is.null(src_path), "R/mod_review_results.R not found from test context")
  src <- paste(readLines(src_path), collapse = "\n")

  # Inspect this modal's choices without depending on line wrapping or unrelated inputs.
  pattern <- paste0(
    '(?s)inputId\\s*=\\s*session\\$ns\\(paste0\\("retag_col_".*?',
    'choices\\s*=\\s*((?:list|c)\\(.*?\\))\\s*,\\s*selected'
  )
  matched <- regmatches(src, regexec(pattern, src, perl = TRUE))[[1]]
  expect_length(matched, 2L)
  if (length(matched) != 2L) {
    return(invisible(NULL))
  }

  choices <- eval(parse(text = matched[2]), envir = baseenv())
  expect_type(choices, "list")
  expect_identical(
    choices,
    list(
      "(none)" = "",
      "Name" = "Name",
      "CASRN" = "CASRN",
      "Source DTXSID" = "DTXSID",
      "Other" = "Other",
      "Synonym list" = "Synonym"
    )
  )
})

test_that("Review Results renders replay Code controls after curation completion", {
  src_path <- find_mod_review_results()
  skip_if(is.null(src_path), "R/mod_review_results.R not found from test context")
  src <- paste(readLines(src_path), collapse = "\n")

  expect_match(src, "show_replay_code")
  expect_match(src, "download_replay_script")
  expect_match(src, "navigator.clipboard.writeText")
  expect_match(src, "generate_concert_script")
  expect_match(src, "unit_map = data_store$unit_map_working", fixed = TRUE)
  expect_match(src, "corrections = data_store$corrections_working", fixed = TRUE)
  expect_match(src, "media_map = data_store$media_map_working", fixed = TRUE)
})

test_that("Tag Columns table puts Type before Column Name", {
  src_path <- find_mod_tag_columns()
  skip_if(is.null(src_path), "R/mod_tag_columns.R not found from test context")
  src <- paste(readLines(src_path), collapse = "\n")

  type_pos <- regexpr('tags\\$th\\("Type"', src)[[1]]
  name_pos <- regexpr('tags\\$th\\("Column Name"', src)[[1]]

  expect_true(type_pos > 0)
  expect_true(name_pos > 0)
  expect_lt(type_pos, name_pos)
})

test_that("Tag Columns rows have selected-state styling hook", {
  src_path <- find_mod_tag_columns()
  skip_if(is.null(src_path), "R/mod_tag_columns.R not found from test context")
  src <- paste(readLines(src_path), collapse = "\n")

  expect_match(src, "tag-column-row")
  expect_match(src, "tag-column-selected")
  expect_match(src, "shiny:inputchanged")
})

test_that("Tag Columns exposes suggest and clear controls", {
  src_path <- find_mod_tag_columns()
  skip_if(is.null(src_path), "R/mod_tag_columns.R not found from test context")
  src <- paste(readLines(src_path), collapse = "\n")

  expect_match(src, 'ns\\("suggest_tags"\\)')
  expect_match(src, '"Suggest Tags"')
  expect_match(src, 'ns\\("clear_tags"\\)')
  expect_match(src, '"Clear Tags"')
})

test_that("File Upload detects full CONCERT exports before raw processing", {
  src_path <- find_mod_file_upload()
  skip_if(is.null(src_path), "R/mod_file_upload.R not found from test context")
  src <- paste(readLines(src_path), collapse = "\n")

  expect_match(src, "parse_concert_export")
  expect_match(src, "has_full_session_state")
  expect_match(src, "resume_export_session")
  expect_match(src, "treat_export_as_raw")
  expect_match(src, "hydrate_session_state")
})

# --- #100: column selection, detection-mode reprocessing, tag persistence ---

write_frontmatter_csv <- function() {
  path <- tempfile(fileext = ".csv")
  writeLines(
    c(
      "Water quality report,,",
      ",,",
      "Chemical Name,CAS Number,Result",
      "acetone,67-64-1,1",
      "benzene,71-43-2,2",
      "toluene,108-88-3,3"
    ),
    path
  )
  path
}

upload_csv <- function(session, path) {
  session$setInputs(detection_mode = "auto")
  session$setInputs(
    file_upload = data.frame(
      name = basename(path),
      size = file.info(path)$size,
      type = "text/csv",
      datapath = path
    )
  )
}

render_tagging_html <- function(data_store) {
  html <- NULL
  shiny::testServer(mod_tag_columns_server, args = list(data_store = data_store, on_tags_applied = NULL), {
    html <<- paste(output$column_tagging_ui$html, collapse = "")
  })
  html
}

test_that("column selection filters the tagging UI", {
  store <- create_test_store()
  shiny::testServer(mod_file_upload_server, args = list(data_store = store, reset_all_downstream = function() {}), {
    upload_csv(session, write_frontmatter_csv())
    expect_equal(store$selected_columns, c("chemical_name", "cas_number", "result"))

    session$setInputs(selected_columns = c("chemical_name", "result"))
    expect_equal(store$selected_columns, c("chemical_name", "result"))
  })

  html <- render_tagging_html(store)
  expect_match(html, "chemical_name", fixed = TRUE)
  expect_match(html, "result", fixed = TRUE)
  expect_no_match(html, "cas_number", fixed = TRUE)
})

test_that("detection-mode switch reprocesses the data", {
  store <- create_test_store()
  shiny::testServer(mod_file_upload_server, args = list(data_store = store, reset_all_downstream = function() {}), {
    upload_csv(session, write_frontmatter_csv())
    expect_equal(store$detection$header_row, 3)
    expect_equal(nrow(store$clean), 3L)

    # Manual header on the title row: different columns, title-area rows become data
    session$setInputs(detection_mode = "manual", manual_header_row = 1L)
    expect_equal(store$detection$method, "manual")
    expect_false("chemical_name" %in% names(store$clean))
    expect_equal(store$selected_columns, names(store$clean))

    # Back to auto restores the detected table
    session$setInputs(detection_mode = "auto")
    expect_equal(names(store$clean), c("chemical_name", "cas_number", "result"))
    expect_equal(store$clean$chemical_name, c("acetone", "benzene", "toluene"))
  })
})

test_that("invalid manual header rows are rejected without touching the data", {
  store <- create_test_store()
  shiny::testServer(mod_file_upload_server, args = list(data_store = store, reset_all_downstream = function() {}), {
    upload_csv(session, write_frontmatter_csv())
    before <- store$clean
    detection_before <- store$detection

    for (bad in list(NA_integer_, 0L, -2L, nrow(store$raw) + 1L)) {
      session$setInputs(detection_mode = "manual", manual_header_row = bad)
      expect_identical(store$detection, detection_before)
      expect_identical(store$clean, before)
    }

    # A valid row still applies after the rejected ones
    session$setInputs(manual_header_row = 1L)
    expect_equal(store$detection$method, "manual")
  })
})

test_that("column tags and selection persist across a detection-mode switch that keeps the columns", {
  store <- create_test_store()
  shiny::testServer(mod_file_upload_server, args = list(data_store = store, reset_all_downstream = function() {}), {
    upload_csv(session, write_frontmatter_csv())
    session$setInputs(selected_columns = c("chemical_name", "result"))
    store$column_tags <- list(chemical_name = "Name")
    store$numeric_tags <- list(result = "Result")

    session$setInputs(detection_mode = "manual", manual_header_row = 3L)
    expect_equal(store$detection$method, "manual")
    expect_equal(names(store$clean), c("chemical_name", "cas_number", "result"))
    expect_equal(store$selected_columns, c("chemical_name", "result"))
    expect_equal(store$column_tags, list(chemical_name = "Name"))
    expect_equal(store$numeric_tags, list(result = "Result"))
  })

  # Applied tags pre-fill the re-rendered tagging UI
  html <- render_tagging_html(store)
  expect_match(html, '<option value="Name" selected>', fixed = TRUE)
  expect_match(html, '<option value="Result" selected>', fixed = TRUE)
})
