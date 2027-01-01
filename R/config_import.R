# Config Import Functions for CONCERT Export Re-import
#
# This module provides functions to detect, parse, and hydrate CONCERT exports.

#' Parse CONCERT Export
#'
#' Detects if an Excel file is a valid CONCERT export and extracts all
#' available export sheets. Older exports without Session State still parse for
#' reference-list and column-tag import.
#'
#' @param file_path Path to Excel file
#'
#' @return List with parsed sheet data frames and has_full_session_state, or
#'         NULL if not a valid CONCERT export
#' @export
parse_concert_export <- function(file_path) {
  tryCatch(
    {
      sheets <- readxl::excel_sheets(file_path)
      if (!"Pipeline Config" %in% sheets) {
        return(NULL)
      }

      config_df <- readxl::read_excel(file_path, sheet = "Pipeline Config")
      if (!"key" %in% names(config_df) || !"value" %in% names(config_df)) {
        return(NULL)
      }

      concert_marker <- config_df %>%
        dplyr::filter(key == "concert_export") %>%
        dplyr::pull(value)

      marker_value <- tolower(trimws(as.character(concert_marker[1] %||% "")))
      if (!identical(marker_value, "true")) {
        return(NULL)
      }

      reference_lists_df <- read_export_sheet(
        file_path,
        sheets,
        "Reference Lists",
        tibble::tibble(
          type = character(),
          term = character(),
          pattern = character(),
          match_mode = character(),
          source = character(),
          active = logical(),
          notes = character()
        )
      )

      column_tags_df <- read_export_sheet(
        file_path,
        sheets,
        "Column Tags",
        tibble::tibble(Column = character(), Type = character())
      )

      list(
        reference_lists = reference_lists_df,
        column_tags = column_tags_df,
        config = config_df,
        raw_data = read_export_sheet(file_path, sheets, "Raw Data", NULL),
        cleaned_data = read_export_sheet(file_path, sheets, "Cleaned Data", NULL),
        curated_data = read_export_sheet(file_path, sheets, "Curated Data", NULL),
        summary = read_export_sheet(file_path, sheets, "Summary", NULL),
        cleaning_audit = read_export_sheet(file_path, sheets, "Cleaning Audit", NULL),
        session_state = read_export_sheet(file_path, sheets, "Session State", NULL),
        review_reconciliation = read_export_sheet(file_path, sheets, "Review Reconciliation", NULL),
        candidate_review = read_export_sheet(file_path, sheets, "Candidate Review", NULL),
        source_identifier_evidence = read_export_sheet(file_path, sheets, "Source ID Evidence", NULL),
        identifier_diagnostics = read_export_sheet(file_path, sheets, "Identifier Diagnostics", NULL),
        toxval_output = read_export_sheet(file_path, sheets, "ToxVal Output", NULL),
        site_manifest = read_export_sheet(file_path, sheets, "Site Manifest", NULL),
        site_alias_map = read_export_sheet(file_path, sheets, "Site Alias Map", NULL),
        harmonization_audit = read_export_sheet(file_path, sheets, "Harmonization Audit", NULL),
        media_snapshot = read_export_sheet(file_path, sheets, "Media Snapshot", NULL),
        media_overrides = read_export_sheet(file_path, sheets, "Media Overrides", NULL),
        media_audit = read_export_sheet(file_path, sheets, "Media Audit", NULL),
        method_audit = read_export_sheet(file_path, sheets, "Method Audit", NULL),
        has_full_session_state = all(c("Raw Data", "Curated Data", "Session State") %in% sheets),
        sheet_names = sheets
      )
    },
    error = function(e) {
      warning("Failed to parse CONCERT export: ", conditionMessage(e))
      return(NULL)
    }
  )
}

