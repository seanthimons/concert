# Export Helper Functions for CONCERT Multi-Sheet Excel Export
#
# This module provides functions to build multi-sheet Excel exports from CONCERT
# pipeline state and validate Excel file size limits.

#' Build Export Sheets
#'
#' Converts CONCERT pipeline state into a named list of data frames ready
#' for Excel export via writexl::write_xlsx().
#'
#' @param raw Original uploaded data frame
#' @param resolution_state Curated data with consensus_dtxsid, consensus_status
#' @param consensus_summary List with n_agree, n_disagree, etc.
#' @param cleaning_audit Data frame with audit trail (may be NULL)
#' @param reference_lists List with $functional_categories, $stop_words,
#'   $block_patterns, and $strip_terms
#' @param column_tags Named list of all applied column tags.
#' @param detection List with $method, $confidence
#' @param file_info List with $name, $size
#' @param enrichment_cache Enrichment cache data frame (may be NULL)
#' @param detected_data Data frame after header detection/extraction. When
#'   provided, this is written to Raw Data instead of the headerless ingest
#'   snapshot.
#' @param cleaned_data Data frame produced by the Clean Data workflow (may be
#'   NULL). When provided, a Cleaned Data sheet is included.
#' @param toxval_output Tibble with 56 ToxVal columns from map_to_toxval_schema(),
#'   or NULL (default). When NULL, the ToxVal Output sheet contains a
#'   placeholder note row.
#' @param harmonize_audit Tibble with numeric measurement harmonization audit rows,
#'   or NULL (default). When provided, an additional Harmonization Audit sheet is
#'   appended.
#' @param site_manifest Optional curated site/location manifest from Dataset
#'   Context. When provided and non-empty, a Site Manifest sheet is included.
#' @param site_alias_map Optional Dataset Context raw-label alias map. When
#'   provided and non-empty, a Site Alias Map sheet is included and the Site
#'   Manifest is rebuilt from these mappings.
#' @param script_baseline_state Optional automated resolution state captured
#'   before Review Results edits. When provided, cells that differ from
#'   `resolution_state` are persisted as `baseline_cell` records in Session
#'   State so re-imported sessions can regenerate replay review overrides.
#' @param media_map Effective media map, including user overrides.
#' @param media_results Row-level media identity, routing and original-value audit.
#' @param method_results Long analytical-method audit from [harmonize_methodology()].
#' @param ignored_identifier_cols Deliberately unused identifier metadata columns.
#'
#' @return Named list of data frames with sheet names as keys
#' @details
#' The Curated Data sheet marks `needs_review = TRUE` for error/unresolvable
#' identities, pending `FOLLOW-UP` flags, incoming `needs_review = TRUE` values,
#' and unreviewed WQX-only candidates, including exact, alias, and fuzzy matches.
#' To complete WQX identity review, use [set_row_flag()] with `"VERIFIED"`
#' (or `row_flags` in [stage_review()]), or explicitly accept a WQX identity in
#' Review Results, which records `consensus_source = "manual_wqx"`. These
#' outcomes resolve the WQX requirement, but do not clear a separate incoming
#' review requirement, pending `FOLLOW-UP`, or error/unresolvable status.
#' `BAD` alone does not create or clear a review requirement.
#' @param review_decision_evidence Portable immutable decision evidence.
#' @param identity_decisions Explicit structured source-identity decisions.
#' @param candidate_validation Structured candidate-validation outcomes.
#' @param review_reconciliation Optional reconciliation report.
#' @param candidate_review Optional candidate-validation report.
#' @param source_identifier_evidence Optional source-ID evidence report.
#' @param identifier_diagnostics Optional unused/source-ID diagnostics.
#' @param toxval_identity_mode Portable ToxVal identity policy, lookup or accepted.
#' @param cleaning_steps Optional applied named logical cleaning-step mask.
#' @export
build_export_sheets <- function(
  raw,
  resolution_state,
  consensus_summary,
  cleaning_audit,
  reference_lists,
  column_tags,
  detection,
  file_info,
  enrichment_cache = NULL,
  detected_data = NULL,
  cleaned_data = NULL,
  toxval_output = NULL,
  harmonize_audit = NULL,
  site_manifest = NULL,
  site_alias_map = NULL,
  script_baseline_state = NULL,
  media_map = NULL,
  media_results = NULL,
  method_results = NULL,
  ignored_identifier_cols = character(),
  review_decision_evidence = NULL,
  identity_decisions = NULL,
  candidate_validation = NULL,
  review_reconciliation = NULL,
  candidate_review = NULL,
  source_identifier_evidence = NULL,
  identifier_diagnostics = NULL,
  toxval_identity_mode = c("lookup", "accepted"),
  cleaning_steps = NULL
) {
  toxval_identity_mode <- match.arg(toxval_identity_mode)
  if (!is.null(cleaning_steps)) {
    validate_portable_cleaning_steps(cleaning_steps)
  }
  # Sheet 1: Raw Data (detected table with user-facing column names)
  raw_data_sheet <- detected_data %||% raw

  # Sheet 2: Curated Data with public row_flag and computed needs_review flag
  resolution_state <- init_resolution_state(resolution_state)
  wqx_reviewed <- reviewed_wqx_rows(resolution_state)
  incoming_review <- (resolution_state[["needs_review"]] %||% rep(FALSE, nrow(resolution_state))) %in% TRUE
  curated_data_sheet <- resolution_state %>%
    dplyr::mutate(
      needs_review = consensus_status %in%
        c("error", "unresolvable") |
        row_flag %in% "FOLLOW-UP" |
        incoming_review |
        verified_unresolved_rows(resolution_state) |
        (consensus_status %in% "wqx" & !wqx_reviewed)
    ) %>%
    # Note: similarity_score, .resolution_method, .resolution_reason flow through automatically.
    # .pinned, .manual_entry, .suggested_column are internal state -- excluded from export.
    dplyr::select(-tidyselect::any_of(c(".pinned", ".manual_entry", ".suggested_column")))

  acceptance <- identity_review_state(resolution_state)
  curated_data_sheet[names(acceptance)] <- acceptance

  # Add enrichment columns (consensus_casrn, consensus_formula, consensus_mw)
  if (!is.null(enrichment_cache) && nrow(enrichment_cache) > 0) {
    enrich_lookup <- enrichment_cache[, c("dtxsid", "casrn", "molecular_formula", "molecular_weight")]
    enrich_lookup <- enrich_lookup[!duplicated(enrich_lookup$dtxsid), ]
    names(enrich_lookup) <- c("consensus_dtxsid", "consensus_casrn", "consensus_formula", "consensus_mw")
    curated_data_sheet <- curated_data_sheet %>%
      dplyr::left_join(enrich_lookup, by = "consensus_dtxsid")
  } else {
    curated_data_sheet$consensus_casrn <- NA_character_
    curated_data_sheet$consensus_formula <- NA_character_
    curated_data_sheet$consensus_mw <- NA_real_
  }

  curated_data_sheet <- curated_data_sheet %>%
    dplyr::relocate(
      tidyselect::any_of(c(".resolution_method", ".resolution_reason", "row_flag", "row_flag_reason", "review_note")),
      .after = tidyselect::any_of("consensus_source")
    )

  curated_data_sheet <- curated_data_sheet %>%
    dplyr::relocate(needs_review, .after = tidyselect::last_col())

  # Sheet 3: Summary statistics
  summary_sheet <- tibble::tibble(
    Metric = c(
      "Total Rows",
      "Consensus - Agree",
      "Consensus - Disagree",
      "Consensus - Agree (Caveat)",
      "Consensus - Single Source",
      "Consensus - Manual",
      "Consensus - Error",
      "Consensus - Unresolvable",
      "Consensus - Auto-Resolved",
      "Consensus - Suggested",
      "Match Rate (%)"
    ),
    Value = c(
      nrow(resolution_state),
      consensus_summary_value(consensus_summary, "n_agree"),
      consensus_summary_value(consensus_summary, "n_disagree"),
      consensus_summary_value(consensus_summary, "n_agree_caveat"),
      consensus_summary_value(consensus_summary, "n_single"),
      consensus_summary_value(consensus_summary, "n_manual"),
      consensus_summary_value(consensus_summary, "n_error"),
      consensus_summary_value(consensus_summary, "n_unresolvable"),
      sum(resolution_state$consensus_status == "auto_resolved", na.rm = TRUE),
      sum(resolution_state$consensus_status == "suggested", na.rm = TRUE),
      if (nrow(resolution_state) > 0) {
        round((sum(!is.na(resolution_state$consensus_dtxsid)) / nrow(resolution_state)) * 100, 1)
      } else {
        0
      }
    )
  )

  # Sheet 4: Cleaning Audit (may be NULL)
  cleaning_audit_sheet <- cleaning_audit %||%
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )

  # Sheet 5: Reference Lists (combined with type column)
  functional_categories <- normalize_reference_list_tbl(
    reference_lists$functional_categories,
    "functional_categories"
  )
  stop_words <- normalize_reference_list_tbl(reference_lists$stop_words, "stop_words")
  block_patterns <- normalize_reference_list_tbl(reference_lists$block_patterns, "block_patterns")
  strip_terms <- normalize_reference_list_tbl(reference_lists$strip_terms, "strip_terms")

  reference_lists_sheet <- dplyr::bind_rows(
    functional_categories %>% dplyr::mutate(type = "functional_category"),
    stop_words %>% dplyr::mutate(type = "stop_word"),
    block_patterns %>% dplyr::mutate(type = "block_pattern"),
    strip_terms %>% dplyr::mutate(type = "strip_term")
  ) %>%
    dplyr::select(type, term, pattern, match_mode, source, active, notes)

  # Sheet 6: Column Tags
  column_tags_sheet <- tibble::tibble(
    Column = names(column_tags),
    Type = unlist(column_tags)
  )

  # Sheet 7: Pipeline Config
  pipeline_steps <- if (!is.null(cleaning_audit) && nrow(cleaning_audit) > 0) {
    paste(unique(cleaning_audit$step), collapse = "; ")
  } else {
    "No cleaning steps recorded"
  }

  baseline_diff_rows <- build_baseline_diff_rows(script_baseline_state, resolution_state)

  config_sheet <- tibble::tibble(
    key = c(
      "concert_export",
      "app_version",
      "export_timestamp",
      "detection_method",
      "detection_confidence",
      "header_row",
      "file_name",
      "file_size_bytes",
      "pipeline_steps"
    ),
    value = c(
      "true",
      concert_export_version(),
      format(Sys.time(), "%Y-%m-%d %H:%M:%S UTC", tz = "UTC"),
      detection$method %||% "unknown",
      as.character(detection$confidence %||% "N/A"),
      as.character(detection$header_row %||% NA_integer_),
      file_info$name %||% "unknown",
      as.character(file_info$size %||% 0),
      pipeline_steps
    )
  )

  if (!is.null(detection$sheet)) {
    config_sheet <- dplyr::bind_rows(config_sheet, tibble::tibble(key = "sheet", value = detection$sheet))
  }
  if (length(detection$header_rows) > 1) {
    config_sheet <- dplyr::bind_rows(
      config_sheet,
      tibble::tibble(key = "header_rows", value = paste(detection$header_rows, collapse = ","))
    )
  }
  if (!is.null(baseline_diff_rows)) {
    config_sheet <- dplyr::bind_rows(
      config_sheet,
      tibble::tibble(key = "baseline_cells", value = as.character(nrow(baseline_diff_rows)))
    )
  }
  config_sheet <- dplyr::bind_rows(
    config_sheet,
    tibble::tibble(
      key = "ignored_identifier_cols",
      value = as.character(jsonlite::toJSON(ignored_identifier_cols, auto_unbox = FALSE))
    )
  )

  # Sheet 8: Session State (internal review state + serialized summary)
  session_state_sheet <- build_session_state_sheet(
    resolution_state,
    consensus_summary,
    baseline_diff_rows,
    portable_inputs = list(
      review_decision_evidence = review_decision_evidence,
      identity_decisions = identity_decisions,
      candidate_validation = candidate_validation,
      toxval_identity_mode = toxval_identity_mode,
      cleaning_steps = cleaning_steps
    )
  )

  # Sheet 9: ToxVal Output (always present per D-09)
  toxval_output_sheet <- if (!is.null(toxval_output) && nrow(toxval_output) > 0) {
    toxval_output
  } else {
    # D-10: placeholder note row when harmonization has not run
    tibble::tibble(
      note = "Harmonization not run -- run harmonization to populate this sheet"
    )
  }

  site_alias_map_sheet <- build_site_alias_map(site_context_alias_source(site_alias_map, site_manifest))
  site_manifest_input <- if (nrow(site_alias_map_sheet) > 0L) site_alias_map_sheet else site_manifest
  site_manifest_sheet <- build_site_manifest(site_manifest_input)

  sheets <- list(
    "Raw Data" = raw_data_sheet
  )

  if (!is.null(cleaned_data)) {
    sheets[["Cleaned Data"]] <- cleaned_data
  }

  sheets <- c(
    sheets,
    list(
      "Curated Data" = curated_data_sheet,
      "Accepted Identities" = accepted_identity_view(resolution_state),
      "Summary" = summary_sheet,
      "Cleaning Audit" = cleaning_audit_sheet,
      "Reference Lists" = reference_lists_sheet,
      "Column Tags" = column_tags_sheet,
      "Pipeline Config" = config_sheet,
      "Session State" = session_state_sheet,
      "ToxVal Output" = toxval_output_sheet
    )
  )

  if (nrow(site_manifest_sheet) > 0) {
    sheets[["Site Manifest"]] <- site_manifest_sheet
  }
  if (nrow(site_alias_map_sheet) > 0) {
    sheets[["Site Alias Map"]] <- site_alias_map_sheet
  }

  if (!is.null(harmonize_audit)) {
    sheets[["Harmonization Audit"]] <- harmonize_audit
  }

  reports <- list(
    "Review Reconciliation" = review_reconciliation,
    "Candidate Review" = candidate_review,
    "Source ID Evidence" = source_identifier_evidence,
    "Identifier Diagnostics" = identifier_diagnostics
  )
  for (name in names(reports)) {
    if (!is.null(reports[[name]])) sheets[[name]] <- reports[[name]]
  }

  media_map <- media_map %||% reference_lists$media_map
  if (!is.null(media_map)) {
    snapshot <- build_media_map_snapshot(media_map)
    fields <- setdiff(names(snapshot), "overrides")
    sheets[["Media Snapshot"]] <- tibble::tibble(key = fields, value = unlist(snapshot[fields], use.names = FALSE))
    sheets[["Media Overrides"]] <- tibble::tibble(
      term = snapshot$overrides$term,
      row_json = vapply(
        seq_len(nrow(snapshot$overrides)),
        function(i) {
          jsonlite::serializeJSON(snapshot$overrides[i, ], digits = NA)
        },
        character(1)
      )
    )
  }
  if (!is.null(media_results)) {
    sheets[["Media Audit"]] <- media_results
    # Typed records preserve empty strings, missing values and original whitespace.
    sheets[["Media Audit"]]$row_json <- vapply(
      seq_len(nrow(media_results)),
      function(i) {
        jsonlite::serializeJSON(media_results[i, ], digits = NA)
      },
      character(1)
    )
  }
  if (!is.null(method_results)) {
    sheets[["Method Audit"]] <- method_results
  }

  sheets
}

