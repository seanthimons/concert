# test_export_import.R
# Unit tests for multi-sheet export builder, config import, and Excel validation

# ===== Test Data Setup =====

# Create synthetic test data matching data_store structure
create_test_data <- function() {
  # Raw data
  raw <- tibble::tibble(
    chemical_name = c("Acetone", "Ethanol", "Benzene"),
    cas_number = c("67-64-1", "64-17-5", "71-43-2"),
    quantity = c(500, 1000, 250)
  )

  ingest_raw <- tibble::tibble(
    V1 = c("chemical_name", "Acetone", "Ethanol", "Benzene"),
    V2 = c("cas_number", "67-64-1", "64-17-5", "71-43-2"),
    V3 = c("quantity", "500", "1000", "250")
  )

  cleaned_data <- raw %>%
    dplyr::mutate(
      original_row_id = dplyr::row_number(),
      cleaning_flag = c(NA_character_, "WARN: functional category [exact]", NA_character_)
    )

  # Resolution state (curated data)
  resolution_state <- tibble::tibble(
    chemical_name = c("Acetone", "Ethanol", "Benzene"),
    cas_number = c("67-64-1", "64-17-5", "71-43-2"),
    consensus_dtxsid = c("DTXSID3020001", "DTXSID5020584", NA),
    consensus_status = c("agree", "agree_caveat", "error"),
    .pinned = c(FALSE, FALSE, TRUE),
    .manual_entry = c(FALSE, FALSE, TRUE),
    .suggested_column = c(NA_character_, "dtxsid_cas_number", NA_character_),
    row_flag = c(NA_character_, "FOLLOW-UP", "VERIFIED"),
    row_flag_reason = c(NA_character_, "Needs review after reimport", NA_character_)
  )

  # Consensus summary
  consensus_summary <- list(
    n_agree = 1,
    n_disagree = 0,
    n_agree_caveat = 1,
    n_single = 0,
    n_manual = 0,
    n_error = 1,
    n_unresolvable = 0
  )

  # Cleaning audit
  cleaning_audit <- tibble::tibble(
    row_id = c(1L, 2L),
    field = c("chemical_name", "cas_number"),
    step = c("text_clean", "cas_normalize"),
    original_value = c(" acetone ", "67641"),
    new_value = c("acetone", "67-64-1"),
    reason = c("trimmed whitespace", "added hyphens")
  )

  # Reference lists (using tibble format with term, source, active)
  reference_lists <- list(
    functional_categories = tibble::tibble(
      term = c("solvent", "reagent"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    ),
    stop_words = tibble::tibble(
      term = c("test", "unknown"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    ),
    block_patterns = tibble::tibble(
      term = c("^\\s*$", "^-+$"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    ),
    strip_terms = tibble::tibble(
      term = c("pure", "modified"),
      source = c("app_default", "legacy_review"),
      active = c(TRUE, FALSE)
    )
  )

  # Column tags
  column_tags <- list(
    chemical_name = "Name",
    cas_number = "CASRN",
    quantity = "Other"
  )

  # Detection info
  detection <- list(
    method = "heuristic",
    confidence = 0.95,
    header_row = 1L
  )

  # File info
  file_info <- list(
    name = "test_chemicals.csv",
    size = 1024
  )

  list(
    raw = raw,
    ingest_raw = ingest_raw,
    cleaned_data = cleaned_data,
    resolution_state = resolution_state,
    consensus_summary = consensus_summary,
    cleaning_audit = cleaning_audit,
    reference_lists = reference_lists,
    column_tags = column_tags,
    detection = detection,
    file_info = file_info
  )
}

# ===== Test Suite: multi-sheet export =====

test_that("build_export_sheets returns list of length 9 without optional cleaned data", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  expect_type(sheets, "list")
  expect_length(sheets, 10)
})

test_that("Sheet names match expected", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  expected_names <- c(
    "Raw Data",
    "Curated Data",
    "Accepted Identities",
    "Summary",
    "Cleaning Audit",
    "Reference Lists",
    "Column Tags",
    "Pipeline Config",
    "Session State",
    "ToxVal Output"
  )

  expect_equal(names(sheets), expected_names)
})

test_that("Cleaned Data sheet is included when cleaned_data is provided", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info,
    cleaned_data = test_data$cleaned_data
  )

  expect_true("Cleaned Data" %in% names(sheets))
  expect_equal(sheets[["Cleaned Data"]], test_data$cleaned_data)
})

test_that("Session State sheet contains internal state and zero summary counts", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  session_state <- sheets[["Session State"]]
  row_state <- session_state %>% dplyr::filter(record_type == "row_state")
  summary_state <- session_state %>% dplyr::filter(record_type == "consensus_summary")

  expect_equal(row_state$.pinned, test_data$resolution_state$.pinned)
  expect_equal(row_state$.manual_entry, test_data$resolution_state$.manual_entry)
  expect_equal(row_state$.suggested_column, test_data$resolution_state$.suggested_column)
  expect_equal(row_state$row_flag, test_data$resolution_state$row_flag)
  expect_equal(row_state$row_flag_reason, test_data$resolution_state$row_flag_reason)

  zero_counts <- summary_state %>%
    dplyr::filter(key %in% c("n_disagree", "n_manual")) %>%
    dplyr::pull(value)
  expect_equal(zero_counts, c("0", "0"))
})