#' Hydrate Session State
#'
#' Converts a parsed CONCERT export into values ready to assign into the Shiny
#' data_store. This function is pure and does not depend on Shiny.
#'
#' @param parsed Parsed export returned by parse_concert_export()
#' @param existing_reference_lists Current application reference lists, merged
#'   with imported reference-list rows.
#'
#' @return List with state and warnings
#' @export
hydrate_session_state <- function(parsed, existing_reference_lists = NULL) {
  if (is.null(parsed)) {
    stop("hydrate_session_state requires a parsed CONCERT export.", call. = FALSE)
  }

  warnings <- character(0)
  ignored_json <- parsed$config$value[parsed$config$key %in% "ignored_identifier_cols"]
  ignored_identifier_cols <- if (length(ignored_json)) {
    as.character(jsonlite::fromJSON(ignored_json[1]))
  } else {
    character()
  }
  raw_data <- normalize_optional_sheet(parsed$raw_data)
  cleaned_data <- normalize_optional_sheet(parsed$cleaned_data)
  cleaning_audit <- parsed$cleaning_audit %||% tibble::tibble()
  toxval_output <- normalize_toxval_output(parsed$toxval_output)
  site_alias_map <- build_site_alias_map(site_context_alias_source(parsed$site_alias_map, parsed$site_manifest))
  site_manifest_input <- if (nrow(site_alias_map) > 0L) site_alias_map else parsed$site_manifest
  site_manifest <- build_site_manifest(site_manifest_input)
  harmonization_audit <- normalize_optional_sheet(parsed$harmonization_audit)

  all_tags <- tags_from_column_tag_sheet(parsed$column_tags)
  classified_tags <- classify_tags(all_tags)

  reference_lists <- merge_reference_lists(
    existing_reference_lists,
    parsed$reference_lists
  )
  media_results <- NULL
  if (!is.null(parsed$media_snapshot)) {
    snapshot <- as.list(stats::setNames(parsed$media_snapshot$value, parsed$media_snapshot$key))
    snapshot$overrides <- restore_media_json_rows(parsed$media_overrides)
    reference_lists$media_map <- reconstruct_media_map_snapshot(snapshot)
    media_results <- restore_media_json_rows(parsed$media_audit)
  } else if (any(unlist(all_tags) == "Media")) {
    stop(
      "Incompatible media replay: snapshot metadata is missing. Re-curate this legacy export from original input.",
      call. = FALSE
    )
  }

  restored <- restore_resolution_state(
    parsed$curated_data,
    parsed$session_state
  )
  resolution_state <- restored$resolution_state
  if (!is.null(media_results) && nrow(media_results) > 0L) {
    if (
      nrow(media_results) != nrow(resolution_state) ||
        !identical(media_results$orig_row_id, seq_len(nrow(resolution_state)))
    ) {
      stop("Media audit rows do not match curated data; restore an intact export.", call. = FALSE)
    }
    resolution_state$media_original <- media_results$raw_media
    resolution_state$media <- media_results$canonical_media
    resolution_state$media_category <- media_results$media_category
    if (!is.null(toxval_output) && nrow(toxval_output) == nrow(media_results)) {
      toxval_output$media <- media_results$canonical_media
      toxval_output$media_original <- media_results$raw_media
    }
    for (col in c("envo_id", "media_flag", media_identity_fields(), "routing_status")) {
      name <- if (col == "media_flag") col else paste0("media_", col)
      resolution_state[[name]] <- media_results[[col]]
    }
  }
  warnings <- c(warnings, restored$warnings)

  dtxsid_cols <- if (!is.null(resolution_state)) {
    find_dtxsid_cols(resolution_state)
  } else {
    character(0)
  }

  consensus_summary <- parse_session_consensus_summary(parsed$session_state)
  if (length(consensus_summary) == 0 && !is.null(resolution_state)) {
    consensus_summary <- recalc_consensus_summary(resolution_state)
  }

  if (!is.null(raw_data) && !is.null(resolution_state) && nrow(raw_data) != nrow(resolution_state)) {
    warnings <- c(
      warnings,
      sprintf(
        "Raw Data row count (%d) does not match Curated Data row count (%d). Restored state may be stale.",
        nrow(raw_data),
        nrow(resolution_state)
      )
    )
  }

  detection <- hydrate_detection(parsed$config)
  file_info <- hydrate_file_info(parsed$config)
  # Keeps the sheet when the header settings are changed after the restore
  if (!is.null(raw_data)) {
    attr(raw_data, "sheet") <- detection$sheet
  }

  dedup_preview <- hydrate_dedup_preview(raw_data, classified_tags$chemical_tags)
  harmonize_results <- hydrate_harmonize_results(harmonization_audit, resolution_state)

  baseline <- restore_script_baseline(parsed$config, parsed$session_state, resolution_state)
  warnings <- c(warnings, baseline$warnings)

  state <- list(
    raw = raw_data,
    clean = raw_data,
    detection = detection,
    file_info = file_info,
    workbook_sheets = NULL,
    selected_columns = if (!is.null(raw_data)) names(raw_data) else NULL,
    column_tags = classified_tags$chemical_tags,
    ignored_identifier_cols = ignored_identifier_cols,
    numeric_tags = classified_tags$numeric_tags,
    metadata_tags = classified_tags$metadata_tags,
    study_type_tags = classified_tags$study_type_tags,
    prev_chemical_tags = classified_tags$chemical_tags,
    prev_numeric_tags = classified_tags$numeric_tags,
    cleaning_audit = cleaning_audit,
    cleaned_data = cleaned_data,
    cleaning_steps = NULL,
    reference_lists = reference_lists,
    curation_results = resolution_state,
    curation_report = NULL,
    curation_status = if (!is.null(resolution_state)) "completed" else NULL,
    dedup_preview = dedup_preview,
    consensus_data = resolution_state,
    consensus_summary = consensus_summary,
    resolution_state = resolution_state,
    script_baseline_state = baseline$state,
    dtxsid_cols = dtxsid_cols,
    priority_order = dtxsid_cols,
    review_visible_cols = NULL,
    error_filter_active = FALSE,
    unassigned_untagged_filter_active = FALSE,
    display_row_map = NULL,
    selected_error_rows = NULL,
    selected_visible_rows = NULL,
    manual_queue = list(),
    qc_results = NULL,
    site_context_detection = NULL,
    site_context_candidates = if (nrow(site_alias_map) > 0L) site_alias_map else site_manifest,
    site_alias_map = site_alias_map,
    site_manifest = site_manifest,
    site_context_status = if (nrow(site_alias_map) > 0L || nrow(site_manifest) > 0L) "curated" else NULL,
    harmonize_results = harmonize_results,
    harmonize_audit = harmonization_audit,
    media_results = media_results,
    method_results = restore_method_results(parsed$method_audit),
    media_map_working = reference_lists$media_map,
    toxval_output = toxval_output,
    toxval_identity_mode = "lookup",
    numeric_correction_queue = empty_numeric_correction_queue(),
    harmonize_results_stale = FALSE,
    changed_units = character(0)
  )
  if (!is.null(resolution_state)) {
    state$qc_results <- perform_unicode_qc(resolution_state, unicode_qc_skip_columns(state))
  }

  portable <- restore_session_inputs(parsed$session_state)
  for (key in names(portable)) {
    state[[key]] <- portable[[key]]
  }
  for (key in c("review_reconciliation", "candidate_review", "source_identifier_evidence", "identifier_diagnostics")) {
    state[[key]] <- parsed[[key]]
  }
  list(state = state, warnings = warnings)
}

