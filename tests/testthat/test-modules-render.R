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

    for (bad in list(NA_real_, 0L, 1.5, nrow(store$raw), Inf)) {
      session$setInputs(manual_header_row = 2L, manual_header_depth = bad)
      expect_identical(store$detection, detection_before)
      expect_identical(store$clean, before)
    }

    # A valid row still applies after the rejected ones
    session$setInputs(manual_header_row = 1L, manual_header_depth = 1L)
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

test_that("tags for columns that no longer exist are dropped on a detection-mode switch", {
  store <- create_test_store()
  resets <- 0L
  reset <- function() resets <<- resets + 1L
  shiny::testServer(mod_file_upload_server, args = list(data_store = store, reset_all_downstream = reset), {
    upload_csv(session, write_frontmatter_csv())
    store$column_tags <- list(chemical_name = "Name", cas_number = "CASRN")
    store$numeric_tags <- list(result = "Result")
    store$metadata_tags <- list(result = "Media")
    store$study_type_tags <- list(result = "Study Type")
    store$ignored_identifier_cols <- "cas_number"

    session$setInputs(detection_mode = "manual", manual_header_row = 1L)
    tagged <- c(
      names(store$column_tags),
      names(store$numeric_tags),
      names(store$metadata_tags),
      names(store$study_type_tags),
      store$ignored_identifier_cols
    )
    expect_setequal(setdiff(tagged, names(store$clean)), character())
    expect_null(store$column_tags)
    expect_gt(resets, 0L)
  })
})

test_that("a table change waits for confirmation when results would be lost", {
  store <- create_test_store()
  shiny::testServer(mod_file_upload_server, args = list(data_store = store, reset_all_downstream = function() {}), {
    upload_csv(session, write_frontmatter_csv())
    before <- store$clean
    store$cleaned_data <- before

    session$setInputs(detection_mode = "manual", manual_header_row = 1L)
    expect_identical(store$clean, before)
    session$setInputs(cancel_table = 1L)
    expect_identical(store$clean, before)

    session$setInputs(manual_header_row = 2L)
    session$setInputs(manual_header_row = 1L)
    session$setInputs(confirm_table = 1L)
    expect_equal(store$detection$header_row, 1L)
    expect_false("chemical_name" %in% names(store$clean))
  })
})

upload_workbook <- function(session, path) {
  session$setInputs(detection_mode = "auto")
  file <- data.frame(name = basename(path), size = file.info(path)$size, type = "", datapath = path)
  suppressWarnings(session$setInputs(file_upload = file))
}

test_that("choosing a sheet loads it, re-runs detection and keeps matching tags", {
  store <- create_test_store()
  shiny::testServer(mod_file_upload_server, args = list(data_store = store, reset_all_downstream = function() {}), {
    upload_workbook(session, test_path("fixtures", "merged_cells.xlsx"))
    expect_equal(store$detection$sheet, "Site A")
    expect_match(output$sheet_picker$html, "Archive (hidden)", fixed = TRUE)
    expect_match(output$file_info$html, "Site A", fixed = TRUE)
    store$column_tags <- list(chemical = "Name", casrn = "CASRN")

    session$setInputs(sheet = "Site B")
    expect_equal(store$clean$chemical, c("Benzene", "Toluene"))
    expect_equal(store$detection$header_rows, 1:2)
    expect_equal(store$column_tags, list(chemical = "Name", casrn = "CASRN"))
    expect_match(output$file_info$html, "Site B", fixed = TRUE)

    session$setInputs(sheet = "Report")
    expect_equal(store$detection$header_rows, 3L)
    expect_equal(names(store$clean), c("chemical", "casrn", "value", "units", "site"))

    # A header of several rows can be set by hand
    session$setInputs(sheet = "Site A")
    session$setInputs(detection_mode = "manual", manual_header_row = 1L, manual_header_depth = 2L)
    expect_equal(store$detection$header_rows, 1:2)
    expect_equal(store$detection$method, "manual")
  })
})

test_that("changing the header of a restored session keeps its sheet and stays manual", {
  config <- tibble::tibble(key = c("header_row", "sheet"), value = c("1", "Site B"))
  raw <- tibble::tibble(chemical = c("Lead", "Zinc", "Tin"), value = c("1", "2", "3"))
  store <- create_test_store()
  shiny::testServer(mod_file_upload_server, args = list(data_store = store, reset_all_downstream = function() {}), {
    session$setInputs(detection_mode = "auto")
    restored <- hydrate_session_state(list(raw_data = raw, config = config))$state
    for (field in c("raw", "clean", "detection")) {
      store[[field]] <- restored[[field]]
    }
    expect_equal(store$detection$sheet, "Site B")
    session$setInputs(detection_mode = "manual", manual_header_row = 1L, manual_header_depth = 1L)
    expect_equal(store$detection$method, "manual")
    expect_equal(store$detection$sheet, "Site B")
  })
})