test_that("Sheet 8 ToxVal Output contains placeholder when toxval_output is NULL", {
  td <- create_test_data()
  sheets <- build_export_sheets(
    raw = td$raw,
    resolution_state = td$resolution_state,
    consensus_summary = td$consensus_summary,
    cleaning_audit = td$cleaning_audit,
    reference_lists = td$reference_lists,
    column_tags = td$column_tags,
    detection = td$detection,
    file_info = td$file_info
  )

  expect_equal(length(sheets), 10)
  expect_true("ToxVal Output" %in% names(sheets))
  expect_equal(names(sheets[["ToxVal Output"]]), "note")
  expect_true(grepl("Harmonization not run", sheets[["ToxVal Output"]]$note))
})

test_that("Sheet 8 ToxVal Output contains data when toxval_output provided", {
  td <- create_test_data()

  # Minimal 56-column fixture (use load_toxval_schema for template)
  cache_dir <- system.file("extdata/reference_cache", package = "concert")
  schema <- load_toxval_schema(cache_dir)
  # Create 1-row toxval tibble from schema
  toxval_row <- as.list(schema)
  toxval_row <- lapply(toxval_row, function(x) {
    if (is.character(x)) NA_character_ else NA_real_
  })
  toxval_row$dtxsid <- "DTXSID7020182"
  toxval_row$toxval_numeric <- 0.5
  toxval_data <- tibble::as_tibble(toxval_row)

  sheets <- build_export_sheets(
    raw = td$raw,
    resolution_state = td$resolution_state,
    consensus_summary = td$consensus_summary,
    cleaning_audit = td$cleaning_audit,
    reference_lists = td$reference_lists,
    column_tags = td$column_tags,
    detection = td$detection,
    file_info = td$file_info,
    toxval_output = toxval_data
  )

  expect_equal(length(sheets), 10)
  expect_equal(ncol(sheets[["ToxVal Output"]]), 56)
  expect_equal(sheets[["ToxVal Output"]]$dtxsid, "DTXSID7020182")
})

test_that("Harmonization Audit sheet is appended when harmonize_audit is provided", {
  td <- create_test_data()
  harmonize_audit <- tibble::tibble(
    measurement_column = c("result", "reporting_limit"),
    measurement_role = c("Result", "Numeric"),
    orig_row_id = c(1L, 1L),
    orig_result = c("5", "1000"),
    numeric_value = c(5, 1000),
    qualifier = c("", ""),
    range_bin = c("as_is", "as_is"),
    parse_flag = c("", ""),
    orig_unit = c("ug/L", "ug/L"),
    harmonized_value = c(0.005, 1),
    harmonized_unit = c("mg/L", "mg/L"),
    conversion_factor = c(0.001, 0.001),
    unit_flag = c("", "")
  )

  sheets <- build_export_sheets(
    raw = td$raw,
    resolution_state = td$resolution_state,
    consensus_summary = td$consensus_summary,
    cleaning_audit = td$cleaning_audit,
    reference_lists = td$reference_lists,
    column_tags = td$column_tags,
    detection = td$detection,
    file_info = td$file_info,
    harmonize_audit = harmonize_audit
  )

  expect_length(sheets, 11)
  expect_true("Harmonization Audit" %in% names(sheets))
  expect_equal(sheets[["Harmonization Audit"]], harmonize_audit)
})

test_that("Column Tags sheet preserves Numeric tags", {
  td <- create_test_data()
  td$column_tags$reporting_limit <- "Numeric"

  sheets <- build_export_sheets(
    raw = td$raw,
    resolution_state = td$resolution_state,
    consensus_summary = td$consensus_summary,
    cleaning_audit = td$cleaning_audit,
    reference_lists = td$reference_lists,
    column_tags = td$column_tags,
    detection = td$detection,
    file_info = td$file_info
  )

  tag_row <- sheets[["Column Tags"]][sheets[["Column Tags"]]$Column == "reporting_limit", ]
  expect_equal(unname(tag_row$Type), "Numeric")
})

test_that("Curated Data has needs_review column, no .pinned column", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  curated <- sheets[["Curated Data"]]

  expect_true("needs_review" %in% names(curated))
  expect_false(".pinned" %in% names(curated))
  expect_false(".manual_entry" %in% names(curated))

  # FOLLOW-UP remains pending alongside system error/unresolvable states.
  expect_equal(curated$needs_review, c(FALSE, TRUE, TRUE))
})

test_that("Curated Data includes row_flag reason without extra flag metadata", {
  test_data <- create_test_data()
  test_data$resolution_state$row_flag <- c("BAD", NA_character_, "VERIFIED")
  test_data$resolution_state$row_flag_reason <- c("No DTXSID or WQX match", NA_character_, NA_character_)

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  curated <- sheets[["Curated Data"]]

  expect_true("row_flag" %in% names(curated))
  expect_true("row_flag_reason" %in% names(curated))
  expect_equal(curated$row_flag, c("BAD", NA_character_, "VERIFIED"))
  expect_equal(curated$row_flag_reason, c("No DTXSID or WQX match", NA_character_, NA_character_))
  expect_false("row_flag_timestamp" %in% names(curated))
  expect_false("row_flag_method" %in% names(curated))
  expect_false("row_flag_note" %in% names(curated))
})