restore_media_json_rows <- function(sheet) {
  if (is.null(sheet) || nrow(sheet) == 0L) {
    return(tibble::tibble())
  }
  if (!"row_json" %in% names(sheet)) {
    stop("Malformed media workbook records; restore an intact export.", call. = FALSE)
  }
  rows <- lapply(sheet$row_json, jsonlite::unserializeJSON)
  if (!all(vapply(rows, function(row) is.data.frame(row) && nrow(row) == 1L, logical(1)))) {
    stop("Malformed media workbook records; expected one typed row per record.", call. = FALSE)
  }
  dplyr::bind_rows(rows)
}

read_export_sheet <- function(file_path, sheets, sheet_name, default) {
  if (!sheet_name %in% sheets) {
    return(default)
  }
  # Session State writes row records before metadata, and sparse evidence can
  # first appear late, so type guessing must see every row (#94). Excel's row
  # limit bounds the scan.
  readxl::read_excel(file_path, sheet = sheet_name, guess_max = 1048576L)
}

normalize_optional_sheet <- function(df) {
  if (is.null(df)) {
    return(NULL)
  }
  df
}

normalize_toxval_output <- function(df) {
  if (is.null(df)) {
    return(NULL)
  }

  if (identical(names(df), "note") && nrow(df) > 0) {
    note <- as.character(df$note[1])
    if (!is.na(note) && grepl("Harmonization not run", note, fixed = TRUE)) {
      return(NULL)
    }
  }

  df
}

