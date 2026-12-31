# Test file for clean_unicode integration
# Tests chemistry-specific unicode handling

test_that("clean_unicode handles chemistry-specific unicode", {
  # Test: Greek alpha becomes 'alpha' (plain text, current ComptoxR format)
  expect_equal(clean_unicode("\u03B1-tocopherol"), "alpha-tocopherol")

  # Test: Greek beta becomes 'beta'
  expect_equal(clean_unicode("\u03B2-carotene"), "beta-carotene")

  # Test: NA passthrough
  expect_equal(clean_unicode(NA_character_), NA_character_)
  expect_true(is.na(clean_unicode(NA)))
})

test_that("run_cleaning_pipeline converts Greek letters to plain text", {
  # Create test dataframe with Greek alpha
  test_df <- tibble::tibble(
    chemical_name = c("acetone", "\u03B1-tocopherol", "ethanol")
  )

  result <- run_cleaning_pipeline(test_df)

  # Verify: Greek alpha becomes plain text 'alpha' (current ComptoxR format)
  expect_equal(result$cleaned_data$chemical_name[2], "alpha-tocopherol")
})

test_that("unicode_cols limits Unicode folding to the named columns", {
  df <- tibble::tibble(name = "α-tocopherol", unit = "µg/L", source_label = "Site µ-3")
  limited <- run_cleaning_pipeline(df, unicode_cols = c("name", "unit", "not_in_data"))
  expect_identical(limited$cleaned_data$name, "alpha-tocopherol")
  expect_identical(limited$cleaned_data$unit, "ug/L")
  # An untagged key keeps the source text, so it still joins to its parent table.
  expect_identical(limited$cleaned_data$source_label, df$source_label)
  expect_false("source_label" %in% limited$audit_trail$field)
  expect_identical(run_cleaning_pipeline(df)$cleaned_data$source_label, "Site u-3")
  expect_false(precheck_unicode_to_ascii(df["source_label"], "name")$should_run)
  expect_identical(precheck_unicode_to_ascii(df, c("name", "unit"))$est_changes, 2L)
  untouched <- run_cleaning_pipeline(df["source_label"], unicode_cols = "name")
  expect_identical(untouched$cleaned_data$source_label, df$source_label)
  expect_false("unicode_to_ascii" %in% untouched$audit_trail$step)
})

test_that("headless and app cleaning fold Unicode only in tagged columns", {
  df <- tibble::tibble(
    name = "\u03B1-tocopherol",
    cas = "59-02-9",
    unit = "\u00B5g/L",
    species = "Daphnia \u2013 magna",
    media = "Fresh\u00A0water",
    source_label = "Site \u00B5-3"
  )
  tags <- list(name = "Name", cas = "CASRN", unit = "Unit", species = "Species", media = "Media")
  mask <- lapply(default_cleaning_step_mask(), function(x) FALSE)
  mask$unicode <- TRUE
  refs <- list(
    functional_categories = empty_reference_list_tbl(),
    stop_words = empty_reference_list_tbl(),
    block_patterns = empty_reference_list_tbl(),
    strip_terms = empty_reference_list_tbl()
  )
  state <- list(clean_data = df, tag_map = tags, reference_lists = refs)
  headless <- suppressMessages(stage_clean(state, cleaning_steps = mask))$cleaning_result$cleaned_data
  expect_identical(headless$name, "alpha-tocopherol")
  expect_identical(headless$unit, "ug/L")
  expect_false(any(grepl("[^ -~]", unlist(headless[c("species", "media")]))))
  expect_identical(headless$source_label, df$source_label)

  run_app_cleaning <- function(store) {
    shiny::testServer(mod_clean_data_server, args = list(data_store = store), {
      session$flushReact()
      session$setInputs(run_pipeline = 1L)
      # The preflight counts only the tagged cells: name, unit, species and media.
      expect_identical(preflight_checks()$unicode$est_changes, if (is.null(store$column_tags)) 5L else 4L)
      session$setInputs(
        step_unicode = TRUE,
        step_whitespace = FALSE,
        step_cas = FALSE,
        step_names = FALSE,
        step_synonyms = FALSE,
        step_isotopes = FALSE,
        step_multi = FALSE,
        step_chiral = FALSE,
        step_units = FALSE,
        step_duration = FALSE,
        step_dates = FALSE,
        step_media = FALSE,
        run_checked = 1L
      )
    })
    store$cleaned_data
  }
  store <- shiny::reactiveValues(
    clean = df,
    column_tags = list(name = "Name", cas = "CASRN"),
    numeric_tags = list(unit = "Unit"),
    metadata_tags = list(species = "Species"),
    study_type_tags = list(media = "Media"),
    reference_lists = refs,
    harmonize_run_nonce = 0L
  )
  expect_no_warning(app <- shiny::isolate(run_app_cleaning(store)))
  expect_identical(app[names(df)], headless[names(df)])

  # With nothing tagged, every text column is converted.
  untagged <- shiny::reactiveValues(clean = df, reference_lists = refs, harmonize_run_nonce = 0L)
  expect_no_warning(everything <- shiny::isolate(run_app_cleaning(untagged)))
  expect_identical(everything$source_label, "Site u-3")
  expect_identical(everything$name, "alpha-tocopherol")
})

test_that("post-curation Unicode QC skips the untagged source columns cleaning leaves as written", {
  store <- list(clean = tibble::tibble(name = "x", source_label = "x"), column_tags = list(name = "Name"))
  resolution <- tibble::tibble(name = "\u2122 brand", source_label = "Site \u00B5-3", preferredName = "\u00C5")
  expect_identical(unicode_qc_skip_columns(store), "source_label")
  qc <- perform_unicode_qc(resolution, unicode_qc_skip_columns(store))
  expect_identical(qc$rows_with_non_ascii, 1L)
  # The trademark sign has a mapping, so only the unmapped ring-A is reported as unhandled.
  expect_identical(names(qc$unhandled_chars), "U+00C5")
  expect_identical(perform_unicode_qc(resolution["source_label"], "source_label")$rows_with_non_ascii, 0)
  # With nothing tagged, cleaning converts every column, so QC checks every column.
  expect_identical(unicode_qc_skip_columns(list(clean = store$clean)), character())
})