test_that("restoring and cancelling a manual header leave the saved table in place", {
  # Exports omit the original header and front matter from the raw data sheet.
  config <- tibble::tibble(
    key = c("header_row", "header_rows", "detection_method", "sheet"),
    value = c("7", "5,6,7", "manual", "Site B")
  )
  raw <- tibble::tibble(chemical = c("Lead", "Zinc"), value = c("1", "2"))
  store <- create_test_store()
  notices <- character()
  local_mocked_bindings(notify_user = function(message, ...) notices <<- c(notices, message))
  shiny::testServer(mod_file_upload_server, args = list(data_store = store), {
    session$setInputs(detection_mode = "auto", manual_header_row = 1L, manual_header_depth = 1L)
    root <- session$rootScope()
    sent <- new.env(parent = emptyenv())
    root$sendInputMessage <- function(inputId, message) sent[[inputId]] <- message
    restored <- hydrate_session_state(list(raw_data = raw, config = config))$state
    for (field in c("raw", "clean", "detection")) {
      store[[field]] <- restored[[field]]
    }
    store$cleaned_data <- store$clean
    session$flushReact()
    expect_identical(sent$detection_mode$value, "manual")
    expect_identical(sent$manual_header_row$value, "5")
    expect_identical(sent$manual_header_depth$value, "3")
    expect_gte(as.integer(sent$manual_header_row$max), 5L)
    expect_gte(as.integer(sent$manual_header_depth$max), 3L)
    session$setInputs(detection_mode = "manual", manual_header_row = 5, manual_header_depth = 3)
    expect_length(notices, 0L)
    expect_null(pending_table())
    session$setInputs(detection_mode = "auto")
    expect_false(is.null(pending_table()))
    session$setInputs(cancel_table = 1L)
    session$setInputs(detection_mode = "manual", manual_header_row = 5, manual_header_depth = 3)
    expect_length(notices, 0L)
    expect_null(pending_table())
    expect_identical(store$clean, restored$clean)
  })
})

test_that("an empty first sheet leaves the other sheets available", {
  path <- tempfile(fileext = ".xlsx")
  on.exit(unlink(path))
  data <- data.frame(chemical = c("Lead", "Zinc"), casrn = c("7439-92-1", "7440-66-6"), value = 1:2)
  writexl::write_xlsx(list(Blank = data.frame(), Results = data), path)
  store <- create_test_store()
  shiny::testServer(mod_file_upload_server, args = list(data_store = store), {
    upload_workbook(session, path)
    expect_null(store$clean)
    expect_match(output$sheet_picker$html, "Results")
    session$setInputs(sheet = "Results")
    expect_identical(store$clean$chemical, data$chemical)
    expect_identical(store$detection$sheet, "Results")
    session$setInputs(sheet = "Blank")
    expect_identical(store$clean$chemical, data$chemical)
    expect_identical(store$detection$sheet, "Results")
  })
})

test_that("a workbook with one sheet shows no sheet selector", {
  skip_if_not_installed("writexl")
  path <- tempfile(fileext = ".xlsx")
  on.exit(unlink(path))
  writexl::write_xlsx(data.frame(chemical = c("Lead", "Zinc"), casrn = c("7439-92-1", "7440-66-6"), value = 1:2), path)
  store <- create_test_store()
  shiny::testServer(mod_file_upload_server, args = list(data_store = store, reset_all_downstream = function() {}), {
    upload_workbook(session, path)
    expect_equal(store$clean$chemical, c("Lead", "Zinc"))
    expect_error(output$sheet_picker, class = "shiny.silent.error")
  })
})

# Clean/audit tables run in server mode so only the visible page reaches the
# browser. Before this change the whole cleaned table (19.6 MB at 50k rows)
# was sent to the client.
clean_table_store <- function(n) {
  store <- create_test_store()
  store$cleaned_data <- tibble::tibble(
    row_id = seq_len(n),
    name = sprintf("Chem %06d", seq_len(n)),
    cleaning_flag = ifelse(seq_len(n) %% 4 == 0, "BLOCK: x", ifelse(seq_len(n) %% 4 == 1, "WARN: y", NA_character_)),
    original_row_id = seq_len(n)
  )
  store$cleaning_audit <- tibble::tibble(
    row_id = seq_len(n),
    field = "name",
    step = "trim",
    original_value = " a ",
    new_value = "a",
    reason = "whitespace"
  )
  store
}