test_that("Curated Data preserves generated detection fields", {
  test_data <- create_test_data()
  test_data$resolution_state$result_flag <- c(TRUE, FALSE, TRUE)
  test_data$resolution_state$detection_event_class <- c(
    "robust_reportable_detect",
    "non_reportable",
    "review_required"
  )
  test_data$resolution_state$detection_basis <- c(
    "positive_result_above_reporting_limit",
    "result_at_or_below_reporting_limit",
    "positive_result_missing_reporting_limit"
  )
  test_data$resolution_state$detection_review_flag <- c(FALSE, FALSE, TRUE)
  test_data$resolution_state$qualifier_followup_flag <- c(FALSE, TRUE, FALSE)
  test_data$resolution_state$numeric_followup_flag <- c(FALSE, FALSE, TRUE)

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  curated <- sheets[["Curated Data"]]
  expect_equal(curated$result_flag, c(TRUE, FALSE, TRUE))
  expect_equal(curated$detection_event_class, test_data$resolution_state$detection_event_class)
  expect_equal(curated$detection_review_flag, c(FALSE, FALSE, TRUE))
  expect_equal(curated$qualifier_followup_flag, c(FALSE, TRUE, FALSE))
  expect_equal(curated$numeric_followup_flag, c(FALSE, FALSE, TRUE))
})

test_that("ToxVal Output remains fixed schema when detection fields exist in curated data", {
  test_data <- create_test_data()
  test_data$resolution_state$result_flag <- TRUE
  test_data$resolution_state$detection_review_flag <- FALSE

  cache_dir <- system.file("extdata/reference_cache", package = "concert")
  schema <- load_toxval_schema(cache_dir)
  toxval_row <- as.list(schema)
  toxval_row <- lapply(toxval_row, function(x) {
    if (is.character(x)) NA_character_ else NA_real_
  })
  toxval_row$dtxsid <- "DTXSID7020182"
  toxval_row$toxval_numeric <- 0.5
  toxval_data <- tibble::as_tibble(toxval_row)

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info,
    toxval_output = toxval_data
  )

  expect_equal(ncol(sheets[["ToxVal Output"]]), 56)
  expect_false("result_flag" %in% names(sheets[["ToxVal Output"]]))
})

test_that("Curated Data initializes missing row_flag and keeps BAD separate from needs_review", {
  test_data <- create_test_data()
  test_data$resolution_state$consensus_status[1] <- "agree"
  test_data$resolution_state$row_flag <- NULL
  test_data$resolution_state$row_flag_reason <- NULL

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  curated <- sheets[["Curated Data"]]
  expect_true("row_flag" %in% names(curated))
  expect_true("row_flag_reason" %in% names(curated))
  expect_true(all(is.na(curated$row_flag)))
  expect_true(all(is.na(curated$row_flag_reason)))

  flagged_state <- test_data$resolution_state
  flagged_state$row_flag <- c("BAD", NA_character_, NA_character_)
  flagged_state$row_flag_reason <- c("No recovery path", NA_character_, NA_character_)
  flagged_sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = flagged_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  flagged_curated <- flagged_sheets[["Curated Data"]]
  expect_equal(flagged_curated$row_flag[1], "BAD")
  expect_equal(flagged_curated$row_flag_reason[1], "No recovery path")
  expect_false(flagged_curated$needs_review[1])
})

test_that("Summary has Metric and Value columns with correct row count", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  summary <- sheets[["Summary"]]

  expect_true("Metric" %in% names(summary))
  expect_true("Value" %in% names(summary))
  expect_equal(nrow(summary), 11) # 10 consensus metrics + match rate

  # Check that Total Rows metric is present
  expect_true("Total Rows" %in% summary$Metric)
})

test_that("Reference Lists has type, term, source, active columns", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  ref_lists <- sheets[["Reference Lists"]]

  expect_true("type" %in% names(ref_lists))
  expect_true("term" %in% names(ref_lists))
  expect_true("pattern" %in% names(ref_lists))
  expect_true("match_mode" %in% names(ref_lists))
  expect_true("source" %in% names(ref_lists))
  expect_true("active" %in% names(ref_lists))
  expect_true("notes" %in% names(ref_lists))
})

test_that("Reference Lists type values are singular (no plurals)", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  ref_lists <- sheets[["Reference Lists"]]
  unique_types <- unique(ref_lists$type)

  # Should have singular forms
  expect_true("functional_category" %in% unique_types)
  expect_true("stop_word" %in% unique_types)
  expect_true("block_pattern" %in% unique_types)
  expect_true("strip_term" %in% unique_types)

  # Should NOT have plural forms
  expect_false("functional_categories" %in% unique_types)
  expect_false("stop_words" %in% unique_types)
  expect_false("block_patterns" %in% unique_types)
  expect_false("strip_terms" %in% unique_types)
})