config_value <- function(config, key, default = NULL) {
  if (is.null(config) || !all(c("key", "value") %in% names(config))) {
    return(default)
  }

  values <- config %>%
    dplyr::filter(key == !!key) %>%
    dplyr::pull(value)

  if (length(values) == 0 || is.na(values[1])) {
    return(default)
  }

  as.character(values[1])
}

parse_number <- function(value, default = NA_real_) {
  parsed <- suppressWarnings(as.numeric(value))
  if (length(parsed) == 0 || is.na(parsed[1])) {
    return(default)
  }
  parsed[1]
}

parse_integer <- function(value, default = NA_integer_) {
  parsed <- suppressWarnings(as.integer(as.numeric(value)))
  if (length(parsed) == 0 || is.na(parsed[1])) {
    return(default)
  }
  parsed[1]
}

hydrate_detection <- function(config) {
  header_row <- parse_integer(config_value(config, "header_row", "1"), default = 1L)
  if (header_row < 1L || header_row == .Machine$integer.max) {
    header_row <- 1L
  }
  header_rows <- strsplit(config_value(config, "header_rows", as.character(header_row)), ",", fixed = TRUE)[[1]]
  header_rows <- suppressWarnings(as.numeric(header_rows))
  if (!is.null(manual_header_row_error(header_rows, header_row)) || max(header_rows) != header_row) {
    header_rows <- header_row
  }
  header_rows <- as.integer(header_rows)
  confidence <- parse_number(config_value(config, "detection_confidence", NA_character_))
  sheet <- config_value(config, "sheet", NA_character_)

  list(
    sheet = if (!is.na(sheet)) sheet,
    header_rows = header_rows,
    header_row = header_row,
    data_start_row = header_row + 1L,
    metadata_rows = seq_len(header_rows[[1]] - 1L),
    method = config_value(config, "detection_method", "restored"),
    confidence = confidence,
    all_results = list()
  )
}

hydrate_file_info <- function(config) {
  list(
    name = config_value(config, "file_name", "concert_export.xlsx"),
    size = parse_number(config_value(config, "file_size_bytes", "0"), default = 0)
  )
}

tags_from_column_tag_sheet <- function(column_tags_df) {
  if (
    is.null(column_tags_df) ||
      nrow(column_tags_df) == 0 ||
      !all(c("Column", "Type") %in% names(column_tags_df))
  ) {
    return(list())
  }

  tag_df <- column_tags_df %>%
    dplyr::filter(!is.na(Column), !is.na(Type), Column != "", Type != "")

  tag_values <- as.list(as.character(tag_df$Type))
  stats::setNames(tag_values, as.character(tag_df$Column))
}

restore_resolution_state <- function(curated_data, session_state) {
  warnings <- character(0)
  if (is.null(curated_data)) {
    return(list(resolution_state = NULL, warnings = warnings))
  }

  resolution_state <- tibble::as_tibble(curated_data)
  row_state <- session_state_rows(session_state)

  if (nrow(row_state) > 0) {
    row_state <- row_state[order(row_state$row_index), , drop = FALSE]
    if (nrow(row_state) != nrow(resolution_state)) {
      warnings <- c(
        warnings,
        sprintf(
          "Session State row count (%d) does not match Curated Data row count (%d). Restored overlapping rows.",
          nrow(row_state),
          nrow(resolution_state)
        )
      )
    }

    n_restore <- min(nrow(row_state), nrow(resolution_state))
    state_cols <- setdiff(
      names(row_state),
      c("record_type", "row_index", "key", "value")
    )

    for (col in state_cols) {
      if (!col %in% names(resolution_state)) {
        resolution_state[[col]] <- default_state_column(col, nrow(resolution_state))
      }

      values <- row_state[[col]][seq_len(n_restore)]
      if (col %in% c(".pinned", ".manual_entry")) {
        values <- coerce_logical(values)
      } else {
        values <- as.character(values)
        values[is.na(values) | values == "NA"] <- NA_character_
      }

      resolution_state[[col]][seq_len(n_restore)] <- values
    }
  }

  list(
    resolution_state = init_resolution_state(resolution_state),
    warnings = warnings
  )
}