#' Write Curation Output in a Requested Format
#'
#' Single dispatch point for writing CONCERT export output. Keeps the
#' "format -> writer + what content" decision in one place so the Shiny app
#' and the headless pipeline cannot drift.
#'
#' @param path Destination file path.
#' @param format One of "xlsx", "csv", or "parquet". "xlsx" writes the full
#'   multi-sheet workbook and requires `sheets`. "csv"/"parquet" write the flat
#'   ToxVal table and require `toxval_tibble`.
#' @param sheets Named list of data frames from [build_export_sheets()]. Used
#'   only when `format = "xlsx"`.
#' @param toxval_tibble Flat 56-column ToxVal tibble from
#'   [map_to_toxval_schema()]. Used only when `format` is "csv" or "parquet".
#'
#' @return The `path`, invisibly.
#' @export
write_curation_output <- function(path, format = c("xlsx", "csv", "parquet"), sheets = NULL, toxval_tibble = NULL) {
  format <- match.arg(format)
  switch(
    format,
    xlsx = {
      # Stage beside the destination and rename only a workbook that reads back, so a failed write
      # leaves any existing workbook untouched.
      staged <- tempfile("concert-", tmpdir = dirname(path), fileext = ".xlsx")
      on.exit(unlink(staged), add = TRUE)
      writer <- getOption("concert.xlsx_writer", writexl::write_xlsx)
      writer(sheets, staged)
      check_xlsx_readable(staged, path)
      if (!file.rename(staged, path)) stop(sprintf("Could not move the written workbook to %s.", path), call. = FALSE)
    },
    csv = readr::write_csv(toxval_tibble, path),
    parquet = arrow::write_parquet(toxval_tibble, path)
  )
  invisible(path)
}