test_that("Reference Lists strip_term round-trips through Excel export parsing", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  temp_file <- tempfile(fileext = ".xlsx")
  writexl::write_xlsx(sheets, temp_file)
  on.exit(unlink(temp_file), add = TRUE)

  parsed <- parse_concert_export(temp_file)
  strip_rows <- parsed$reference_lists %>%
    dplyr::filter(type == "strip_term")

  expect_equal(sort(strip_rows$term), c("modified", "pure"))
  expect_true(all(c("pattern", "match_mode") %in% names(strip_rows)))
})

test_that("Reference Lists preserve explicit match semantics through merge", {
  existing <- list(
    functional_categories = tibble::tibble(term = "solvent", source = "app_default", active = TRUE),
    stop_words = tibble::tibble(term = "test", source = "app_default", active = TRUE),
    block_patterns = tibble::tibble(term = "^\\s*$", source = "app_default", active = TRUE),
    strip_terms = tibble::tibble(term = "pure", source = "app_default", active = TRUE)
  )
  imported <- tibble::tibble(
    type = c("block_pattern", "strip_term"),
    term = c("alcohol", "and its salts"),
    pattern = c("^alcohol$", "and its\\s+salts"),
    match_mode = c("regex", "regex"),
    source = c("user", "user"),
    active = c(TRUE, TRUE),
    notes = c("exact pseudo-analyte", "context-aware strip")
  )

  result <- merge_reference_lists(existing, imported)

  alcohol <- result$block_patterns %>% dplyr::filter(term == "alcohol")
  salt <- result$strip_terms %>% dplyr::filter(term == "and its salts")

  expect_equal(alcohol$pattern, "^alcohol$")
  expect_equal(alcohol$match_mode, "regex")
  expect_equal(alcohol$notes, "exact pseudo-analyte")
  expect_equal(salt$pattern, "and its\\s+salts")
  expect_equal(salt$match_mode, "regex")
})

test_that("Pipeline Config has key and value columns", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  config <- sheets[["Pipeline Config"]]

  expect_true("key" %in% names(config))
  expect_true("value" %in% names(config))
})

test_that("NULL cleaning_audit produces empty Cleaning Audit sheet (0 rows, correct columns)", {
  test_data <- create_test_data()
  test_data$cleaning_audit <- NULL

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit, # NULL
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  audit <- sheets[["Cleaning Audit"]]

  expect_equal(nrow(audit), 0)
  expect_true("row_id" %in% names(audit))
  expect_true("field" %in% names(audit))
  expect_true("step" %in% names(audit))
  expect_true("original_value" %in% names(audit))
  expect_true("new_value" %in% names(audit))
  expect_true("reason" %in% names(audit))
})

# ===== Test Suite: audit document =====

test_that("Pipeline Config contains concert_export key with value 'true'", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  config <- sheets[["Pipeline Config"]]

  concert_value <- config %>%
    dplyr::filter(key == "concert_export") %>%
    dplyr::pull(value)

  expect_equal(concert_value, "true")
})

test_that("Pipeline Config contains export_timestamp key", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  config <- sheets[["Pipeline Config"]]

  expect_true("export_timestamp" %in% config$key)
})

test_that("Pipeline Config contains header_row key", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  config <- sheets[["Pipeline Config"]]
  header_row <- config %>%
    dplyr::filter(key == "header_row") %>%
    dplyr::pull(value)

  expect_equal(header_row, as.character(test_data$detection$header_row))
})

test_that("Raw Data sheet uses detected column names instead of ingest V columns", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$ingest_raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info,
    detected_data = test_data$raw
  )

  raw_sheet <- sheets[["Raw Data"]]

  expect_equal(raw_sheet, test_data$raw)
  expect_false(any(names(raw_sheet) %in% c("V1", "V2", "V3")))
})

# ===== Test Suite: Excel validation =====

test_that("validate_excel_size returns TRUE for small data frame", {
  result <- validate_excel_size(mtcars, "Test")
  expect_true(result)
})

test_that("Excel validation identifies a sheet with 16,385 columns", {
  # One row is enough to exercise the column limit.
  wide <- as.data.frame(matrix(seq_len(16385L), nrow = 1L))
  expect_error(validate_excel_size(wide, "Curated Data"), "Sheet 'Curated Data' exceeds Excel column limit")
})

test_that("Excel validation reserves a row for the header and identifies the oversized sheet", {
  expect_true(validate_excel_size(data.frame(id = seq_len(1048575L)), "Raw Data"))
  tall <- data.frame(id = seq_len(1048576L))
  expect_error(validate_excel_size(tall, "Raw Data"), "Sheet 'Raw Data' exceeds Excel row limit")
})

# ===== Test Suite: config import =====