# A replay baseline whose review-decision columns are reset to their empty
# defaults. Diffing the imported curated state against it makes every review
# correction (consensus DTXSID, flags, pins, manual entries) an explicit
# override, so replay reproduces them against a fresh curation of the raw file.
# ponytail: covers review-column corrections (the reported case); prior edits
# to tagged input columns on a baseline-less resume are not recovered because
# their raw-derived origin isn't known here. Add if that case surfaces.
empty_review_baseline <- function(resolution_state) {
  baseline <- init_resolution_state(resolution_state)
  n <- nrow(baseline)
  for (col in intersect(review_override_columns(), names(baseline))) {
    baseline[[col]] <- empty_review_override_column(col, n)
  }
  baseline
}

# Rebuild the automated replay baseline by patching exported baseline_cell
# records onto the restored curated state. Workbooks with no baseline metadata
# (older exports, or ones where the automated baseline could not be captured)
# fall back to a review-emptied baseline so regenerated replay scripts still
# reproduce every correction against the raw file.
restore_script_baseline <- function(config, session_state, resolution_state) {
  if (is.null(resolution_state)) {
    return(list(state = NULL, warnings = character(0)))
  }

  baseline_cells <- config_value(config, "baseline_cells")
  if (is.null(baseline_cells)) {
    return(list(
      state = empty_review_baseline(resolution_state),
      warnings = paste(
        "This workbook carries no replay baseline.",
        "Treating all Review Results corrections as overrides so regenerated",
        "replay scripts reproduce them against the raw file."
      )
    ))
  }

  baseline <- resolution_state
  cells <- baseline_cell_rows(session_state)
  if (nrow(cells) == 0) {
    return(list(state = baseline, warnings = character(0)))
  }

  dropped <- character(0)
  for (col in unique(cells$key)) {
    if (!col %in% names(baseline)) {
      dropped <- c(dropped, col)
      next
    }
    col_cells <- cells[cells$key == col, , drop = FALSE]
    in_bounds <- col_cells$row_index >= 1L & col_cells$row_index <= nrow(baseline)
    col_cells <- col_cells[in_bounds, , drop = FALSE]

    values <- baseline[[col]]
    values[col_cells$row_index] <- coerce_baseline_values(col_cells$value, values)
    baseline[[col]] <- values
  }

  warnings <- character(0)
  if (length(dropped) > 0) {
    warnings <- sprintf(
      "Baseline records reference columns missing from Curated Data and were skipped: %s.",
      paste(dropped, collapse = ", ")
    )
  }

  list(state = baseline, warnings = warnings)
}

baseline_cell_rows <- function(session_state) {
  if (
    is.null(session_state) ||
      nrow(session_state) == 0 ||
      !all(c("record_type", "row_index", "key", "value") %in% names(session_state))
  ) {
    return(tibble::tibble(row_index = integer(), key = character(), value = character()))
  }

  cells <- session_state %>%
    dplyr::filter(record_type == "baseline_cell", !is.na(key))
  tibble::tibble(
    row_index = suppressWarnings(as.integer(as.numeric(cells$row_index))),
    key = as.character(cells$key),
    value = as.character(cells$value)
  ) %>%
    dplyr::filter(!is.na(row_index))
}

coerce_baseline_values <- function(values, target_column) {
  if (is.logical(target_column)) {
    return(coerce_logical(values))
  }
  if (is.integer(target_column)) {
    return(suppressWarnings(as.integer(as.numeric(values))))
  }
  if (is.numeric(target_column)) {
    return(suppressWarnings(as.numeric(values)))
  }
  values <- as.character(values)
  values[!is.na(values) & values == "NA"] <- NA_character_
  values
}