# writexl stages the workbook in tempdir() and reports success even when that disk is full,
# leaving a file whose parts are empty.
# ponytail: checks the sheet list and for empty parts; a sheet cut short mid-file passes. Parse the
# sheet XML here if that is ever seen.
check_xlsx_readable <- function(path, label = path) {
  problem <- tryCatch(
    {
      readxl::excel_sheets(path)
      empty <- utils::unzip(path, list = TRUE)
      empty <- empty$Name[empty$Length == 0]
      if (length(empty)) sprintf("empty parts: %s", paste(empty, collapse = ", "))
    },
    error = conditionMessage
  )
  if (!is.null(problem)) {
    stop(
      sprintf(
        "Workbook %s could not be written in a readable form (%s). Check free space in tempdir() (%s) and rerun.",
        label,
        problem,
        tempdir()
      ),
      call. = FALSE
    )
  }
  invisible(path)
}

concert_export_version <- function() {
  tryCatch(
    as.character(utils::packageVersion("concert")),
    error = function(e) {
      version <- utils::packageDescription("concert", fields = "Version")
      if (is.na(version)) "unknown" else as.character(version)
    }
  )
}

consensus_summary_value <- function(consensus_summary, key, default = 0) {
  if (is.null(consensus_summary)) {
    return(default)
  }

  value <- consensus_summary[[key]]
  if (is.null(value) || length(value) == 0 || is.na(value[1])) {
    return(default)
  }

  suppressWarnings(as.numeric(value[1]))
}