test_that("parse_concert_export on valid export returns all known sheets", {
  # Create a temp CONCERT export file
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )

  temp_file <- tempfile(fileext = ".xlsx")
  writexl::write_xlsx(sheets, temp_file)

  # Parse it back
  result <- parse_concert_export(temp_file)

  expect_type(result, "list")
  expect_true("reference_lists" %in% names(result))
  expect_true("column_tags" %in% names(result))
  expect_true("config" %in% names(result))
  expect_true("session_state" %in% names(result))
  expect_true("raw_data" %in% names(result))
  expect_true(result$has_full_session_state)

  # Clean up
  unlink(temp_file)
})

test_that("hydrate_session_state restores full session state from parsed export", {
  test_data <- create_test_data()
  test_data$column_tags$quantity <- "Result"

  toxval_output <- tibble::tibble(
    dtxsid = "DTXSID3020001",
    toxval_numeric = 0.5
  )
  harmonize_audit <- tibble::tibble(
    measurement_column = "quantity",
    measurement_role = "Result",
    orig_row_id = 1L,
    orig_result = "500",
    numeric_value = 500,
    qualifier = "",
    range_bin = "as_is",
    parse_flag = "",
    orig_unit = "ug/L",
    harmonized_value = 0.5,
    harmonized_unit = "mg/L",
    conversion_factor = 0.001,
    unit_flag = ""
  )
  method_results <- harmonize_methodology(c("GC-ECD", "not a method"))

  sheets <- build_export_sheets(
    raw = test_data$ingest_raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info,
    detected_data = test_data$raw,
    cleaned_data = test_data$cleaned_data,
    toxval_output = toxval_output,
    harmonize_audit = harmonize_audit,
    script_baseline_state = test_data$resolution_state,
    method_results = method_results
  )

  temp_file <- tempfile(fileext = ".xlsx")
  writexl::write_xlsx(sheets, temp_file)
  on.exit(unlink(temp_file), add = TRUE)

  parsed <- parse_concert_export(temp_file)
  hydrated <- hydrate_session_state(parsed, test_data$reference_lists)
  state <- hydrated$state

  expect_equal(hydrated$warnings, character(0))
  expect_equal(state$method_results, method_results)
  expect_equal(names(state$raw), names(test_data$raw))
  expect_equal(state$cleaned_data$cleaning_flag, test_data$cleaned_data$cleaning_flag)
  expect_equal(state$cleaning_audit$step, test_data$cleaning_audit$step)
  expect_equal(state$resolution_state$.pinned, test_data$resolution_state$.pinned)
  expect_equal(state$resolution_state$.manual_entry, test_data$resolution_state$.manual_entry)
  expect_equal(state$resolution_state$.suggested_column, test_data$resolution_state$.suggested_column)
  expect_equal(state$resolution_state$row_flag, test_data$resolution_state$row_flag)
  expect_equal(state$resolution_state$row_flag_reason, test_data$resolution_state$row_flag_reason)
  expect_equal(state$consensus_summary$n_disagree, 0)
  expect_equal(state$consensus_summary$n_manual, 0)
  expect_equal(state$detection$header_row, test_data$detection$header_row)
  expect_equal(state$toxval_output$toxval_numeric, 0.5)
  expect_equal(state$harmonize_audit$harmonized_value, 0.5)
  expect_equal(state$harmonize_results$harmonized$harmonized_unit, "mg/L")
  expect_false(detect_tag_changes(state$prev_chemical_tags, state$column_tags))
  expect_false(detect_tag_changes(state$prev_numeric_tags, state$numeric_tags))
})

test_that("replay baseline survives export/import and regenerates review overrides", {
  test_data <- create_test_data()

  # Automated baseline: what curation produced before Review Results edits.
  baseline <- test_data$resolution_state
  baseline$consensus_dtxsid <- c("DTXSID3020001", "DTXSID5020584", NA)
  baseline$consensus_status <- c("agree", "agree_caveat", "error")
  baseline$.pinned <- c(FALSE, FALSE, FALSE)
  baseline$.manual_entry <- c(FALSE, FALSE, FALSE)
  baseline$row_flag <- rep(NA_character_, 3)
  baseline$row_flag_reason <- rep(NA_character_, 3)

  final <- test_data$resolution_state
  final$consensus_dtxsid[3] <- "DTXSID9999999"
  final$consensus_status[3] <- "manual"

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = final,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info,
    script_baseline_state = baseline
  )

  config <- sheets[["Pipeline Config"]]
  expect_true("baseline_cells" %in% config$key)
  expect_gt(
    as.integer(config$value[config$key == "baseline_cells"]),
    0L
  )

  temp_file <- tempfile(fileext = ".xlsx")
  writexl::write_xlsx(sheets, temp_file)
  on.exit(unlink(temp_file), add = TRUE)

  parsed <- parse_concert_export(temp_file)
  hydrated <- hydrate_session_state(parsed, test_data$reference_lists)
  state <- hydrated$state

  expect_equal(hydrated$warnings, character(0))
  restored_baseline <- state$script_baseline_state
  expect_equal(restored_baseline$consensus_dtxsid, baseline$consensus_dtxsid)
  expect_equal(restored_baseline$consensus_status, baseline$consensus_status)
  expect_equal(restored_baseline$.pinned, baseline$.pinned)
  expect_equal(restored_baseline$.manual_entry, baseline$.manual_entry)
  expect_equal(restored_baseline$row_flag, baseline$row_flag)

  # The regenerated replay spec reproduces the review edits from the import.
  spec <- build_review_overrides(
    restored_baseline,
    state$resolution_state,
    tag_map = list(chemical_name = "Name", cas_number = "CASRN")
  )
  expect_s3_class(spec, "concert_review_override_spec")
  replayed <- apply_review_overrides(restored_baseline, spec)
  expect_equal(replayed$consensus_dtxsid, state$resolution_state$consensus_dtxsid)
  expect_equal(replayed$consensus_status, state$resolution_state$consensus_status)
  expect_equal(replayed$row_flag, state$resolution_state$row_flag)
})