session_state_rows <- function(session_state) {
  if (
    is.null(session_state) ||
      nrow(session_state) == 0 ||
      !"record_type" %in% names(session_state)
  ) {
    return(tibble::tibble())
  }

  rows <- session_state %>%
    dplyr::filter(record_type == "row_state")

  if (!"row_index" %in% names(rows)) {
    rows$row_index <- seq_len(nrow(rows))
  }

  rows$row_index <- parse_integer_vector(rows$row_index)
  rows
}

parse_integer_vector <- function(value) {
  parsed <- suppressWarnings(as.integer(as.numeric(value)))
  parsed[is.na(parsed)] <- seq_along(parsed)[is.na(parsed)]
  parsed
}

default_state_column <- function(col, n) {
  if (col %in% c(".pinned", ".manual_entry")) {
    return(rep(FALSE, n))
  }

  rep(NA_character_, n)
}

coerce_logical <- function(value) {
  if (is.logical(value)) {
    result <- value
  } else {
    normalized <- tolower(trimws(as.character(value)))
    result <- normalized %in% c("true", "t", "1", "yes")
    result[is.na(value) | normalized %in% c("", "na", "nan")] <- FALSE
  }

  result[is.na(result)] <- FALSE
  result
}

parse_session_consensus_summary <- function(session_state) {
  if (
    is.null(session_state) ||
      nrow(session_state) == 0 ||
      !all(c("record_type", "key", "value") %in% names(session_state))
  ) {
    return(list())
  }

  rows <- session_state %>%
    dplyr::filter(record_type == "consensus_summary", !is.na(key), key != "")

  if (nrow(rows) == 0) {
    return(list())
  }

  values <- lapply(rows$value, parse_summary_scalar)
  stats::setNames(values, as.character(rows$key))
}

parse_summary_scalar <- function(value) {
  value <- as.character(value)
  numeric_value <- suppressWarnings(as.numeric(value))
  if (!is.na(numeric_value)) {
    return(numeric_value)
  }
  value
}

hydrate_dedup_preview <- function(raw_data, chemical_tags) {
  if (is.null(raw_data) || length(chemical_tags) == 0 || nrow(raw_data) > 10000) {
    return(NULL)
  }

  tryCatch(
    get_dedup_preview(raw_data, chemical_tags),
    error = function(e) NULL
  )
}

hydrate_harmonize_results <- function(harmonization_audit, input_data) {
  if (is.null(harmonization_audit) || nrow(harmonization_audit) == 0) {
    return(NULL)
  }

  audit <- harmonization_audit
  n <- nrow(audit)
  col_or <- function(col, default) {
    if (col %in% names(audit)) audit[[col]] else rep(default, n)
  }

  parsed <- tibble::tibble(
    orig_row_id = col_or("orig_row_id", seq_len(n)),
    raw_value = col_or("orig_result", NA_character_),
    numeric_value = col_or("numeric_value", NA_real_),
    value_flag = col_or("parse_flag", "")
  )

  harmonized <- tibble::tibble(
    orig_row_id = col_or("orig_row_id", seq_len(n)),
    orig_unit = col_or("orig_unit", NA_character_),
    harmonized_value = col_or("harmonized_value", NA_real_),
    harmonized_unit = col_or("harmonized_unit", NA_character_),
    conversion_factor = col_or("conversion_factor", NA_real_),
    unit_flag = col_or("unit_flag", "")
  )

  list(
    parsed = parsed,
    harmonized = harmonized,
    input_data = input_data %||% tibble::tibble()
  )
}