# Cells where the automated baseline differs from the final curated state, as
# long-format records. Restoring these onto a re-imported curated state
# reconstructs the replay baseline exactly for every column the review UI can
# edit, without duplicating the full dataset in the export.
build_baseline_diff_rows <- function(script_baseline_state, resolution_state) {
  # Transparency log: when no automated baseline can be persisted, the exported
  # workbook carries no baseline_cells and a future resume falls back to
  # reconstructing corrections from the finished state (still full-fidelity, but
  # over-specified). Log the reason to the console rather than failing silently.
  if (is.null(script_baseline_state)) {
    message(
      "[replay] No automated baseline captured; workbook exported without replay ",
      "baseline_cells. Replay from this workbook will reconstruct review ",
      "corrections from the finished state."
    )
    return(NULL)
  }
  if (nrow(script_baseline_state) != nrow(resolution_state)) {
    message(sprintf(
      paste0(
        "[replay] Baseline row count (%d) does not match curated row count (%d); ",
        "workbook exported without replay baseline_cells. Replay will reconstruct ",
        "review corrections from the finished state."
      ),
      nrow(script_baseline_state),
      nrow(resolution_state)
    ))
    return(NULL)
  }

  baseline <- init_resolution_state(script_baseline_state)

  all_row_indices <- integer()
  all_columns <- character()
  all_values <- character()
  for (col in names(resolution_state)) {
    changed_idx <- which(changed_cell_mask(baseline, resolution_state, col))
    if (length(changed_idx) == 0) {
      next
    }
    baseline_values <- if (col %in% names(baseline)) {
      as.character(baseline[[col]][changed_idx])
    } else {
      rep(NA_character_, length(changed_idx))
    }
    all_row_indices <- c(all_row_indices, changed_idx)
    all_columns <- c(all_columns, rep(col, length(changed_idx)))
    all_values <- c(all_values, baseline_values)
  }

  tibble::tibble(
    record_type = rep("baseline_cell", length(all_row_indices)),
    row_index = all_row_indices,
    key = all_columns,
    value = all_values
  )
}