test_that("imports without baseline records reconstruct a full replay against raw", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )
  expect_false("baseline_cells" %in% sheets[["Pipeline Config"]]$key)

  temp_file <- tempfile(fileext = ".xlsx")
  writexl::write_xlsx(sheets, temp_file)
  on.exit(unlink(temp_file), add = TRUE)

  parsed <- parse_concert_export(temp_file)
  hydrated <- hydrate_session_state(parsed, test_data$reference_lists)

  expect_match(
    paste(hydrated$warnings, collapse = "\n"),
    "no replay baseline"
  )

  restored_baseline <- hydrated$state$script_baseline_state
  resolution <- hydrated$state$resolution_state

  # Review-decision columns are reset in the baseline so every imported
  # correction (dtxsid, flags, pins) becomes an explicit replay override.
  expect_true(!any(restored_baseline$.pinned))
  expect_true(all(is.na(restored_baseline$row_flag)))
  expect_false(isTRUE(all.equal(
    restored_baseline$consensus_dtxsid,
    resolution$consensus_dtxsid
  )))

  spec <- build_review_overrides(
    restored_baseline,
    resolution,
    tag_map = list(chemical_name = "Name", cas_number = "CASRN")
  )
  expect_s3_class(spec, "concert_review_override_spec")

  replayed <- apply_review_overrides(restored_baseline, spec)
  expect_equal(replayed$consensus_dtxsid, resolution$consensus_dtxsid)
  expect_equal(replayed$row_flag, resolution$row_flag)
  expect_equal(replayed$.pinned, resolution$.pinned)
})

test_that("hydrate_session_state tolerates missing optional sheets", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )
  sheets[["Cleaning Audit"]] <- NULL
  sheets[["ToxVal Output"]] <- NULL
  sheets[["Harmonization Audit"]] <- NULL

  temp_file <- tempfile(fileext = ".xlsx")
  writexl::write_xlsx(sheets, temp_file)
  on.exit(unlink(temp_file), add = TRUE)

  parsed <- parse_concert_export(temp_file)
  hydrated <- hydrate_session_state(parsed, test_data$reference_lists)

  expect_true(parsed$has_full_session_state)
  expect_s3_class(hydrated$state$cleaning_audit, "tbl_df")
  expect_null(hydrated$state$toxval_output)
  expect_null(hydrated$state$harmonize_audit)
})

test_that("parse_concert_export keeps older exports partial when Session State is missing", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )
  sheets[["Session State"]] <- NULL

  temp_file <- tempfile(fileext = ".xlsx")
  writexl::write_xlsx(sheets, temp_file)
  on.exit(unlink(temp_file), add = TRUE)

  parsed <- parse_concert_export(temp_file)

  expect_false(parsed$has_full_session_state)
  expect_true("reference_lists" %in% names(parsed))
  expect_true("column_tags" %in% names(parsed))
})

test_that("hydrate_session_state warns but restores when row counts mismatch", {
  test_data <- create_test_data()

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )
  sheets[["Raw Data"]] <- sheets[["Raw Data"]][1:2, ]

  temp_file <- tempfile(fileext = ".xlsx")
  writexl::write_xlsx(sheets, temp_file)
  on.exit(unlink(temp_file), add = TRUE)

  parsed <- parse_concert_export(temp_file)
  hydrated <- hydrate_session_state(parsed, test_data$reference_lists)

  expect_match(paste(hydrated$warnings, collapse = "\n"), "row count")
  expect_equal(nrow(hydrated$state$resolution_state), 3)
})

test_that("parse_concert_export on regular Excel file returns NULL", {
  # Create a regular Excel file without Pipeline Config sheet
  regular_file <- tempfile(fileext = ".xlsx")
  writexl::write_xlsx(list("Sheet1" = mtcars), regular_file)

  result <- parse_concert_export(regular_file)

  expect_null(result)

  # Clean up
  unlink(regular_file)
})

test_that("parse_concert_export on non-existent file returns NULL with warning", {
  expect_warning(
    result <- parse_concert_export("/nonexistent/file.xlsx"),
    regexp = "Failed to parse"
  )

  expect_null(result)
})

# ===== Test Suite: reference list merge =====