#' Merge Reference Lists
#'
#' Merges imported reference lists with existing lists, giving priority
#' to imported entries on term conflicts (imported wins).
#'
#' @param existing_lists List with $functional_categories, $stop_words,
#'   $block_patterns, and optionally $strip_terms
#' @param imported_ref_df Combined reference list data frame with type column
#'
#' @return Updated list with merged reference lists
#' @export
merge_reference_lists <- function(existing_lists, imported_ref_df) {
  if (
    is.null(imported_ref_df) ||
      nrow(imported_ref_df) == 0 ||
      !"type" %in% names(imported_ref_df)
  ) {
    imported_ref_df <- tibble::tibble(
      type = character(),
      term = character(),
      source = character(),
      active = logical()
    )
  }

  merge_type <- function(existing_tibble, imported_subset, type) {
    if (is.null(existing_tibble)) {
      existing_tibble <- empty_reference_list_tbl()
    }

    imported_subset <- imported_subset %>%
      dplyr::mutate(
        source = "imported",
        active = if ("active" %in% names(imported_subset)) as.logical(active) else TRUE
      )

    imported_subset <- normalize_reference_list_tbl(imported_subset, type)
    existing_tibble <- normalize_reference_list_tbl(existing_tibble, type)

    dplyr::bind_rows(
      imported_subset,
      existing_tibble
    ) %>%
      dplyr::distinct(term, .keep_all = TRUE)
  }

  existing_lists$functional_categories <- merge_type(
    existing_lists$functional_categories,
    imported_ref_df %>% dplyr::filter(type == "functional_category") %>% dplyr::select(-type),
    "functional_categories"
  )
  existing_lists$stop_words <- merge_type(
    existing_lists$stop_words,
    imported_ref_df %>% dplyr::filter(type == "stop_word") %>% dplyr::select(-type),
    "stop_words"
  )
  existing_lists$block_patterns <- merge_type(
    existing_lists$block_patterns,
    imported_ref_df %>% dplyr::filter(type == "block_pattern") %>% dplyr::select(-type),
    "block_patterns"
  )
  existing_lists$strip_terms <- merge_type(
    existing_lists$strip_terms,
    imported_ref_df %>% dplyr::filter(type == "strip_term") %>% dplyr::select(-type),
    "strip_terms"
  )

  existing_lists
}


restore_session_inputs <- function(sheet) {
  if (is.null(sheet) || !NROW(sheet)) {
    return(list())
  }
  required <- c("record_type", "row_index", "key", "value")
  if (!all(required %in% names(sheet))) {
    return(list())
  }
  rows <- sheet[!is.na(sheet$record_type) & sheet$record_type == "portable_input_v1", required, drop = FALSE]
  if (!nrow(rows)) {
    return(list())
  }
  allowed <- c(
    "review_decision_evidence",
    "identity_decisions",
    "candidate_validation",
    "toxval_identity_mode",
    "cleaning_steps"
  )
  if (anyNA(rows$key) || !all(rows$key %in% allowed)) {
    stop("Unsupported portable session input.", call. = FALSE)
  }
  keys <- allowed[allowed %in% rows$key]
  result <- lapply(keys, function(key) {
    parts <- rows[rows$key == key, , drop = FALSE]
    parts <- parts[order(parts$row_index), , drop = FALSE]
    if (
      anyNA(parts$row_index) ||
        !identical(as.numeric(parts$row_index), as.numeric(seq_len(nrow(parts)))) ||
        anyNA(parts$value)
    ) {
      stop("Missing or duplicate portable input chunks; restore an intact workbook.", call. = FALSE)
    }
    value <- jsonlite::unserializeJSON(paste0(parts$value, collapse = ""))
    if (key == "review_decision_evidence") {
      validate_review_evidence(value)
    }
    if (key == "cleaning_steps") {
      validate_portable_cleaning_steps(value)
    }
    if (
      key == "toxval_identity_mode" &&
        (!is.character(value) || length(value) != 1L || is.na(value) || !value %in% c("lookup", "accepted"))
    ) {
      stop("Unsupported portable ToxVal identity mode.", call. = FALSE)
    }
    value
  })
  stats::setNames(result, keys)
}

# Spreadsheet round trips lose integer and all-NA character types.
restore_method_results <- function(method_audit) {
  if (is.null(method_audit) || nrow(method_audit) == 0L) {
    return(NULL)
  }
  out <- tibble::as_tibble(method_audit)
  for (col in setdiff(names(out), c("orig_row_id", "component_order"))) {
    out[[col]] <- as.character(out[[col]])
  }
  out$orig_row_id <- as.integer(out$orig_row_id)
  out$component_order <- as.integer(out$component_order)
  out
}