build_session_state_sheet <- function(
  resolution_state,
  consensus_summary,
  baseline_diff_rows = NULL,
  portable_inputs = list()
) {
  state_cols <- c(
    ".pinned",
    ".manual_entry",
    ".suggested_column",
    ".resolution_method",
    ".resolution_reason",
    "row_flag",
    "row_flag_reason",
    "manual_preferredName",
    "wqx_override_name"
  )

  row_state <- tibble::tibble(
    record_type = rep("row_state", nrow(resolution_state)),
    row_index = seq_len(nrow(resolution_state)),
    key = rep(NA_character_, nrow(resolution_state)),
    value = rep(NA_character_, nrow(resolution_state))
  )

  for (col in state_cols) {
    if (col %in% names(resolution_state)) {
      row_state[[col]] <- resolution_state[[col]]
    } else if (col %in% c(".pinned", ".manual_entry")) {
      row_state[[col]] <- rep(FALSE, nrow(resolution_state))
    } else {
      row_state[[col]] <- rep(NA_character_, nrow(resolution_state))
    }
  }

  summary_keys <- unique(c(
    "n_agree",
    "n_disagree",
    "n_agree_caveat",
    "n_single",
    "n_manual",
    "n_error",
    "n_unresolvable",
    "n_wqx",
    "n_auto_resolved",
    "n_suggested",
    names(consensus_summary)
  ))

  summary_rows <- tibble::tibble(
    record_type = rep("consensus_summary", length(summary_keys)),
    row_index = rep(NA_integer_, length(summary_keys)),
    key = summary_keys,
    value = as.character(vapply(
      summary_keys,
      function(key) consensus_summary_value(consensus_summary, key),
      numeric(1)
    ))
  )

  for (col in state_cols) {
    if (col %in% c(".pinned", ".manual_entry")) {
      summary_rows[[col]] <- rep(NA, nrow(summary_rows))
    } else {
      summary_rows[[col]] <- rep(NA_character_, nrow(summary_rows))
    }
  }

  sheet <- dplyr::bind_rows(row_state, summary_rows)
  if (!is.null(baseline_diff_rows) && nrow(baseline_diff_rows) > 0) {
    sheet <- dplyr::bind_rows(sheet, baseline_diff_rows)
  }
  if (length(portable_inputs)) {
    sheet <- dplyr::bind_rows(sheet, serialize_session_inputs(portable_inputs))
  }
  sheet
}