test_that("merge_reference_lists with non-overlapping terms appends imported entries", {
  # Existing lists
  existing <- list(
    functional_categories = tibble::tibble(
      term = c("solvent", "reagent"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    ),
    stop_words = tibble::tibble(
      term = c("test", "unknown"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    ),
    block_patterns = tibble::tibble(
      term = c("^\\s*$", "^-+$"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    ),
    strip_terms = tibble::tibble(
      term = c("pure", "grade"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    )
  )

  # Imported data (non-overlapping)
  imported <- tibble::tibble(
    type = c("functional_category", "stop_word", "block_pattern", "strip_term"),
    term = c("catalyst", "blank", "^[.]+$", "modified"),
    source = c("imported", "imported", "imported", "imported"),
    active = c(TRUE, TRUE, TRUE, FALSE)
  )

  result <- merge_reference_lists(existing, imported)

  # Check that new terms were added
  expect_true("catalyst" %in% result$functional_categories$term)
  expect_true("blank" %in% result$stop_words$term)
  expect_true("^[.]+$" %in% result$block_patterns$term)
  expect_true("modified" %in% result$strip_terms$term)

  # Check counts
  expect_equal(nrow(result$functional_categories), 3) # 2 existing + 1 imported
  expect_equal(nrow(result$stop_words), 3)
  expect_equal(nrow(result$block_patterns), 3)
  expect_equal(nrow(result$strip_terms), 3)
})

test_that("merge_reference_lists with overlapping terms keeps imported version", {
  # Existing lists
  existing <- list(
    functional_categories = tibble::tibble(
      term = c("solvent", "reagent"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    ),
    stop_words = tibble::tibble(
      term = c("test", "unknown"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    ),
    block_patterns = tibble::tibble(
      term = c("^\\s*$", "^-+$"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    ),
    strip_terms = tibble::tibble(
      term = c("pure", "grade"),
      source = c("app_default", "app_default"),
      active = c(TRUE, TRUE)
    )
  )

  # Imported data (overlapping terms)
  imported <- tibble::tibble(
    type = c("functional_category", "strip_term"),
    term = c("solvent", "pure"),
    source = c("user_edit", "user_edit"), # Will be overwritten to "imported"
    active = c(FALSE, FALSE)
  )

  result <- merge_reference_lists(existing, imported)

  # Find the "solvent" entry
  solvent_entry <- result$functional_categories %>%
    dplyr::filter(term == "solvent")

  # Should have imported source and the imported active value
  expect_equal(solvent_entry$source, "imported")
  expect_equal(solvent_entry$active, FALSE)

  # Should still have 2 entries (not duplicated)
  expect_equal(nrow(result$functional_categories), 2)

  pure_entry <- result$strip_terms %>%
    dplyr::filter(term == "pure")
  expect_equal(pure_entry$source, "imported")
  expect_false(pure_entry$active)
  expect_equal(nrow(result$strip_terms), 2)
})

test_that("merge_reference_lists preserves all four reference list types", {
  existing <- list(
    functional_categories = tibble::tibble(
      term = c("solvent"),
      source = c("app_default"),
      active = c(TRUE)
    ),
    stop_words = tibble::tibble(
      term = c("test"),
      source = c("app_default"),
      active = c(TRUE)
    ),
    block_patterns = tibble::tibble(
      term = c("^\\s*$"),
      source = c("app_default"),
      active = c(TRUE)
    ),
    strip_terms = tibble::tibble(
      term = c("pure"),
      source = c("app_default"),
      active = c(TRUE)
    )
  )

  imported <- tibble::tibble(
    type = c("functional_category", "stop_word", "block_pattern", "strip_term"),
    term = c("catalyst", "blank", "^[.]+$", "modified"),
    source = c("imported", "imported", "imported", "imported"),
    active = c(TRUE, TRUE, TRUE, FALSE)
  )

  result <- merge_reference_lists(existing, imported)

  # All four reference list types should exist
  expect_true("functional_categories" %in% names(result))
  expect_true("stop_words" %in% names(result))
  expect_true("block_patterns" %in% names(result))
  expect_true("strip_terms" %in% names(result))

  # Each should have 2 entries
  expect_equal(nrow(result$functional_categories), 2)
  expect_equal(nrow(result$stop_words), 2)
  expect_equal(nrow(result$block_patterns), 2)
  expect_equal(nrow(result$strip_terms), 2)
})

test_that("Accepted Identities sheet preserves audit consensus and source data", {
  td <- create_test_data()
  sheets <- build_export_sheets(
    td$raw,
    td$resolution_state,
    td$consensus_summary,
    td$cleaning_audit,
    td$reference_lists,
    td$column_tags,
    td$detection,
    td$file_info
  )
  expect_equal(sheets[["Curated Data"]]$consensus_dtxsid, td$resolution_state$consensus_dtxsid)
  expect_equal(sheets[["Accepted Identities"]]$chemical_name, "Acetone")
  expect_equal(sheets[["Accepted Identities"]]$accepted_dtxsid, "DTXSID3020001")
  path <- tempfile(fileext = ".xlsx")
  writexl::write_xlsx(sheets, path)
  restored <- hydrate_session_state(parse_concert_export(path))
  expect_equal(
    identity_review_state(restored$state$resolution_state)$accepted_dtxsid,
    c("DTXSID3020001", NA_character_, NA_character_)
  )
})

# ===== Large-session round trips (#94) =====
# readxl guesses types from the first 1,000 rows by default. Session State puts
# row-state records first, and sparse evidence can first appear after row 1,000;
# both were coerced to NA on re-import.

large_session_roundtrip <- function(rs) {
  sheets <- build_export_sheets(
    raw = rs,
    resolution_state = rs,
    consensus_summary = list(n_agree = nrow(rs)),
    cleaning_audit = NULL,
    reference_lists = list(),
    column_tags = list(raw_name = "Name"),
    detection = list(method = "manual", header_row = 1L),
    file_info = list(name = "input.csv", size = 1),
    toxval_identity_mode = "accepted"
  )
  path <- tempfile(fileext = ".xlsx")
  on.exit(unlink(path))
  writexl::write_xlsx(sheets, path)
  parse_concert_export(path)
}

large_session_rows <- function(n) {
  rs <- tibble::tibble(
    raw_name = rep("Acetone", n),
    consensus_dtxsid = rep("DTXSID8021482", n),
    consensus_status = rep("agree", n),
    multi_analyte_resolution = rep(NA_character_, n),
    component_cas_unresolved = rep(NA, n),
    cas_extraction_count = rep(NA_real_, n)
  )
  rs$multi_analyte_resolution[n] <- "keep_combined"
  rs$component_cas_unresolved[n] <- TRUE
  rs$cas_extraction_count[n] <- 2
  rs
}

test_that("sessions around the 1,000-row type-guess window hydrate portable inputs", {
  skip_if_not_installed("writexl")
  for (n in c(999L, 1000L, 1001L)) {
    parsed <- large_session_roundtrip(large_session_rows(n))
    expect_type(parsed$session_state$key, "character")
    expect_type(parsed$session_state$value, "character")
    hydrated <- hydrate_session_state(parsed)
    expect_identical(hydrated$state$toxval_identity_mode, "accepted", label = paste(n, "rows"))
  }
})

test_that("evidence first populated after row 1,000 survives re-import with its type", {
  skip_if_not_installed("writexl")
  rs <- large_session_rows(1001L)
  parsed <- large_session_roundtrip(rs)
  curated <- parsed$curated_data
  expect_identical(curated$multi_analyte_resolution, rs$multi_analyte_resolution)
  expect_identical(curated$component_cas_unresolved, rs$component_cas_unresolved)
  expect_identical(curated$cas_extraction_count, rs$cas_extraction_count)
})

test_that("identity eligibility and scope blockers survive a large round trip", {
  skip_if_not_installed("writexl")
  rs <- large_session_rows(1001L)
  parsed <- large_session_roundtrip(rs)
  restored <- hydrate_session_state(parsed)$state$resolution_state
  before <- identity_review_state(rs)
  after <- identity_review_state(restored)
  expect_identical(after$identity_status, before$identity_status)
  expect_identical(after$identity_blockers[1001], "unresolved_scope")
})

test_that("100k-row export parses in budget with full-sheet type guessing", {
  skip_on_cran()
  skip_if_not_installed("writexl")
  # Measured 1.4s on a dev laptop (1.3s before full-sheet guessing); ceiling ~10x.
  rs <- large_session_rows(1e5L)
  sheets <- build_export_sheets(
    raw = rs,
    resolution_state = rs,
    consensus_summary = list(n_agree = nrow(rs)),
    cleaning_audit = NULL,
    reference_lists = list(),
    column_tags = list(raw_name = "Name"),
    detection = list(method = "manual", header_row = 1L),
    file_info = list(name = "input.csv", size = 1)
  )
  path <- tempfile(fileext = ".xlsx")
  on.exit(unlink(path))
  writexl::write_xlsx(sheets, path)
  elapsed <- system.time(parsed <- parse_concert_export(path))[["elapsed"]]
  expect_lt(elapsed, 15, label = sprintf("%.2fs elapsed", elapsed))
  expect_identical(parsed$curated_data$multi_analyte_resolution[1e5], "keep_combined")
})

test_that("review notes survive a workbook upload and replay as review overrides", {
  test_data <- create_test_data()
  test_data$resolution_state$review_note <- c("picked by hand", NA, NA)

  sheets <- build_export_sheets(
    raw = test_data$raw,
    resolution_state = test_data$resolution_state,
    consensus_summary = test_data$consensus_summary,
    cleaning_audit = test_data$cleaning_audit,
    reference_lists = test_data$reference_lists,
    column_tags = test_data$column_tags,
    detection = test_data$detection,
    file_info = test_data$file_info
  )
  temp_file <- withr::local_tempfile(fileext = ".xlsx")
  writexl::write_xlsx(sheets, temp_file)

  state <- suppressMessages(hydrate_session_state(parse_concert_export(temp_file)))$state
  expect_equal(state$resolution_state$review_note, c("picked by hand", NA, NA))

  overrides <- build_review_overrides(state$script_baseline_state, state$resolution_state)
  expect_true("review_note" %in% overrides$column)
  expect_true("review_note" %in% review_signature_excluded_columns())
})