test_that("cleaned and audit tables are server mode and ship one page of rows", {
  # TRUE would pick the V8 backend, whose memory grows with every table opened
  backends <- character()
  pick <- utils::getFromNamespace("getServerBackend", "reactable")
  testthat::local_mocked_bindings(
    getServerBackend = function(backend = NULL) {
      backends <<- c(backends, if (is.character(backend)) backend else "default")
      pick(backend)
    },
    .package = "reactable"
  )
  json_at <- function(n) {
    out <- NULL
    shiny::testServer(
      mod_clean_data_server,
      args = list(
        data_store = clean_table_store(n),
        on_cleaning_complete = NULL
      ),
      {
        session$flushReact()
        out <<- list(
          cleaned = jsonlite::fromJSON(output$cleaned_table, simplifyVector = FALSE),
          audit = jsonlite::fromJSON(output$audit_table, simplifyVector = FALSE)
        )
      }
    )
    out
  }
  for (n in 0:1) {
    expect_equal(json_at(n)$cleaned$x$tag$attribs$serverRowCount, n)
  }
  small <- json_at(2000)
  big <- json_at(20000)

  attribs <- big$cleaned$x$tag$attribs
  expect_equal(attribs$serverRowCount, 20000)
  expect_equal(length(attribs$data[[1]]), 25)
  # Payload is bounded by the page, not the row count: 10x the rows, same-ish size
  expect_lt(nchar(jsonlite::toJSON(big$cleaned)), 1.5 * nchar(jsonlite::toJSON(small$cleaned)))

  expect_setequal(backends, "df")

  audit_attribs <- big$audit$x$tag$attribs
  expect_equal(audit_attribs$serverRowCount, 20000)
  expect_equal(length(audit_attribs$data[[1]]), 25)
  expect_true(isTRUE(audit_attribs$filterable))
  expect_equal(audit_attribs$defaultSorted[[1]]$id, "row_id")
  expect_false(audit_attribs$defaultSorted[[1]]$desc)
})

test_that("cleaned table row colors match the R style for every flag, via JS", {
  js <- NULL
  shiny::testServer(
    mod_clean_data_server,
    args = list(
      data_store = clean_table_store(8),
      on_cleaning_complete = NULL
    ),
    {
      session$flushReact()
      js <<- jsonlite::fromJSON(output$cleaned_table, simplifyVector = FALSE)$x$tag$attribs$rowStyle
    }
  )
  expect_match(js, "rowInfo.values.cleaning_flag", fixed = TRUE)

  # Reference: the per-row R style this replaced
  old_style <- function(flag) {
    if (!is.na(flag) && is.character(flag)) {
      if (startsWith(flag, "BLOCK:")) {
        return(list(backgroundColor = "#ffcccc"))
      }
      if (startsWith(flag, "WARN:")) return(list(backgroundColor = "#fff3cd"))
    }
    NULL
  }
  ctx <- V8::v8()
  js_style <- function(flag) {
    arg <- jsonlite::toJSON(list(values = list(cleaning_flag = flag)), auto_unbox = TRUE, null = "null")
    out <- ctx$eval(sprintf("(function(r) { return JSON.stringify(r === undefined ? null : r); })((%s)(%s))", js, arg))
    jsonlite::fromJSON(out, simplifyVector = FALSE)
  }
  flags <- list(NA_character_, "BLOCK: bad", "WARN: check", "", "OK", "block: lower", "WARN")
  for (flag in flags) {
    expect_equal(js_style(flag), old_style(flag), info = paste("flag:", format(flag)))
  }
})

test_that("the pinned reactable's df backend pages, sorts and filters odd tables", {
  # reactable falls back to V8 silently when it does not know a backend name
  backend <- utils::getFromNamespace("getServerBackend", "reactable")("df")
  expect_s3_class(backend, "reactable_serverDf")

  query <- function(data, ...) {
    utils::getFromNamespace("reactableServerData.reactable_serverDf", "reactable")(
      backend,
      data = data,
      pageIndex = 0,
      pageSize = 25,
      ...
    )
  }
  df <- tibble::tibble(row_id = 1:4, name = c("b", NA, "caf\u00e9 [x]", "a"), empty = NA)

  expect_equal(query(df, sortBy = list(list(id = "name", desc = FALSE)))$data$row_id, c(4, 1, 3, 2))
  expect_equal(query(df, sortBy = list(list(id = "empty", desc = TRUE)))$data$row_id, 1:4)
  # Regex characters are literal, case is ignored
  expect_equal(query(df, filters = list(list(id = "name", value = "\u00c9 [X")))$data$row_id, 3)
  expect_equal(query(df, filters = list(list(id = "name", value = "zzz")))$rowCount, 0)
  expect_equal(query(df[0, ])$rowCount, 0)
  expect_equal(nrow(query(df[1, ])$data), 1)
})