serialize_session_inputs <- function(inputs, chunk_size = 30000L) {
  rows <- lapply(names(inputs), function(key) {
    value <- inputs[[key]]
    if (is.null(value)) {
      return(NULL)
    }
    if (key == "review_decision_evidence") {
      validate_review_evidence(value)
    }
    if (key == "cleaning_steps") {
      validate_portable_cleaning_steps(value)
    }
    payload <- as.character(jsonlite::serializeJSON(value, digits = 17))
    starts <- seq.int(1L, nchar(payload), by = chunk_size)
    tibble::tibble(
      record_type = "portable_input_v1",
      row_index = seq_along(starts),
      key = key,
      value = substring(payload, starts, pmin(starts + chunk_size - 1L, nchar(payload)))
    )
  })
  dplyr::bind_rows(rows)
}

validate_portable_cleaning_steps <- function(mask) {
  allowed <- names(default_cleaning_step_mask())
  if (
    !is.list(mask) ||
      !length(mask) ||
      is.null(names(mask)) ||
      anyNA(names(mask)) ||
      !all(nzchar(names(mask))) ||
      anyDuplicated(names(mask)) ||
      !all(names(mask) %in% allowed) ||
      !all(vapply(mask, function(x) is.logical(x) && length(x) == 1L && !is.na(x), logical(1)))
  ) {
    stop("Unsupported portable cleaning steps: expected named logical cleaning switches.", call. = FALSE)
  }
  invisible(mask)
}

#' Validate Excel Size Limits
#'
#' Checks if a data frame exceeds Excel's row or column limits.
#' Throws an informative error if limits are exceeded.
#'
#' @param df Data frame to validate
#' @param sheet_name Name of the sheet (for error messages)
#'
#' @return invisible(TRUE) on success
#' @export
validate_excel_size <- function(df, sheet_name) {
  max_rows <- 1048576
  max_cols <- 16384

  n_rows <- nrow(df)
  n_cols <- ncol(df)

  if (n_rows >= max_rows) {
    stop(
      sprintf(
        "Sheet '%s' exceeds Excel row limit:\n  Rows: %s (limit: %s)",
        sheet_name,
        format(n_rows, big.mark = ","),
        format(max_rows, big.mark = ",")
      ),
      call. = FALSE
    )
  }

  if (n_cols >= max_cols) {
    stop(
      sprintf(
        "Sheet '%s' exceeds Excel column limit:\n  Columns: %s (limit: %s)",
        sheet_name,
        format(n_cols, big.mark = ","),
        format(max_cols, big.mark = ",")
      ),
      call. = FALSE
    )
  }

  invisible(TRUE)
}
