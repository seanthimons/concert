# cleaning_pipeline.R
# Pure R functions for text cleaning with audit trail tracking
#
# Core functions:
# - Unicode cleaning: Uses clean_unicode for chemistry-specific mappings
# - clean_text_field: Strip leading/trailing whitespace and punctuation artifacts
# - build_audit_trail: Compare two dataframes and record changes
# - run_cleaning_pipeline: Orchestrate cleaning steps with audit trail

append_cleaning_flag <- function(existing, new_flag) {
  # Match a whole semicolon-delimited flag, including row-specific qualifiers.
  flags <- paste0(";", gsub("\\s*;\\s*", ";", existing), ";")
  present <- stringr::str_detect(flags, stringr::fixed(paste0(";", new_flag, ";")))
  dplyr::case_when(
    is.na(existing) | existing == "" ~ new_flag,
    present ~ existing,
    TRUE ~ paste0(existing, "; ", new_flag)
  )
}

# Stock-notation oxidation states (IUPAC Red Book IR-5.4.2.2): 0, -IV..-I, I..IX.
# +IX ([IrO4]+) is the highest known; X+ is never an oxidation state. Minus may be
# ASCII "-" or U+2212. Optional element prefix like "Cr III". Case-sensitive;
# ROMAN_NUMERAL_PATTERN_ANY_CASE also matches lowercase ("iii"), which is kept
# but flagged for QC since lowercase numerals are often list markers.
ROMAN_NUMERAL_PATTERN <- "^\\s*([A-Z][a-z]?\\s+)?(0|[-\u2212]?(I{1,3}|IV)|VI{0,3}|IX)\\s*$"
ROMAN_NUMERAL_PATTERN_ANY_CASE <- paste0("(?i)", ROMAN_NUMERAL_PATTERN)
ROMAN_CASE_QC_FLAG <- "WARN: non-uppercase oxidation state"

# Match whole tokens; prefix case and optional spaces affect recognition only.
# Element symbols remain case-sensitive. Counts support one or two digits.
IDENTITY_QUALIFIER_PATTERN <- paste0(
  "(?<![[:alnum:]_])(?:",
  "(?:(?i:ring|u)\\s*-\\s*)?",
  "(?:13\\s*C|14\\s*C|15\\s*N|17\\s*O|18\\s*O|2\\s*H|3\\s*H|34\\s*S|37\\s*Cl)",
  "(?:\\s*\\d{1,2})?|[Dd]\\s*\\d{1,2}",
  # Toxaphene codes and PCB/PBDE/PBB congener identifiers.
  "|(?<!-)(?i:(?:parlar|p)\\s*(?:no\\.?\\s*)?[#-]?\\s*\\d{1,3}[a-z]?",
  "|TMX\\s*-?\\s*\\d+|H[px]-Sed|B\\d{1,2}-\\d{2,4}|(?:Tox|T)\\s*\\d{1,2}",
  "|(?:PCB|BZ|CB|PBDE|BDE|PBB|IUPAC)\\s*(?:no\\.?\\s*)?[#-]?\\s*\\d{1,3})",
  ")(?![[:alnum:]_])"
)

LOCANT_PATTERN <- "(?<![[:alnum:]_,])\\d+(?:,\\d+)+\\s*-(?![[:alnum:]_])"
# Numeric comma lists are positional locants, never charge evidence.
CHARGE_PATTERN <- "(?<![[:alnum:]_])(?<!\\d,)(?:\\d\\s*[+-]|[+-]\\s*\\d)(?![[:alnum:]_])"
PCB_REPORTING_BASIS_PATTERN <- "(?<![[:alnum:]_])(?i:as\\s+PCB\\s*(?:no\\.?\\s*)?[#-]?\\s*\\d{1,3})(?![[:alnum:]_])"

TECHNICAL_QUALIFIER_PATTERN <- "(?i:\\btechnical(?:\\s+(?:mixture|grade))?\\b)(?=\\s*(?:[)\\]]|$))"
ISOMER_OR_GRADE_PATTERN <- paste0(
  "(?i:\\b(?:alpha|beta|gamma|delta|cis|trans|ortho|meta|para|isomers?)\\b)",
  "|(?:^|[(\\[])\\s*[EZRS]\\s*(?:[)\\]]|$)",
  "|",
  TECHNICAL_QUALIFIER_PATTERN
)

is_identity_qualifier <- function(content) {
  normalized <- stringr::str_replace_all(content, "\\s*,\\s*", ",")
  identity_content <- stringr::str_remove_all(normalized, PCB_REPORTING_BASIS_PATTERN)
  stringr::str_detect(identity_content, IDENTITY_QUALIFIER_PATTERN) |
    stringr::str_detect(content, ISOMER_OR_GRADE_PATTERN) |
    stringr::str_detect(normalized, "^\\d*[EZRS](?:,\\d*[EZRS])*$") |
    stringr::str_detect(normalized, LOCANT_PATTERN) |
    stringr::str_detect(normalized, CHARGE_PATTERN)
}

# Shared by enclosure, split and review checks. Keep scope in the source
# name so exact searches and review evidence use the same complete query.
CARBON_RANGE_PATTERN <- r"((?i)\bc\s*-?\s*\d{1,2}\s*(?:-|to)\s*(?:c\s*-?\s*)?\d{1,2}\b(?!\s*,\s*\d+\s*-[a-z]))"
RATIO_PATTERN <- r"(\b\d+(?:\s*:\s*\d+)+\b)"
FAMILY_PATTERN <- r"((?i)\b(?:compounds|oxides|salts|(?:and|or) (?:its |their )?(?:\w+ )?(?:derivatives|esters))\b)"
HYDRATE_PATTERN <- r"((?i)\b(?:anhydrous|(?:hemi|mono|di|tri|tetra|penta|hexa|hepta|octa|nona|deca|dodeca)?hydrate[ds]?)\b)"
SALT_SUFFIX <- paste(
  c(
    "hydrogen fumarate",
    "acid tartrate",
    "hydrochloride",
    "hydrobromide",
    "methanesulfonate",
    "sulphate",
    "sulfate",
    "embonate",
    "pamoate",
    "mesylate",
    "maleate",
    "lactate",
    "tartrate",
    "fumarate",
    "phosphate",
    "citrate",
    "acetate",
    "chloride",
    "bromide",
    "sodium",
    "potassium"
  ),
  collapse = "|"
)
HYDROHALIDE_PATTERN <- r"((?i)\b(?:di|tri)?hydro(?:chloride|bromide)\b)"
COUNTERION_PATTERN <- r"((?i)\b(?:di|tri|tetra)?(?:sodium|potassium|lithium|magnesium|calcium|ammonium)\b)"
SALT_PATTERN <- paste0("(?i)\\b(?:salt|", SALT_SUFFIX, ")\\b|", HYDROHALIDE_PATTERN)
# A counterion can be a form on its own. A complete alternate name
# containing it, such as (Hydrogen Chloride), is still an alias.
ENCLOSED_SALT <- paste0("(?i)^(?:", SALT_SUFFIX, ")$|\\bsalt\\b|", HYDROHALIDE_PATTERN)
FORM_PATTERN <- paste(c(HYDRATE_PATTERN, ENCLOSED_SALT, r"((?i)\bfree[- ](?:base|acid)\b)"), collapse = "|")
SCOPE_PATTERN <- paste(c(FAMILY_PATTERN, CARBON_RANGE_PATTERN, RATIO_PATTERN, FORM_PATTERN), collapse = "|")
REVIEW_SCOPE_PATTERN <- paste(SCOPE_PATTERN, SALT_PATTERN, sep = "|")
FORM_FRAGMENT <- paste0("^(?:", SCOPE_PATTERN, "|(?i:[a-z-]+ salt))$")

# Preserve reporting-basis text without asserting individual-congener identity.
# Any recognized token protects the whole enclosure, including annotation text.
COMPOSITION_PATTERN <- r"((?i)\b(?:petroleum|naphtha|hydrotreated|hydrocracked|dewaxed|refined|paraffinic|naphthenic|cracked|fraction|crystalline|amorphous|copolymer|ethoxylated|propoxylated|mineral oil)\b)"

is_protected_enclosure <- function(content) {
  is_identity_qualifier(content) |
    stringr::str_detect(content, SCOPE_PATTERN) |
    (stringr::str_detect(content, COMPOSITION_PATTERN) & !stringr::str_detect(content, r"([()\[\]])")) |
    stringr::str_detect(content, PCB_REPORTING_BASIS_PATTERN)
}

# Enclosure glued to the name (no space) is nomenclature, e.g. Cyclo(L-Phe-L-Pro),
# bis(2-chloroaniline); glued acronyms and plural markers are annotations:
# acid(PFPeA), Polymer(s).
is_nomenclature <- function(base, content) {
  acronym <- grepl("^(?=(?:[^A-Z]*[A-Z]){2})[A-Za-z]+$", content, perl = TRUE)
  attached <- stringr::str_detect(base, "\\S$") & !acronym & content != "s"
  multiplier <- stringr::str_detect(base, "(?i)\\b(?:bis|tris|tetrakis|poly)\\s*$")
  # Chemical roots can continue after yl, e.g. phenylhydrazine or acrylic.
  yl <- stringr::str_detect(content, "(?i)[a-z]yl")
  annotation <- stringr::str_detect(
    content,
    "(?i)\\b(?:density|probably|average|combination|alias|style|reagent|listed below|not disclosed)\\b"
  )
  !annotation & (attached | (multiplier & !(acronym & nchar(content) <= 5L)) | yl)
}

#' Clean text field by stripping whitespace and punctuation artifacts
#'
#' Chain: trim -> squish -> strip leading/trailing underscores and asterisks.
#' DOES NOT strip internal punctuation (preserves CAS numbers like "67-64-1"
#' and IUPAC names like "2,4-dichlorophenol").
#'
#' @param x Character vector
#' @return Character vector with whitespace and artifacts removed
#'
#' @examples
#' clean_text_field("  hello  ")  # => "hello"
#' clean_text_field("__name__")  # => "name"
#' clean_text_field("*starred*")  # => "starred"
#' clean_text_field("67-64-1")  # => "67-64-1" (preserved)
#' clean_text_field("2,4-dichlorophenol")  # => "2,4-dichlorophenol" (preserved)
#' @importFrom magrittr %>%
#' @export
clean_text_field <- function(x) {
  if (length(x) >= 1000L && is.character(x) && is.null(attributes(x)) && .Call(C_column_profile, x, TRUE) >= 0L) {
    return(x)
  }
  mapped <- map_repeated_text(x, clean_text_field)
  if (!is.null(mapped)) {
    return(mapped)
  }
  x %>%
    stringr::str_trim() %>%
    stringr::str_squish() %>%
    stringr::str_remove_all("^[_*]+|[_*]+$")
}

#' Build audit trail by comparing two dataframes
#'
#' Compares df_original to df_cleaned column-by-column, row-by-row.
#' Only records rows where original_value != new_value.
#'
#' @param df_original Original dataframe before cleaning step
#' @param df_cleaned Cleaned dataframe after cleaning step
#' @param step_name Name of the cleaning step (e.g., "unicode_to_ascii")
#' @param reason_fn Function that takes (field_name) and returns reason string
#' @return Tibble with columns: row_id, field, step, original_value, new_value, reason
#' @export
build_audit_trail <- function(df_original, df_cleaned, step_name, reason_fn) {
  # Get character columns (only these are cleaned)
  char_cols <- names(df_original)[sapply(df_original, is.character)]

  # Pre-allocate vectors for all audit entries (avoids O(n^2) growing-list pattern)
  all_row_ids <- integer()
  all_fields <- character()
  all_originals <- character()
  all_news <- character()

  # Compare each column and collect changes vectorized

  for (col_name in char_cols) {
    original_vals <- as.character(df_original[[col_name]])
    cleaned_vals <- as.character(df_cleaned[[col_name]])

    # Find rows where values changed (vectorized comparison)
    changed_idx <- which(original_vals != cleaned_vals)

    if (length(changed_idx) > 0) {
      # Vectorized append
      all_row_ids <- c(all_row_ids, as.integer(changed_idx))
      all_fields <- c(all_fields, rep(col_name, length(changed_idx)))
      all_originals <- c(all_originals, original_vals[changed_idx])
      all_news <- c(all_news, cleaned_vals[changed_idx])
    }
  }

  # Build single tibble from vectors (O(1) vs O(n) bind_rows)
  if (length(all_row_ids) == 0) {
    return(tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    ))
  }

  tibble::tibble(
    row_id = all_row_ids,
    field = all_fields,
    step = rep(step_name, length(all_row_ids)),
    original_value = all_originals,
    new_value = all_news,
    reason = vapply(all_fields, reason_fn, character(1))
  )
}

#' Remap audit trail row IDs from unique-string slice to parent dataset
#'
#' When a step function runs on a deduplicated slice of a dataframe, its audit
#' trail contains row IDs 1..n_unique. This function expands those IDs back to
#' the full set of matching parent rows, producing an audit trail with correct
#' row IDs relative to the original (parent) dataframe.
#'
#' @param audit_slice 6-column audit tibble from the deduped unique-string slice.
#'   Row IDs are positions 1..n_unique within the unique slice.
#' @param parent_map Named list where names are character representations of
#'   positions in the unique slice ("1", "2", ...) and values are integer vectors
#'   of ALL parent row IDs that mapped to that unique value. Use original row
#'   IDs when lineage is available, otherwise parent row positions.
#' @return 6-column audit tibble with row_id values expanded to parent row IDs.
#'   Preserves all other columns (field, step, original_value, new_value, reason).
#' @export
remap_audit_to_parent <- function(audit_slice, parent_map) {
  # Fast path: no audit entries to expand
  if (nrow(audit_slice) == 0) {
    return(audit_slice)
  }

  parents <- parent_map[as.character(audit_slice$row_id)]
  rows <- rep(seq_along(parents), lengths(parents))
  result <- audit_slice[rows, , drop = FALSE]
  result$row_id <- as.integer(unlist(parents, use.names = FALSE))
  result
}

#' Deduplication wrapper for cleaning step functions
#'
#' Runs a cleaning step function on only the distinct values of the target
#' columns, then remaps the results back to the full parent dataframe. This
#' provides a significant speedup when the dataset has many repeated values
#' (e.g., the same chemical name appearing in thousands of rows).
#'
#' If the uniqueness ratio (n_distinct / n_total) exceeds \code{uniqueness_threshold},
#' deduplication is bypassed and the step function is called directly on the full
#' dataframe (D-03). This avoids overhead in datasets that are already highly unique.
#' Audit row IDs retain `original_row_id` when present, including gaps left by
#' removed rows and repeated IDs from synonym expansion.
#'
#' @param step_fn Step function to call. Must return \code{list(cleaned_data, audit_trail)}.
#' @param df Full parent dataframe to process.
#' @param ... Additional arguments passed to \code{step_fn} (e.g., \code{tag_map}).
#' @param dedup_cols Character vector of column names to dedup on. Rows are grouped
#'   when their values in all of these columns are equal, with NA equal to NA.
#' @param uniqueness_threshold Numeric in `[0, 1]`. If n_distinct/n_total exceeds
#'   this value, skip dedup and call the step directly. Default: 0.5.
#' @return List with \code{cleaned_data} (same row count as \code{df}) and
#'   \code{audit_trail} (row IDs valid for \code{df}). Identical shape to calling
#'   \code{step_fn(df, ...)} directly.
#' @export
dedup_step <- function(step_fn, df, ..., dedup_cols, uniqueness_threshold = 0.5) {
  # Group rows by their values in the dedup columns, with NA equal to NA. Pasting the values
  # together let ("ab", "c") and ("a", "bc"), or NA and the text "__NA__", share a key.
  key_vec <- vctrs::vec_group_id(df[dedup_cols])

  n_total <- length(key_vec)
  unique_keys <- unique(key_vec)
  n_distinct <- length(unique_keys)

  # Uniqueness bypass (D-03): high-cardinality data gets direct processing
  if (n_total == 0 || n_distinct / n_total > uniqueness_threshold) {
    return(step_fn(df, ...))
  }

  # Build dedup map
  # first_occurrence[i] = index of the first occurrence of unique_keys[i] in key_vec
  first_occurrence <- match(unique_keys, key_vec)
  df_unique <- df[first_occurrence, , drop = FALSE]

  # parent_map: named list, names = position in unique slice (as character),
  # values = original row IDs (or positions when no lineage is available).
  # Use split() + match() to build in O(n) rather than O(n*m) with which() per key.
  parent_row_ids <- if ("original_row_id" %in% names(df)) as.integer(df$original_row_id) else seq_len(nrow(df))
  key_to_unique_pos <- match(key_vec, unique_keys) # integer position in unique_keys for each parent row
  parent_map <- split(parent_row_ids, key_to_unique_pos)

  # Run step on unique slice only. Step functions may write audit row IDs from
  # original_row_id, so use slice-local lineage during the deduped call and
  # restore parent lineage before broadcasting cleaned columns.
  df_unique_for_step <- df_unique
  if ("original_row_id" %in% names(df_unique_for_step)) {
    df_unique_for_step$original_row_id <- seq_len(nrow(df_unique_for_step))
  }
  result <- step_fn(df_unique_for_step, ...)

  # Row-expanding step guard: if the step changed the row count (e.g.,

  # expand_isotope_shortcodes), dedup can't safely broadcast back - fall through
  # to running the step on the full dataframe instead.
  if (nrow(result$cleaned_data) != nrow(df_unique)) {
    return(step_fn(df, ...))
  }

  if ("original_row_id" %in% names(result$cleaned_data) && "original_row_id" %in% names(df_unique)) {
    result$cleaned_data$original_row_id <- df_unique$original_row_id
  }

  # Remap cleaned_data: broadcast only the columns that the step actually changed
  # or added back into the original df, preserving all non-key columns (state,
  # value, unit, etc.) per original parent row.

  orig_col_names <- names(df_unique)
  result_col_names <- names(result$cleaned_data)
  new_cols <- setdiff(result_col_names, orig_col_names)

  changed_cols <- Filter(
    function(col) !identical(df_unique[[col]], result$cleaned_data[[col]]),
    intersect(orig_col_names, result_col_names)
  )

  cols_to_broadcast <- union(changed_cols, new_cols)

  df_remapped <- df

  for (col in cols_to_broadcast) {
    df_remapped[[col]] <- result$cleaned_data[[col]][key_to_unique_pos]
  }

  # Remap audit trail: expand slice row IDs to all matching parent rows
  remapped_audit <- remap_audit_to_parent(result$audit_trail, parent_map)

  # Original IDs can exceed the remaining row count after rows are removed.
  if (nrow(remapped_audit) > 0) {
    stopifnot(all(remapped_audit$row_id %in% parent_row_ids))
  }

  # Build return list preserving step contract
  return_list <- list(cleaned_data = df_remapped, audit_trail = remapped_audit)

  # Preserve new_tags if step returned them (e.g., normalize_cas_fields variants)
  if (!is.null(result$new_tags)) {
    return_list$new_tags <- result$new_tags
  }

  return_list
}

# ==============================================================================
# Phase 37: Pre-check Predicate Functions (SKIP-01)
# Orchestrator-only functions per D-12. Step functions remain unchanged.
# Each returns list(should_run = logical, est_changes = integer).
# ==============================================================================

#' Construct a pre-check skip result for a cleaning pipeline step
#'
#' @param df Dataframe to pass through unchanged.
#' @param step_name Character. The step being skipped (for message).
#' @return list with cleaned_data passthrough and empty typed audit trail.
#' @keywords internal
build_skip_result <- function(df, step_name) {
  message(sprintf("Step %s skipped -- pre-check FALSE", step_name))
  list(
    cleaned_data = df,
    audit_trail = tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  )
}

#' Pre-check predicate for unicode_to_ascii step
#'
#' Performs a cheap vectorized scan of character columns using
#' \code{stringi::stri_enc_isascii()} to determine if any non-ASCII values
#' exist that \code{clean_unicode()} would transform.
#'
#' @param df Dataframe to check.
#' @param cols Optional column names to scan. `NULL` scans every character column.
#' @return list(should_run = logical, est_changes = integer).
#' @keywords internal
precheck_unicode_to_ascii <- function(df, cols = NULL) {
  char_cols <- unicode_step_columns(df, cols)
  if (length(char_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  # Vectorized per-column scan: check if any value in any col is non-ASCII
  all_ascii <- vapply(
    char_cols,
    function(col) all(stringi::stri_enc_isascii(df[[col]]), na.rm = TRUE),
    logical(1)
  )
  should_run <- !all(all_ascii)
  est_changes <- as.integer(sum(vapply(
    char_cols,
    function(col) sum(!stringi::stri_enc_isascii(df[[col]]), na.rm = TRUE),
    integer(1)
  )))
  list(should_run = should_run, est_changes = est_changes)
}

#' Pre-check predicate for trim_whitespace_punctuation step
#'
#' Checks whether any character column contains values that
#' \code{clean_text_field()} would change (leading/trailing whitespace,
#' excess internal whitespace, leading/trailing underscores or asterisks).
#'
#' @param df Dataframe to check.
#' @return list(should_run = logical, est_changes = integer).
#' @keywords internal
precheck_trim_whitespace <- function(df) {
  char_cols <- names(df)[vapply(df, is.character, logical(1))]
  if (length(char_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  est_changes <- 0L
  for (col in char_cols) {
    vals <- df[[col]]
    cleaned <- clean_text_field(vals)
    if (is.null(attributes(vals))) {
      diff_count <- sum(!is.na(vals) & (is.na(cleaned) | vals != cleaned), na.rm = TRUE)
    } else {
      diff_count <- sum(!is.na(vals) & !mapply(identical, vals, cleaned, USE.NAMES = FALSE), na.rm = TRUE)
    }
    est_changes <- est_changes + as.integer(diff_count)
  }
  list(should_run = est_changes > 0L, est_changes = est_changes)
}

#' Pre-check predicate for normalize_cas step
#'
#' Checks whether any CASRN-tagged column contains values that
#' \code{as_cas()} would transform (unformatted pure-digit strings,
#' or common placeholder text).
#'
#' @param df Dataframe to check.
#' @param tag_map Named character vector or list mapping column names to types.
#' @return list(should_run = logical, est_changes = integer, date_coerced =
#'   tibble of CASRN cells a spreadsheet converted to dates: row, column,
#'   value, repair).
#' @keywords internal
precheck_normalize_cas <- function(df, tag_map) {
  cas_cols <- names(tag_map)[tag_map == "CASRN"]
  date_coerced <- tibble::tibble(row = integer(), column = character(), value = character(), repair = character())
  if (length(cas_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L, date_coerced = date_coerced))
  }
  placeholder_pattern <- "(?i)^\\s*(no\\s*cas|n/?a|proprietary|none|-)\\s*$"
  unformatted_pattern <- "^\\d+$"
  cas_format_pattern <- "^\\d{2,7}-\\d{2}-\\d$"
  est_changes <- 0L
  for (col in cas_cols) {
    vals <- df[[col]]
    non_na <- !is.na(vals) & nchar(trimws(vals)) > 0
    # Unformatted pure digits (e.g. "67641") would be reformatted
    unformatted <- non_na & stringr::str_detect(vals, unformatted_pattern)
    # Placeholder text would be set to NA
    placeholders <- non_na & stringr::str_detect(vals, placeholder_pattern)
    # Values present but not matching valid CAS format (catches invalid check digits, malformed)
    has_cas_shape <- non_na & stringr::str_detect(vals, cas_format_pattern)
    non_cas_format <- non_na & !has_cas_shape & !unformatted & !placeholders
    est_changes <- est_changes + as.integer(sum(unformatted | placeholders | non_cas_format, na.rm = TRUE))
    fix <- repair_cas_date_coercion(vals)
    idx <- which(fix$flagged)
    date_coerced <- dplyr::bind_rows(
      date_coerced,
      tibble::tibble(
        row = idx,
        column = col,
        value = as.character(vals[idx]),
        repair = fix$repair[idx]
      )
    )
  }
  # Always recommend when CASRN columns are tagged (validation catches check digit errors)
  has_cas_data <- any(vapply(cas_cols, function(col) !all(is.na(df[[col]])), logical(1)))
  list(should_run = has_cas_data, est_changes = est_changes, date_coerced = date_coerced)
}

#' Pre-check predicate for the name cleaning chain (Steps 6-pre through 6d3)
#'
#' Intentionally broad: returns TRUE whenever any name column has non-empty
#' values, because the individual name steps have complex interdependencies
#' that make cell-level prediction impractical.
#'
#' @param df Dataframe to check.
#' @param name_cols Character vector of name column names.
#' @return list(should_run = logical, est_changes = integer).
#' @keywords internal
precheck_name_cleaning <- function(df, name_cols) {
  if (length(name_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  # Count non-empty, non-NA name values across all name columns
  est_changes <- as.integer(sum(vapply(
    name_cols,
    function(col) sum(!is.na(df[[col]]) & nchar(trimws(df[[col]])) > 0, na.rm = TRUE),
    integer(1)
  )))
  list(should_run = est_changes > 0L, est_changes = est_changes)
}

#' Pre-check predicate for split_synonyms step
#'
#' Counts CAS-less name values containing a comma or semicolon. Rows with a
#' CASRN are never split, so they are excluded from the estimate.
#'
#' @param df Dataframe to check.
#' @param name_cols Character vector of name column names.
#' @param tag_map Named list mapping column names to types.
#' @return List with should_run (logical) and est_changes (integer).
#' @keywords internal
precheck_split_synonyms <- function(df, name_cols, tag_map) {
  if (length(name_cols) == 0 || nrow(df) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  cas_cols <- intersect(names(tag_map)[tag_map == "CASRN"], names(df))
  has_cas <- rep(FALSE, nrow(df))
  for (cas_col in cas_cols) {
    cas_vals <- df[[cas_col]]
    has_cas <- has_cas | (!is.na(cas_vals) & nzchar(trimws(as.character(cas_vals))))
  }
  est_changes <- as.integer(sum(vapply(
    name_cols,
    function(col) sum(!has_cas & !is.na(df[[col]]) & grepl(";", df[[col]], fixed = TRUE)),
    integer(1)
  )))
  list(should_run = est_changes > 0L, est_changes = est_changes)
}

#' Pre-check predicate for expand_isotope_shortcodes step
#'
#' With a symbol/mass lookup (the WQX radiochemical cache), dry-runs
#' \code{expand_isotope_shortcodes()} on the distinct names and counts the values it
#' would change or flag (a bare "unat"), so
#' the gate sees exactly what the step rewrites: spelled-out names such as
#' "Cesium 137", but not alkyl chain lengths such as "(C14-17)". A narrower
#' gate made one row's cleaning depend on unrelated rows. A legacy
#' \code{shortcode} lookup still uses a word-boundary regex.
#'
#' @param df Dataframe to check.
#' @param name_cols Character vector of name column names.
#' @param isotope_lookup Isotope lookup (a list with \code{lookup}, or a data frame with
#'   \code{symbol}/\code{mass} or legacy \code{shortcode} columns), or NULL.
#' @return list(should_run = logical, est_changes = integer).
#' @keywords internal
precheck_isotope_shortcodes <- function(df, name_cols, isotope_lookup) {
  if (is.null(isotope_lookup)) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  lookup_df <- if (is.data.frame(isotope_lookup)) isotope_lookup else isotope_lookup$lookup
  if (is.null(lookup_df) || nrow(lookup_df) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  if (length(name_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  if (all(c("symbol", "mass") %in% names(lookup_df))) {
    # The step decides each value alone, so distinct names give the same answer for less work;
    # a bare "unat" changes no value but gets a warning flag, so it counts too.
    names_df <- unique(df[intersect(name_cols, names(df))])
    est_changes <- nrow(expand_isotope_shortcodes(names_df, name_cols, isotope_lookup)$audit_trail) +
      sum(vapply(names_df, function(v) sum(grepl("^unat$", v, ignore.case = TRUE)), integer(1)))
    return(list(should_run = est_changes > 0L, est_changes = as.integer(est_changes)))
  }
  shortcodes <- lookup_df$shortcode
  # Sort by length descending so longer prefixes match first (greedy)
  shortcodes <- shortcodes[order(nchar(shortcodes), decreasing = TRUE)]
  pattern <- paste0("(?i)\\b(", paste(stringr::str_escape(shortcodes), collapse = "|"), ")\\b")
  est_changes <- as.integer(sum(vapply(
    name_cols,
    function(col) sum(stringr::str_detect(df[[col]], pattern), na.rm = TRUE),
    integer(1)
  )))
  list(should_run = est_changes > 0L, est_changes = est_changes)
}

#' Regex for whitespace-flanked multi-analyte separators
#'
#' Single source of truth shared by \code{precheck_multi_analyte()},
#' \code{flag_multi_analyte()}, and \code{suggest_multi_analyte_parts()} so the
#' three stay in lockstep. Matches naked \code{ + } (not in parens) and
#' \code{ and } except salt-family phrases, plus \code{ & } and \code{ / } only when the separator
#' is not inside a parenthetical group -- so "endosulfan (alpha & beta)" is left
#' intact while "acetone & ethanol" and "toluene / benzene" split. All
#' separators require flanking whitespace, which excludes units and ratios such
#' as \code{mg/L}, \code{w/w}, and \code{1.5/1}.
#' @return Single Perl-compatible regex string.
#' @keywords internal
multi_analyte_separator_pattern <- function() {
  "(?<!\\()\\s\\+\\s(?!\\))|(?i)\\s+and\\s+(?!(?:its |their )?(?:\\w+ )?salts\\b)|\\s&\\s(?![^()]*\\))|\\s/\\s(?![^()]*\\))"
}

# Conservative extra detection for three or more unspaced chemical-name parts.
# It only proposes review; units, ratios and parenthetical/chiral syntax stay intact.
credible_unspaced_component_list <- function(x) {
  x <- as.character(x)
  candidates <- grepl("/", x, fixed = TRUE)
  result <- rep(FALSE, length(x))
  result[candidates] <- vapply(
    x[candidates],
    function(value) {
      if (grepl("[()]", value)) {
        return(FALSE)
      }
      parts <- trimws(strsplit(value, "/", fixed = TRUE)[[1]])
      qualifiers <- c("alpha", "beta", "gamma", "delta", "epsilon", "omega", "cis", "trans")
      length(parts) >= 3L &&
        all(nchar(parts) >= 5L) &&
        !all(tolower(parts) %in% qualifiers) &&
        all(grepl("^[[:alpha:]][[:alnum:] -]*[[:alpha:]]$", parts))
    },
    logical(1),
    USE.NAMES = FALSE
  )
  result
}

has_multi_analyte_separator <- function(x) {
  ordinary <- grepl(multi_analyte_separator_pattern(), x, perl = TRUE)
  ordinary[is.na(x)] <- FALSE
  ordinary | credible_unspaced_component_list(x)
}

#' Pre-check predicate for flag_multi_analyte step
#'
#' Checks for multi-analyte patterns: strings containing common separator
#' tokens (\code{and}, \code{+}, \code{&}, \code{/}) flanked by whitespace,
#' and credible unspaced slash lists of three or more chemical-name parts.
#'
#' @param df Dataframe to check.
#' @param name_cols Character vector of name column names.
#' @return list(should_run = logical, est_changes = integer).
#' @keywords internal
precheck_multi_analyte <- function(df, name_cols) {
  if (length(name_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  pattern <- multi_analyte_separator_pattern()
  est_changes <- as.integer(sum(vapply(
    name_cols,
    function(col) sum(has_multi_analyte_separator(df[[col]]), na.rm = TRUE),
    integer(1)
  )))
  list(should_run = est_changes > 0L, est_changes = est_changes)
}

#' Pre-check predicate for restore_chiral_designations step
#'
#' Checks whether any name column contains the chiral placeholder token
#' (\code{###CHIRAL_}), which is only present when
#' \code{protect_chiral_designations()} was previously applied.
#'
#' @param df Dataframe to check.
#' @param name_cols Character vector of name column names.
#' @return list(should_run = logical, est_changes = integer).
#' @keywords internal
precheck_chiral_restore <- function(df, name_cols) {
  if (length(name_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  pattern <- "###CHIRAL_"
  est_changes <- as.integer(sum(vapply(
    name_cols,
    function(col) sum(stringr::str_detect(df[[col]], pattern), na.rm = TRUE),
    integer(1)
  )))
  list(should_run = est_changes > 0L, est_changes = est_changes)
}

# ==============================================================================
# Phase 42: Harmonization Pre-check Predicate Functions
# Follows identical signature / return contract as the 7 cleaning pre-checks
# above: list(should_run = logical(1), est_changes = integer(1)).
# ==============================================================================

#' Pre-check predicate for harmonize_units step
#'
#' Counts unit values present in Unit-tagged columns. Returns should_run = TRUE
#' when any Unit-tagged column has non-NA, non-empty values (all will be
#' processed by harmonize_units). est_changes reports the total number of
#' values that will pass through the harmonization step.
#'
#' @param df Dataframe to check.
#' @param unit_cols Character vector of Unit-tagged column names.
#' @param unit_map Tibble with column from_unit (the working copy).
#' @return list(should_run = logical, est_changes = integer).
#' @keywords internal
#' @export
precheck_harmonize_units <- function(df, unit_cols, unit_map) {
  if (length(unit_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  all_unit_vals <- unlist(lapply(unit_cols, function(col) df[[col]]))
  all_unit_vals <- all_unit_vals[!is.na(all_unit_vals) & nzchar(all_unit_vals)]
  est_changes <- as.integer(length(all_unit_vals))
  list(should_run = length(all_unit_vals) > 0L, est_changes = est_changes)
}

#' Pre-check predicate for harmonize_duration step
#'
#' Counts non-NA, non-empty values across Duration and DurationUnit tagged
#' columns. Returns should_run = TRUE when any such value exists.
#'
#' @param df Dataframe to check.
#' @param dur_cols Character vector of Duration-tagged column names.
#' @param dur_unit_cols Character vector of DurationUnit-tagged column names.
#' @param unit_map Tibble with column from_unit (the working copy, reserved for
#'   future use).
#' @return list(should_run = logical, est_changes = integer).
#' @keywords internal
#' @export
precheck_harmonize_duration <- function(df, dur_cols, dur_unit_cols, unit_map) {
  all_dur_cols <- c(dur_cols, dur_unit_cols)
  if (length(all_dur_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  est_changes <- as.integer(sum(vapply(
    all_dur_cols,
    function(col) sum(!is.na(df[[col]]) & nzchar(as.character(df[[col]])), na.rm = TRUE),
    integer(1)
  )))
  list(should_run = est_changes > 0L, est_changes = est_changes)
}

#' Pre-check predicate for harmonize_dates step
#'
#' Counts non-NA, non-empty values across StudyDate-tagged columns.
#' Returns should_run = TRUE when any parseable date value exists.
#'
#' @param df Dataframe to check.
#' @param date_cols Character vector of StudyDate-tagged column names.
#' @return list(should_run = logical, est_changes = integer).
#' @keywords internal
#' @export
precheck_harmonize_dates <- function(df, date_cols) {
  if (length(date_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  est_changes <- as.integer(sum(vapply(
    date_cols,
    function(col) sum(!is.na(df[[col]]) & nzchar(as.character(df[[col]])), na.rm = TRUE),
    integer(1)
  )))
  list(should_run = est_changes > 0L, est_changes = est_changes)
}

#' Pre-check predicate for harmonize_media step
#'
#' Counts non-NA, non-empty values across Media-tagged columns.
#' Returns should_run = TRUE when any media value is present.
#' est_changes reports total values that will be processed by harmonize_media.
#'
#' @param df Dataframe to check.
#' @param media_cols Character vector of Media-tagged column names.
#' @param media_map Optional tibble with column term. When provided and non-empty,
#'   used as supplementary info only (est_changes always reflects total values).
#' @return list(should_run = logical, est_changes = integer).
#' @keywords internal
#' @export
precheck_harmonize_media <- function(df, media_cols, media_map = NULL) {
  if (length(media_cols) == 0) {
    return(list(should_run = FALSE, est_changes = 0L))
  }
  total_vals <- sum(vapply(
    media_cols,
    function(col) sum(!is.na(df[[col]]) & nzchar(as.character(df[[col]])), na.rm = TRUE),
    integer(1)
  ))
  est_changes <- as.integer(total_vals)
  list(should_run = total_vals > 0L, est_changes = est_changes)
}

#' Inject row lineage tracking
#'
#' Adds original_row_id column as first column to track row identity through transformations.
#'
#' @param df Dataframe to add lineage to
#' @return Dataframe with original_row_id as first column
#'
#' @examples
#' df <- tibble::tibble(a = 1:3, b = c("x", "y", "z"))
#' inject_row_lineage(df)  # => tibble with original_row_id = 1:3 as first column
#' @export
inject_row_lineage <- function(df) {
  df %>%
    dplyr::mutate(original_row_id = seq_len(nrow(df)), .before = 1)
}

#' Normalize CAS fields using ComptoxR
#'
#' Applies as_cas() to all CASRN-tagged columns:
#' - Converts unformatted CAS (e.g., "67641") to standard format ("67-64-1")
#' - Converts placeholder text ("no cas", "n/a", "proprietary", "-") to NA
#' - Validates checksums and sets invalid CAS to NA
#'
#' @param df Dataframe with CAS columns
#' @param tag_map Named list mapping column names to types ("CASRN", "Name", "Other")
#' @return List with cleaned_data (tibble), audit_trail (tibble), and new_tags (generated CASRN columns)
#'
#' @examples
#' df <- tibble::tibble(cas = c("67641", "no cas", "67-64-2"))
#' tag_map <- list(cas = "CASRN")
#' normalize_cas_fields(df, tag_map)
#' @export
normalize_cas_fields <- function(df, tag_map) {
  # Get CASRN columns
  cas_cols <- names(tag_map)[tag_map == "CASRN"]

  # Skip if no CASRN columns
  if (length(cas_cols) == 0) {
    return(list(
      cleaned_data = df,
      audit_trail = tibble::tibble(
        row_id = integer(),
        field = character(),
        step = character(),
        original_value = character(),
        new_value = character(),
        reason = character()
      ),
      new_tags = list()
    ))
  }

  # Save before state
  df_before <- df
  new_tags <- list()

  # Undo spreadsheet date coercion (e.g. 0103-02-06 from 103-02-6) before
  # as_cas(), which would otherwise turn some of these into a wrong but
  # checksum-valid CASRN. Unrecoverable dates become NA rather than a guess.
  date_coerced <- list()
  for (col_name in cas_cols) {
    fix <- repair_cas_date_coercion(df[[col_name]])
    if (!any(fix$flagged)) {
      next
    }
    df[[col_name]][fix$flagged] <- fix$repair[fix$flagged]
    date_coerced[[col_name]] <- fix$flagged
  }

  # Preserve multiple CAS-RNs found in a single CASRN-tagged cell. as_cas()
  # returns NA for delimiter-combined values, so split those into generated CASRN
  # columns before canonical normalization.
  for (col_name in cas_cols) {
    # Only repair spreadsheet spacing and punctuation in a dedicated CAS
    # field with recognizable separators, never in a free-text name.
    value <- as.character(df[[col_name]])
    compact <- gsub("[[:space:]*]", "", value)
    repair <- grepl("^[0-9]{2,}[-.][0-9]\\.?[0-9][-.][0-9]$", compact)
    value[repair] <- gsub(".", "", compact[repair], fixed = TRUE)
    df[[col_name]] <- value
    extracted <- extract_cas(df[[col_name]])
    if (!is.list(extracted)) {
      extracted <- as.list(extracted)
    }

    extracted <- lapply(extracted, function(x) {
      x <- stats::na.omit(as.character(x))
      unique(x[nzchar(x)])
    })

    cas_counts <- lengths(extracted)
    # A separately labelled CAS can share a field with a grade or product number.
    labelled <- which(
      cas_counts == 1L &
        grepl("\\bCAS", value, ignore.case = TRUE, perl = TRUE) &
        !grepl("^\\s*NO[ _-]*CAS", value, ignore.case = TRUE, perl = TRUE)
    )
    if (length(labelled)) {
      number <- stringr::str_match(value[labelled], paste0(cas_label_pattern, "([0-9-]{5,12})\\b"))[, 2]
      found <- which(as_cas(number) == unlist(extracted[labelled], use.names = FALSE))
      df[[col_name]][labelled[found]] <- number[found]
    }
    if (!any(cas_counts > 1)) {
      next
    }

    max_count <- max(cas_counts, na.rm = TRUE)
    multi <- which(cas_counts > 1L)
    df[[col_name]] <- as.character(df[[col_name]])
    df[[col_name]][multi] <- vapply(extracted[multi], `[[`, character(1), 1L)

    for (cas_idx in seq.int(2L, max_count)) {
      new_col_name <- paste0("cas_extract_", col_name, "_", cas_idx)
      df[[new_col_name]] <- vapply(
        extracted,
        function(x) {
          if (length(x) >= cas_idx) x[cas_idx] else NA_character_
        },
        character(1)
      )
      new_tags[[new_col_name]] <- "CASRN"
    }
  }

  cas_cols_updated <- c(cas_cols, names(new_tags))

  # Apply as_cas to each CASRN column
  df_after <- df %>%
    dplyr::mutate(dplyr::across(dplyr::all_of(cas_cols_updated), ~ as_cas(.x)))

  # Build audit trail vectorized (avoids O(n^2) growing-list pattern)
  all_row_ids <- integer()
  all_fields <- character()
  all_originals <- character()
  all_news <- character()
  all_dates <- logical()

  for (col_name in cas_cols_updated) {
    original_vals <- if (col_name %in% names(df_before)) {
      as.character(df_before[[col_name]])
    } else {
      rep(NA_character_, nrow(df_before))
    }
    cleaned_vals <- as.character(df_after[[col_name]])

    # Vectorized comparison: find rows where values differ (including NA transitions)
    # Use mapply for pairwise identical check
    differs <- !mapply(identical, original_vals, cleaned_vals, USE.NAMES = FALSE)
    changed_idx <- which(differs)

    if (length(changed_idx) > 0) {
      all_row_ids <- c(all_row_ids, as.integer(changed_idx))
      all_fields <- c(all_fields, rep(col_name, length(changed_idx)))
      all_originals <- c(all_originals, ifelse(is.na(original_vals[changed_idx]), "[NA]", original_vals[changed_idx]))
      all_news <- c(all_news, ifelse(is.na(cleaned_vals[changed_idx]), "[NA]", cleaned_vals[changed_idx]))
      all_dates <- c(all_dates, (date_coerced[[col_name]] %||% logical(length(original_vals)))[changed_idx])
    }
  }

  # Build single tibble from vectors
  audit_trail <- if (length(all_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = all_row_ids,
      field = all_fields,
      step = ifelse(all_dates, "repair_cas_dates", "normalize_cas"),
      original_value = all_originals,
      new_value = all_news,
      reason = ifelse(
        !all_dates,
        paste0("Normalize CAS-RN in ", all_fields, " using as_cas()"),
        ifelse(
          all_news == "[NA]",
          "CAS-RN was converted to a date by a spreadsheet and cannot be recovered; re-export with the column formatted as Text",
          "Restore CAS-RN that a spreadsheet converted to a date (checksum verified)"
        )
      )
    )
  }

  list(
    cleaned_data = df_after,
    audit_trail = audit_trail,
    new_tags = new_tags
  )
}

#' Rescue CAS-RNs from non-CASRN text columns
#'
#' Uses extract_cas() to find CAS-RNs embedded in Name/Other columns.
#' Extracted CAS values are placed in new `cas_extract_{source}` columns.
#' Source text is stripped of the CAS pattern. Labelled model and product
#' codes stay intact. Existing extracted evidence is retained on repeat runs.
#'
#' @param df Dataframe with tagged columns
#' @param tag_map Named list mapping column names to types ("CASRN", "Name", "Other")
#' @return List with cleaned_data, audit_trail, and new_tags (mapping cas_extract columns to "CASRN")
#'
#' @examples
#' df <- tibble::tibble(name = c("acetone (67-64-1)", "water"))
#' tag_map <- list(name = "Name")
#' rescue_cas_from_text(df, tag_map)
#' @export
rescue_cas_from_text <- function(df, tag_map) {
  # Get non-CASRN columns
  non_cas_cols <- names(tag_map)[tag_map != "CASRN"]

  # Skip if no non-CASRN columns
  if (length(non_cas_cols) == 0) {
    return(list(
      cleaned_data = df,
      audit_trail = tibble::tibble(
        row_id = integer(),
        field = character(),
        step = character(),
        original_value = character(),
        new_value = character(),
        reason = character()
      ),
      new_tags = list()
    ))
  }

  # Initialize result
  df_result <- df
  audit_rows <- list()
  new_tags <- list()

  # Process each non-CASRN column
  for (col_name in non_cas_cols) {
    # Keep the first valid CAS as before.
    extracted_cas <- vapply(extract_cas(df[[col_name]]), `[`, character(1), 1L)

    # Re-cleaning can add evidence on another row. Only fill empty slots
    # and never append a second tag for an already registered source.
    new_col_name <- paste0("cas_extract_", col_name)
    previous <- df_result[[new_col_name]]
    if (!is.null(previous)) {
      extracted_cas[!is_blank_text(previous)] <- NA_character_
    }
    extracted_idx <- which(!is.na(extracted_cas))
    if (length(extracted_idx)) {
      if (!is.null(previous)) {
        previous[extracted_idx] <- extracted_cas[extracted_idx]
      }
      df_result[[new_col_name]] <- previous %||% extracted_cas
      if (!new_col_name %in% names(tag_map)) {
        new_tags[[new_col_name]] <- "CASRN"
      }

      df_result[[col_name]] <- as.character(df[[col_name]])
      # Skip the same product-code spans excluded by extract_cas().
      pattern <- paste0(product_code_pattern, "(*SKIP)(*F)|\\s*[\\(\\[]?\\d{1,7}-\\d{2}-\\d[\\)\\]]?")
      df_result[[col_name]][extracted_idx] <- stringr::str_squish(
        gsub(pattern, "", df[[col_name]][extracted_idx], perl = TRUE)
      )

      audit_rows[[col_name]] <- tibble::tibble(
        row_id = as.integer(extracted_idx),
        field = col_name,
        step = "rescue_cas",
        original_value = as.character(df[[col_name]][extracted_idx]),
        new_value = paste0("Extracted ", extracted_cas[extracted_idx], " to ", new_col_name),
        reason = paste0("Extract CAS-RN from ", col_name, " using extract_cas()")
      )
    }
  }

  # Combine audit rows (now a list of tibbles, not a list of single-row tibbles)
  audit_trail <- if (length(audit_rows) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    dplyr::bind_rows(audit_rows)
  }

  list(
    cleaned_data = df_result,
    audit_trail = audit_trail,
    new_tags = new_tags
  )
}

#' Detect rows with multiple CAS-RNs
#'
#' Flags rows containing more than one non-NA CAS value across all CASRN-tagged columns.
#' Adds multi_cas (logical) and multi_cas_count (integer) columns.
#'
#' @param df Dataframe with CASRN columns
#' @param tag_map Named list mapping column names to types ("CASRN", "Name", "Other")
#' @return Dataframe with multi_cas and multi_cas_count columns added
#'
#' @examples
#' df <- tibble::tibble(cas1 = c("67-64-1", NA), cas2 = c("108-88-3", NA))
#' tag_map <- list(cas1 = "CASRN", cas2 = "CASRN")
#' detect_multi_cas(df, tag_map)
#' @export
detect_multi_cas <- function(df, tag_map) {
  # Get all CASRN columns (including any cas_extract_* columns)
  cas_cols <- names(tag_map)[tag_map == "CASRN"]

  # Count non-NA CAS values per row
  cas_count <- rowSums(!is.na(df[, cas_cols, drop = FALSE]))

  # Add flags
  df %>%
    dplyr::mutate(
      multi_cas = cas_count > 1,
      multi_cas_count = as.integer(cas_count)
    )
}

#' Strip terminal enclosures (parentheticals and brackets) from name fields
#'
#' Removes successive terminal `(...)` and `[...]` annotations from Name-tagged
#' columns. Protects chemical fragments such as methyl and methylene across
#' capitalization variants, spaced or attached bis, tris, tetrakis and poly forms,
#' locanted stereochemical descriptors (e.g. `(9Z)`), percentages,
#' Roman oxidation states, recognized identity tokens, and enclosures attached
#' directly to the name with no preceding whitespace (e.g. `Cyclo(L-Phe-L-Pro)`).
#' Preserves stripped content in `formula_extract_{source}` columns.
#'
#' Recognized identity tokens protect the entire enclosure, including mixed
#' annotation text. Supported forms include 13C/14C, 15N, 17O/18O, 2H/3H,
#' 34S and 37Cl with optional one- or two-digit counts, and D/d with a count.
#' Isotope symbols are case-sensitive; ring-/U- prefixes are case-insensitive,
#' with optional spaces between isotope components. Congener codes include
#' Parlar/P, TMX, Hp-Sed/Hx-Sed, Andrews-Vetter B codes, T/Tox, and
#' PCB/BZ/CB/PBDE/BDE/PBB/IUPAC numbers, matched case-insensitively.
#' Congener tokens cannot immediately follow a hyphen in a longer name;
#' name-attached isotope tokens remain supported. Unsupported synonym
#' enclosures such as Tryptophan-P-1 follow ordinary annotation stripping.
#' Single-digit charges with a preceding or following sign are also protected.
#' Isomer labels (e.g. "alpha", "cis", "E", "THNA isomer") and technical
#' grade or mixture qualifiers are kept because they can identify distinct substances.
#' Carbon ranges, stoichiometric ratios, salt, hydrate and free-form labels,
#' and family descriptions such as "insoluble compounds" also stay in the name.
#' Numeric comma lists ending in a hyphen (e.g. 1,3- or 2,4,6-) are protected
#' as positional locants, not charges. Comma spacing affects recognition only;
#' single locants, primed locants, and general structural-name parsing are not
#' included in this extension.
#' Reporting-basis phrases such as "as PCB6" are preserved separately from
#' individual-congener evidence, including mixed annotations. The observed
#' PCBtotal qualifier has no established composition in the source workbook;
#' preserving it does not certify congener identity or aggregate composition.
#' Recognition does not rewrite the original enclosure text.
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @return List with cleaned_data, audit_trail, and new_tags (empty list)
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("Acetone (ACS reagent)", "ethanol (ethyl alcohol)"))
#' strip_terminal_enclosures(df, "chemical_name")
#' @export
strip_terminal_enclosures <- function(df, name_cols) {
  # Initialize result
  df_result <- df

  # Pre-allocate audit vectors (avoid list-growth O(n^2))
  audit_row_ids <- integer()
  audit_fields <- character()
  audit_originals <- character()
  audit_news <- character()
  audit_reasons <- character()

  # Process each name column (vectorized per column, not per row)
  for (col_name in name_cols) {
    extract_col_name <- paste0("formula_extract_", col_name)
    if (!extract_col_name %in% names(df_result)) {
      df_result[[extract_col_name]] <- NA_character_
    }

    original_vals <- df[[col_name]]
    n <- length(original_vals)
    stripped_vals <- original_vals
    extracted_vals <- rep(NA_character_, n)
    roman_qc_idx <- integer()

    # Each removal can expose another terminal annotation. Only revisit rows
    # that got shorter, and apply the same protections at every depth.
    pending <- seq_len(n)
    while (length(pending)) {
      m <- stringr::str_match(stripped_vals[pending], "^(.*)(?:\\(([^)]*)\\)|\\[([^]]*)\\])\\s*$")
      matched <- !is.na(m[, 1])
      if (!any(matched)) {
        break
      }
      rows <- pending[matched]
      base <- m[matched, 2]
      content <- dplyr::coalesce(m[matched, 3], m[matched, 4])
      trimmed <- stringr::str_trim(content)
      roman <- stringr::str_detect(trimmed, ROMAN_NUMERAL_PATTERN_ANY_CASE)
      roman_qc_idx <- c(roman_qc_idx, rows[roman & !stringr::str_detect(trimmed, ROMAN_NUMERAL_PATTERN)])
      protected <- roman |
        stringr::str_detect(content, "%") |
        is_protected_enclosure(trimmed) |
        is_nomenclature(base, trimmed)
      strip <- !protected | trimmed == ""
      pending <- rows[strip]
      stripped_vals[pending] <- stringr::str_trim(base[strip])
      save <- strip & trimmed != ""
      idx <- rows[save]
      existing <- extracted_vals[idx]
      extracted_vals[idx] <- ifelse(is.na(existing), content[save], paste(existing, content[save], sep = "; "))
    }

    # Kept-but-lowercase oxidation states: flag once (this step runs twice per pipeline pass)
    if (length(roman_qc_idx) > 0) {
      if (!"cleaning_flag" %in% names(df_result)) {
        df_result$cleaning_flag <- NA_character_
      }
      existing_flags <- df_result$cleaning_flag[roman_qc_idx]
      df_result$cleaning_flag[roman_qc_idx] <- dplyr::case_when(
        is.na(existing_flags) | existing_flags == "" ~ ROMAN_CASE_QC_FLAG,
        grepl(ROMAN_CASE_QC_FLAG, existing_flags, fixed = TRUE) ~ existing_flags,
        TRUE ~ paste0(existing_flags, "; ", ROMAN_CASE_QC_FLAG)
      )
    }

    # ---- Batch update and audit ----
    changed_mask <- !is.na(original_vals) & (stripped_vals != original_vals)
    if (any(changed_mask)) {
      changed_idx <- which(changed_mask)
      df_result[[col_name]] <- stripped_vals

      # Update extract column (merge with existing)
      existing_extract <- df_result[[extract_col_name]][changed_idx]
      new_extract <- extracted_vals[changed_idx]
      df_result[[extract_col_name]][changed_idx] <- ifelse(
        is.na(existing_extract) | existing_extract == "",
        new_extract,
        ifelse(is.na(new_extract), existing_extract, paste(existing_extract, new_extract, sep = "; "))
      )

      # Batch append to audit vectors
      audit_row_ids <- c(audit_row_ids, as.integer(changed_idx))
      audit_fields <- c(audit_fields, rep(col_name, length(changed_idx)))
      audit_originals <- c(audit_originals, original_vals[changed_idx])
      audit_news <- c(audit_news, stripped_vals[changed_idx])
      audit_reasons <- c(
        audit_reasons,
        rep(
          paste0("Strip terminal enclosure from ", col_name, "; content saved to ", extract_col_name),
          length(changed_idx)
        )
      )
    }
  }

  # Build audit trail from vectors (single tibble construction)
  audit_trail <- if (length(audit_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = audit_row_ids,
      field = audit_fields,
      step = rep("strip_terminal_enclosures", length(audit_row_ids)),
      original_value = audit_originals,
      new_value = audit_news,
      reason = audit_reasons
    )
  }

  list(
    cleaned_data = df_result,
    audit_trail = audit_trail,
    new_tags = list()
  )
}

#' Strip quality adjectives from name fields
#'
#' Removes leading purity and technical-grade labels, trailing purity labels
#' and a grade suffix after an enclosure. Keeps technical suffixes, chemical
#' parameter names and descriptions such as "purification reagent".
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @return List with cleaned_data and audit_trail
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("technical grade ethanol", "purified water"))
#' strip_quality_adjectives(df, "chemical_name")
#' @export
strip_quality_adjectives <- function(df, name_cols) {
  # Save before state
  df_before <- df

  # Require complete labels at a name boundary. A bare "technical" suffix
  # and "technical grade" at the end of a name identify particular products.
  pattern <- stringr::regex(
    paste0(
      r"(^(?:(?:pure|purified)(?:\s+|$)|tech(?:nical)?\s+grade\s+)+)",
      r"(|(?:,?\s+(?:pure|purified))+$)",
      r"(|(?<=[)\]])(?:\s+grade)+$)",
      r"(|\s+(?:\((?:pure|purified)\)|\[(?:pure|purified)\])(?=\s*;))"
    ),
    ignore_case = TRUE
  )

  # Apply to each name column
  df_after <- df
  for (col_name in name_cols) {
    df_after[[col_name]] <- df[[col_name]] %>%
      stringr::str_remove_all(pattern) %>%
      stringr::str_squish()
  }

  # Build audit trail vectorized
  all_row_ids <- integer()
  all_fields <- character()
  all_originals <- character()
  all_news <- character()

  for (col_name in name_cols) {
    original_vals <- as.character(df_before[[col_name]])
    cleaned_vals <- as.character(df_after[[col_name]])

    # Vectorized: find rows where non-NA values changed
    changed_idx <- which(!is.na(original_vals) & !is.na(cleaned_vals) & original_vals != cleaned_vals)

    if (length(changed_idx) > 0) {
      all_row_ids <- c(all_row_ids, as.integer(changed_idx))
      all_fields <- c(all_fields, rep(col_name, length(changed_idx)))
      all_originals <- c(all_originals, original_vals[changed_idx])
      all_news <- c(all_news, cleaned_vals[changed_idx])
    }
  }

  # Build single tibble from vectors
  audit_trail <- if (length(all_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = all_row_ids,
      field = all_fields,
      step = rep("strip_quality_adjectives", length(all_row_ids)),
      original_value = all_originals,
      new_value = all_news,
      reason = paste0("Remove quality adjectives from ", all_fields)
    )
  }

  list(
    cleaned_data = df_after,
    audit_trail = audit_trail
  )
}

#' Strip salt references from name fields
#'
#' Removes "and its `adjective` salts" patterns from Name-tagged columns.
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @return List with cleaned_data and audit_trail
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("lead and its salts", "mercury and its inorganic salts"))
#' strip_salt_references(df, "chemical_name")
#' @export
strip_salt_references <- function(df, name_cols) {
  # Save before state
  df_before <- df

  # Salt pattern
  pattern <- "and its (\\w+ )?salts"

  # Apply to each name column
  df_after <- df
  for (col_name in name_cols) {
    df_after[[col_name]] <- df[[col_name]] %>%
      stringr::str_remove_all(stringr::regex(pattern, ignore_case = TRUE)) %>%
      stringr::str_trim()
  }

  # Build audit trail vectorized
  all_row_ids <- integer()
  all_fields <- character()
  all_originals <- character()
  all_news <- character()

  for (col_name in name_cols) {
    original_vals <- as.character(df_before[[col_name]])
    cleaned_vals <- as.character(df_after[[col_name]])

    # Vectorized: find rows where non-NA values changed
    changed_idx <- which(!is.na(original_vals) & !is.na(cleaned_vals) & original_vals != cleaned_vals)

    if (length(changed_idx) > 0) {
      all_row_ids <- c(all_row_ids, as.integer(changed_idx))
      all_fields <- c(all_fields, rep(col_name, length(changed_idx)))
      all_originals <- c(all_originals, original_vals[changed_idx])
      all_news <- c(all_news, cleaned_vals[changed_idx])
    }
  }

  # Build single tibble from vectors
  audit_trail <- if (length(all_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = all_row_ids,
      field = all_fields,
      step = rep("strip_salt_references", length(all_row_ids)),
      original_value = all_originals,
      new_value = all_news,
      reason = paste0("Remove ambiguous salt reference from ", all_fields)
    )
  }

  list(
    cleaned_data = df_after,
    audit_trail = audit_trail
  )
}

#' Strip terminal "unspecified" suffixes from name fields
#'
#' Removes terminal `[,;-]? unspecified` patterns from Name-tagged columns.
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @return List with cleaned_data and audit_trail
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("compound, unspecified", "chemical - unspecified"))
#' strip_terminal_unspecified(df, "chemical_name")
#' @export
strip_terminal_unspecified <- function(df, name_cols) {
  # Save before state
  df_before <- df

  # Terminal unspecified pattern
  pattern <- "[,;-]?\\s*unspecified\\s*$"

  # Apply to each name column
  df_after <- df
  for (col_name in name_cols) {
    df_after[[col_name]] <- df[[col_name]] %>%
      stringr::str_remove_all(stringr::regex(pattern, ignore_case = TRUE)) %>%
      stringr::str_trim()
  }

  # Build audit trail vectorized
  all_row_ids <- integer()
  all_fields <- character()
  all_originals <- character()
  all_news <- character()

  for (col_name in name_cols) {
    original_vals <- as.character(df_before[[col_name]])
    cleaned_vals <- as.character(df_after[[col_name]])

    # Vectorized: find rows where non-NA values changed
    changed_idx <- which(!is.na(original_vals) & !is.na(cleaned_vals) & original_vals != cleaned_vals)

    if (length(changed_idx) > 0) {
      all_row_ids <- c(all_row_ids, as.integer(changed_idx))
      all_fields <- c(all_fields, rep(col_name, length(changed_idx)))
      all_originals <- c(all_originals, original_vals[changed_idx])
      all_news <- c(all_news, cleaned_vals[changed_idx])
    }
  }

  # Build single tibble from vectors
  audit_trail <- if (length(all_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = all_row_ids,
      field = all_fields,
      step = rep("strip_terminal_unspecified", length(all_row_ids)),
      original_value = all_originals,
      new_value = all_news,
      reason = paste0("Remove terminal 'unspecified' suffix from ", all_fields)
    )
  }

  list(
    cleaned_data = df_after,
    audit_trail = audit_trail
  )
}

#' Strip user-defined reference terms from name fields
#'
#' Removes terms from the strip_terms reference list from Name-tagged columns.
#' Matching behavior is controlled by each row's `match_mode`: `literal_word`,
#' `literal_exact`, or `regex`.
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @param strip_terms_tbl Tibble with columns: term, source, active
#' @return List with cleaned_data and audit_trail
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("pure acetone", "technical ethanol"))
#' terms <- tibble::tibble(term = c("pure", "technical"), source = "user", active = TRUE)
#' strip_reference_terms(df, "chemical_name", terms)
#' @export
strip_reference_terms <- function(df, name_cols, strip_terms_tbl) {
  apply_strip_terms(df, name_cols, strip_terms_tbl, protect = FALSE)
}

# After contextual cleanup, reference terms may remove unrelated labels but
# must leave each remaining enclosure and identity-bearing phrase intact.
PROTECTED_NAME_SPANS <- paste(
  r"((?i)\b(?:bis|tris|tetrakis|poly)\s*(?=[(\[]))",
  r"(\([^()]*\)|\[[^\[\]]*\])",
  r"(\b(?:chemical|grade|tech|technical|pure|purif\w*)\b)",
  r"(\b(?:and |or )?(?:its |their )?(?:[a-z-]+ )?(?:salts?|compounds|oxides)\b)",
  REVIEW_SCOPE_PATTERN,
  sep = "|"
)

apply_strip_terms <- function(df, name_cols, strip_terms_tbl, protect) {
  # Save before state
  df_before <- df

  # Filter to active terms
  active_terms <- normalize_reference_list_tbl(strip_terms_tbl, "strip_terms") %>%
    dplyr::filter(active)

  # Skip if no active terms
  if (nrow(active_terms) == 0) {
    return(list(
      cleaned_data = df,
      audit_trail = tibble::tibble(
        row_id = integer(),
        field = character(),
        step = character(),
        original_value = character(),
        new_value = character(),
        reason = character()
      )
    ))
  }

  validation <- validate_reference_list_patterns(active_terms, "strip_terms")
  errors <- validation$severity == "error"
  if (any(errors)) {
    stop(paste(validation$message[errors], collapse = " "), call. = FALSE)
  }

  compiled_patterns <- lapply(seq_len(nrow(active_terms)), function(i) {
    pattern <- active_terms$pattern[i]
    match_mode <- active_terms$match_mode[i]

    if (identical(match_mode, "regex")) {
      return(stringr::regex(pattern, ignore_case = TRUE))
    }

    escaped_pattern <- stringr::str_replace_all(pattern, "([\\\\/.\\[\\](){}|?+*^$])", "\\\\\\1")
    if (identical(match_mode, "literal_exact")) {
      stringr::regex(paste0("^\\s*", escaped_pattern, "\\s*$"), ignore_case = TRUE)
    } else {
      stringr::regex(paste0("\\b", escaped_pattern, "\\b"), ignore_case = TRUE)
    }
  })

  # Apply each term to each name column
  df_after <- df
  for (col_name in name_cols) {
    for (pattern in compiled_patterns) {
      before <- df_after[[col_name]]
      after <- stringr::str_squish(stringr::str_remove_all(before, pattern))
      changed <- which(before != after)
      if (protect && length(changed)) {
        spans <- function(x) stringr::str_extract_all(x[changed], PROTECTED_NAME_SPANS)
        keep <- changed[!vctrs::vec_equal(spans(before), spans(after))]
        after[keep] <- before[keep]
      }
      df_after[[col_name]] <- after
    }
  }

  # Build audit trail vectorized
  all_row_ids <- integer()
  all_fields <- character()
  all_originals <- character()
  all_news <- character()

  for (col_name in name_cols) {
    original_vals <- as.character(df_before[[col_name]])
    cleaned_vals <- as.character(df_after[[col_name]])

    # Vectorized: find rows where non-NA values changed
    changed_idx <- which(!is.na(original_vals) & !is.na(cleaned_vals) & original_vals != cleaned_vals)

    if (length(changed_idx) > 0) {
      all_row_ids <- c(all_row_ids, as.integer(changed_idx))
      all_fields <- c(all_fields, rep(col_name, length(changed_idx)))
      all_originals <- c(all_originals, original_vals[changed_idx])
      all_news <- c(all_news, cleaned_vals[changed_idx])
    }
  }

  # Build single tibble from vectors
  audit_trail <- if (length(all_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = all_row_ids,
      field = all_fields,
      step = rep("strip_reference_terms", length(all_row_ids)),
      original_value = all_originals,
      new_value = all_news,
      reason = paste0("Remove user-defined strip terms from ", all_fields)
    )
  }

  list(
    cleaned_data = df_after,
    audit_trail = audit_trail
  )
}

# Fragments that cannot stand alone as a chemical name. Any such part after a
# tentative split means the cell was one inverted IUPAC / CAS-registry name.
# ponytail: word list, extend as new false splits show up in curated datasets.
SYNONYM_IMPLAUSIBLE_PART <- stringr::regex(
  paste0(
    "-$", # trailing hyphen fragment: "mercapto-", "2-methyl-"
    "|^\\d+(,\\d+)*-", # leading locant: "2,4-trien-3-yl ..."
    "|^(or|and)\\s", # prose conjunction: "or turkeys"
    "|^(branched|linear|cyclic|homopolymer|polymer|copolymer|ethoxylated|propoxylated",
    "|hydrotreated|hydrogenated|sulfonated|sulfated|chlorinated|technical|basic|mixture|mixed",
    "|salts?|esters?|isomers?|derivs?\\.?|derivatives?|compds?\\.?|compounds?",
    "|no\\.?\\s*\\d+|C\\d+-\\d+)$"
  ),
  ignore_case = TRUE
)

#' Split semicolon-separated synonyms in name fields
#'
#' Splits semicolon-separated synonyms into separate rows.
#' Semicolons inside balanced parentheses or brackets stay within the name;
#' unmatched or mismatched enclosures leave the entire cell unsplit.
#' Commas never split:
#' inverted IUPAC and CAS-registry names ("butane, 2,2-dimethyl",
#' "Fatty acids, C16-22, lithium salts") carry commas inside one name.
#' Rows that carry a CASRN are never split (one CAS is one chemical); give synonym
#' lists their own column tagged `"Synonym"` instead (see [format_synonyms()]). CAS-less
#' rows are left intact when any fragment cannot stand alone as a name
#' (trailing hyphen, leading locant, bare descriptor such as "branched").
#' Primary name keeps original row; synonyms get new rows with CAS columns set to NA.
#' Switch off in the pipeline with `mask = list(synonyms = FALSE)`.
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @param tag_map Named list mapping column names to types
#' @return List with cleaned_data and audit_trail
#'
#' @examples
#' df <- tibble::tibble(
#'   original_row_id = 1L,
#'   cas_number = "67-64-1",
#'   chemical_name = "xylene; dimethylbenzene; xylol"
#' )
#' tag_map <- list(cas_number = "CASRN", chemical_name = "Name")
#' split_synonyms(df, "chemical_name", tag_map)
#' @export
split_synonyms <- function(df, name_cols, tag_map) {
  # Get CASRN columns
  cas_cols <- names(tag_map)[tag_map == "CASRN"]

  # Helper: split one cell on semicolons. Commas never split: across every
  # curated dataset so far, CAS-less comma names are inverted IUPAC / registry
  # names or prose, and real comma synonym lists always carry a CAS (gated below).
  split_one_name <- function(name) {
    if (is.na(name)) {
      return(NA_character_)
    }
    # Split only outside enclosures, including nested parentheses/brackets.
    parts <- split_semicolon_cell(name)
    if (identical(parts, name)) {
      return(name)
    }
    # Plausibility gate: a fragment that cannot stand alone as a chemical name
    # means the cell was one name, not a synonym list.
    if (length(parts) > 1 && any(nchar(parts) < 4 | stringr::str_detect(parts, SYNONYM_IMPLAUSIBLE_PART))) {
      return(name)
    }
    # A trailing form fragment qualifies the preceding name.
    if (length(parts) > 1 && any(stringr::str_detect(parts[-1L], FORM_FRAGMENT))) {
      return(name)
    }
    parts
  }

  df_result <- df

  # Pre-allocate audit vectors
  audit_row_ids <- integer()
  audit_fields <- character()
  audit_originals <- character()
  audit_news <- character()
  audit_reasons <- character()

  for (col_name in name_cols) {
    col_values <- df_result[[col_name]]
    n_rows <- nrow(df_result)

    # One CAS is one chemical: never split a row that already carries a CASRN.
    has_cas <- rep(FALSE, n_rows)
    for (cas_col in intersect(cas_cols, names(df_result))) {
      cas_vals <- df_result[[cas_col]]
      has_cas <- has_cas | (!is.na(cas_vals) & nzchar(trimws(as.character(cas_vals))))
    }

    # Vectorized: quick check for potential splits (contains ;)
    might_split <- !is.na(col_values) & !has_cas & stringr::str_detect(col_values, stringr::fixed(";"))
    might_split[is.na(might_split)] <- FALSE

    # If nothing might split, just add synonym columns and continue
    if (!any(might_split)) {
      df_result$synonym_count <- rep(1L, n_rows)
      df_result$synonym_index <- rep(1L, n_rows)
      next
    }

    # Pre-compute splits only for rows that might split
    split_indices <- which(might_split)
    split_results <- lapply(col_values[split_indices], split_one_name)
    split_counts <- lengths(split_results)

    # Identify which rows actually split (>1 part)
    actually_splits <- split_counts > 1
    expand_indices <- split_indices[actually_splits]
    expand_results <- split_results[actually_splits]
    expand_counts <- split_counts[actually_splits]

    # If nothing actually splits, just add synonym columns
    if (length(expand_indices) == 0) {
      df_result$synonym_count <- rep(1L, n_rows)
      df_result$synonym_index <- rep(1L, n_rows)
      next
    }

    # Build expanded dataframe efficiently
    # 1. Keep non-expanding rows as-is
    # 2. Expand only the rows that split

    non_expand_mask <- rep(TRUE, n_rows)
    non_expand_mask[expand_indices] <- FALSE

    # Non-expanding rows: keep with synonym metadata
    non_expand_df <- df_result[non_expand_mask, , drop = FALSE]
    if (nrow(non_expand_df) > 0) {
      non_expand_df$synonym_count <- 1L
      non_expand_df$synonym_index <- 1L
    }

    # Expanding rows: create multiple rows per original
    expand_dfs <- vector("list", length(expand_indices))

    for (i in seq_along(expand_indices)) {
      idx <- expand_indices[i]
      parts <- expand_results[[i]]
      synonym_count <- expand_counts[i]
      original_name <- col_values[idx]
      original_row_id <- df_result$original_row_id[idx]

      # Create expanded rows by replicating the original row
      expanded <- df_result[rep(idx, synonym_count), , drop = FALSE]
      expanded[[col_name]] <- parts
      expanded$synonym_count <- synonym_count
      expanded$synonym_index <- seq_len(synonym_count)

      # Set CAS columns to NA for synonym rows (index > 1)
      if (synonym_count > 1 && length(cas_cols) > 0) {
        for (cas_col in cas_cols) {
          if (cas_col %in% names(expanded)) {
            expanded[[cas_col]][2:synonym_count] <- NA_character_
          }
        }
      }

      expand_dfs[[i]] <- expanded

      # Collect audit entries for this expansion
      audit_row_ids <- c(audit_row_ids, as.integer(original_row_id))
      audit_fields <- c(audit_fields, col_name)
      audit_originals <- c(audit_originals, original_name)
      audit_news <- c(audit_news, paste0("Split into ", synonym_count, " synonyms: ", paste(parts, collapse = "; ")))
      audit_reasons <- c(audit_reasons, paste0("Split semicolon-separated synonyms in ", col_name))

      # Audit entries for synonym rows (index > 1)
      if (synonym_count > 1) {
        for (syn_idx in 2:synonym_count) {
          audit_row_ids <- c(audit_row_ids, as.integer(original_row_id))
          audit_fields <- c(audit_fields, col_name)
          audit_originals <- c(audit_originals, original_name)
          audit_news <- c(audit_news, paste0("Synonym row ", syn_idx, ": ", parts[syn_idx]))
          audit_reasons <- c(audit_reasons, paste0("Synonym from row ", original_row_id))
        }
      }
    }

    # Combine: non-expanding rows + all expanded rows
    df_result <- dplyr::bind_rows(c(list(non_expand_df), expand_dfs))
  }

  # Build audit trail from vectors
  audit_trail <- if (length(audit_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = audit_row_ids,
      field = audit_fields,
      step = rep("split_synonyms", length(audit_row_ids)),
      original_value = audit_originals,
      new_value = audit_news,
      reason = audit_reasons
    )
  }

  list(
    cleaned_data = df_result,
    audit_trail = audit_trail
  )
}

#' Detect likely truncated compound names
#'
#' Flags Name-tagged fields with unbalanced parentheses/brackets or ellipsis
#' markers that indicate a likely truncated compound name. This is a flag-only
#' detector: original Name values are preserved.
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @return List with cleaned_data and audit_trail
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("Bisphenol A (BPA", "acetone"))
#' detect_truncated_compound_names(df, c("chemical_name"))
#' @export
detect_truncated_compound_names <- function(df, name_cols) {
  empty_audit <- tibble::tibble(
    row_id = integer(),
    field = character(),
    step = character(),
    original_value = character(),
    new_value = character(),
    reason = character()
  )

  df_result <- df

  if (!"cleaning_flag" %in% names(df_result)) {
    df_result$cleaning_flag <- NA_character_
  }

  if (nrow(df_result) == 0 || length(name_cols) == 0) {
    return(list(cleaned_data = df_result, audit_trail = empty_audit))
  }

  row_ids <- if ("original_row_id" %in% names(df_result)) {
    df_result$original_row_id
  } else {
    seq_len(nrow(df_result))
  }

  audit_row_ids <- integer()
  audit_fields <- character()
  audit_originals <- character()
  audit_reasons <- character()

  for (col_name in name_cols) {
    if (!col_name %in% names(df_result)) {
      next
    }

    col_values <- as.character(df_result[[col_name]])
    valid_values <- !is.na(col_values) & col_values != ""

    paren_open <- stringr::str_count(col_values, "\\(")
    paren_close <- stringr::str_count(col_values, "\\)")
    bracket_open <- stringr::str_count(col_values, "\\[")
    bracket_close <- stringr::str_count(col_values, "\\]")

    has_unbalanced_delimiter <- valid_values &
      ((paren_open != paren_close) | (bracket_open != bracket_close))
    has_unbalanced_delimiter[is.na(has_unbalanced_delimiter)] <- FALSE

    has_ellipsis <- valid_values &
      stringr::str_detect(col_values, "\\.\\.\\.+|\u2026")
    has_ellipsis[is.na(has_ellipsis)] <- FALSE

    delimiter_idx <- which(has_unbalanced_delimiter)
    if (length(delimiter_idx) > 0) {
      new_flag <- "BLOCK: truncated compound [unbalanced delimiter]"
      df_result$cleaning_flag[delimiter_idx] <- append_cleaning_flag(
        df_result$cleaning_flag[delimiter_idx],
        new_flag
      )

      audit_row_ids <- c(audit_row_ids, as.integer(row_ids[delimiter_idx]))
      audit_fields <- c(audit_fields, rep(col_name, length(delimiter_idx)))
      audit_originals <- c(audit_originals, col_values[delimiter_idx])
      audit_reasons <- c(
        audit_reasons,
        rep(
          paste0("Unbalanced delimiter count detected in ", col_name),
          length(delimiter_idx)
        )
      )
    }

    ellipsis_idx <- which(has_ellipsis)
    if (length(ellipsis_idx) > 0) {
      new_flag <- "BLOCK: truncated compound [ellipsis]"
      df_result$cleaning_flag[ellipsis_idx] <- append_cleaning_flag(
        df_result$cleaning_flag[ellipsis_idx],
        new_flag
      )

      audit_row_ids <- c(audit_row_ids, as.integer(row_ids[ellipsis_idx]))
      audit_fields <- c(audit_fields, rep(col_name, length(ellipsis_idx)))
      audit_originals <- c(audit_originals, col_values[ellipsis_idx])
      audit_reasons <- c(
        audit_reasons,
        rep(
          paste0("Ellipsis marker detected in ", col_name),
          length(ellipsis_idx)
        )
      )
    }
  }

  audit_trail <- if (length(audit_row_ids) == 0) {
    empty_audit
  } else {
    tibble::tibble(
      row_id = audit_row_ids,
      field = audit_fields,
      step = rep("detect_truncated_compound", length(audit_row_ids)),
      original_value = audit_originals,
      new_value = audit_originals,
      reason = audit_reasons
    )
  }

  list(
    cleaned_data = df_result,
    audit_trail = audit_trail
  )
}

bare_formula_regex <- function() {
  elements <- c(
    "He",
    "Li",
    "Be",
    "Ne",
    "Na",
    "Mg",
    "Al",
    "Si",
    "Cl",
    "Ar",
    "Ca",
    "Sc",
    "Ti",
    "Cr",
    "Mn",
    "Fe",
    "Co",
    "Ni",
    "Cu",
    "Zn",
    "Ga",
    "Ge",
    "As",
    "Se",
    "Br",
    "Kr",
    "Rb",
    "Sr",
    "Zr",
    "Nb",
    "Mo",
    "Tc",
    "Ru",
    "Rh",
    "Pd",
    "Ag",
    "Cd",
    "In",
    "Sn",
    "Sb",
    "Te",
    "Xe",
    "Cs",
    "Ba",
    "La",
    "Ce",
    "Pr",
    "Nd",
    "Pm",
    "Sm",
    "Eu",
    "Gd",
    "Tb",
    "Dy",
    "Ho",
    "Er",
    "Tm",
    "Yb",
    "Lu",
    "Hf",
    "Ta",
    "Re",
    "Os",
    "Ir",
    "Pt",
    "Au",
    "Hg",
    "Tl",
    "Pb",
    "Bi",
    "Po",
    "At",
    "Rn",
    "Fr",
    "Ra",
    "Ac",
    "Th",
    "Pa",
    "Np",
    "Pu",
    "Am",
    "Cm",
    "Bk",
    "Cf",
    "Es",
    "Fm",
    "Md",
    "No",
    "Lr",
    "Rf",
    "Db",
    "Sg",
    "Bh",
    "Hs",
    "Mt",
    "Ds",
    "Rg",
    "Cn",
    "Nh",
    "Fl",
    "Mc",
    "Lv",
    "Ts",
    "Og",
    "H",
    "B",
    "C",
    "N",
    "O",
    "F",
    "P",
    "S",
    "K",
    "V",
    "I",
    "Y",
    "W",
    "U"
  )
  element_chunk <- paste0("(?:", paste(elements, collapse = "|"), ")\\d*")
  group_chunk <- paste0(
    "(?:\\((?:",
    element_chunk,
    ")+\\)\\d*|",
    "\\[(?:",
    element_chunk,
    ")+\\]\\d*)"
  )
  paste0("^(?:", element_chunk, "|", group_chunk, ")+(?:[+-]\\d*)?$")
}

known_isotope_shortcode_mask <- function(values, isotope_lookup = NULL) {
  if (is.null(isotope_lookup)) {
    return(rep(FALSE, length(values)))
  }

  lookup_df <- if (is.data.frame(isotope_lookup)) isotope_lookup else isotope_lookup$lookup
  if (is.null(lookup_df) || nrow(lookup_df) == 0 || !"shortcode" %in% names(lookup_df)) {
    return(rep(FALSE, length(values)))
  }

  shortcodes <- unique(tolower(stats::na.omit(lookup_df$shortcode)))
  if (length(shortcodes) == 0) {
    return(rep(FALSE, length(values)))
  }

  normalized_values <- tolower(as.character(values)) |>
    stringr::str_remove_all("[\\s.-]+")

  !is.na(normalized_values) & normalized_values %in% shortcodes
}

#' Detect bare molecular formulas
#'
#' Uses an element-token regex to identify bare molecular formulas (H2O, NaCl, CuSO4).
#' Bare formulas are blocked because they lack chemical context needed for curation.
#' Detected formulas are moved to `formula_blocked_{col}` columns and name set to NA.
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @param isotope_lookup Optional isotope lookup from [load_isotope_lookup()]. Known
#'   isotope shortcodes are not blocked as bare formulas.
#' @return List with cleaned_data and audit_trail
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("H2O", "acetone", "NaCl"))
#' detect_bare_formulas(df, c("chemical_name"))
#' @export
detect_bare_formulas <- function(df, name_cols, isotope_lookup = NULL) {
  # Initialize result
  df_result <- df
  audit_rows <- list()

  # Add cleaning_flag column if it doesn't exist
  if (!"cleaning_flag" %in% names(df_result)) {
    df_result$cleaning_flag <- NA_character_
  }

  # Pre-allocate audit vectors
  audit_row_ids <- integer()
  audit_fields <- character()
  audit_originals <- character()
  audit_blocked_cols <- character()

  # Get row IDs (use original_row_id if available)
  row_ids <- if ("original_row_id" %in% names(df_result)) {
    df_result$original_row_id
  } else {
    seq_len(nrow(df_result))
  }

  # Pre-compile the full formula regex once
  full_formula_regex <- bare_formula_regex()

  # Process each name column (vectorized per column)
  for (col_name in name_cols) {
    # Create formula_blocked column if it doesn't exist
    blocked_col_name <- paste0("formula_blocked_", col_name)
    if (!blocked_col_name %in% names(df_result)) {
      df_result[[blocked_col_name]] <- NA_character_
    }

    col_values <- df[[col_name]]

    # Skip entirely NA columns
    if (all(is.na(col_values))) {
      next
    }

    # Vectorized cleaning: remove spaces and dots
    cleaned_for_test <- col_values %>%
      stringr::str_remove_all("\\s+") %>%
      stringr::str_remove_all("\\.")

    # Vectorized heuristic checks
    has_word_pattern <- stringr::str_detect(col_values, "[a-z]{2}")
    has_word_pattern[is.na(has_word_pattern)] <- FALSE

    is_all_uppercase_no_digits <- stringr::str_detect(col_values, "^[A-Z]+$")
    is_all_uppercase_no_digits[is.na(is_all_uppercase_no_digits)] <- FALSE

    # Vectorized formula detection (only on candidates that pass heuristics)
    candidates <- which(!is.na(col_values) & !has_word_pattern & !is_all_uppercase_no_digits)

    is_bare_formula <- rep(FALSE, length(col_values))
    if (length(candidates) > 0) {
      is_bare_formula[candidates] <- stringr::str_detect(
        cleaned_for_test[candidates],
        full_formula_regex
      )
      is_bare_formula[is.na(is_bare_formula)] <- FALSE
    }

    known_isotope_shortcode <- known_isotope_shortcode_mask(col_values, isotope_lookup)
    is_bare_formula[known_isotope_shortcode] <- FALSE

    # Get indices of bare formulas
    bare_formula_idx <- which(is_bare_formula)

    if (length(bare_formula_idx) > 0) {
      # Vectorized assignment
      df_result$cleaning_flag[bare_formula_idx] <- "BLOCK: bare formula"
      df_result[[blocked_col_name]][bare_formula_idx] <- col_values[bare_formula_idx]
      df_result[[col_name]][bare_formula_idx] <- NA_character_

      # Collect audit entries
      audit_row_ids <- c(audit_row_ids, as.integer(row_ids[bare_formula_idx]))
      audit_fields <- c(audit_fields, rep(col_name, length(bare_formula_idx)))
      audit_originals <- c(audit_originals, col_values[bare_formula_idx])
      audit_blocked_cols <- c(audit_blocked_cols, rep(blocked_col_name, length(bare_formula_idx)))
    }
  }

  # Build single audit tibble from vectors
  audit_trail <- if (length(audit_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = audit_row_ids,
      field = audit_fields,
      step = rep("detect_bare_formula", length(audit_row_ids)),
      original_value = audit_originals,
      new_value = rep("[NA]", length(audit_row_ids)),
      reason = paste0("Bare molecular formula detected in ", audit_fields, "; preserved in ", audit_blocked_cols)
    )
  }

  list(
    cleaned_data = df_result,
    audit_trail = audit_trail
  )
}

#' Flag rows matching reference list entries
#'
#' Two-pass matching: exact match first (tolower comparison), then substring match.
#' Only active=TRUE reference entries are matched against.
#' Match type and source are recorded in audit trail.
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @param reference_list Tibble with columns: term, source, active
#' @param flag_type Either "warning" or "blocking"
#' @param flag_label Human-readable label for the flag (e.g., "functional category")
#' @return List with cleaned_data and audit_trail
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("plasticizer", "dibutyl phthalate plasticizer"))
#' ref <- tibble::tibble(term = "plasticizer", source = "app_default", active = TRUE)
#' flag_reference_matches(df, c("chemical_name"), ref, "warning", "functional category")
#' @export
flag_reference_matches <- function(df, name_cols, reference_list, flag_type, flag_label) {
  dedup_cols <- intersect(c(name_cols, "cleaning_flag"), names(df))
  if (nrow(df) == 0 || length(dedup_cols) == 0) {
    return(.flag_reference_matches_direct(df, name_cols, reference_list, flag_type, flag_label))
  }

  step_fn <- function(df_in, name_cols_inner, reference_list_inner, flag_type_inner, flag_label_inner) {
    .flag_reference_matches_direct(
      df_in,
      name_cols_inner,
      reference_list_inner,
      flag_type_inner,
      flag_label_inner
    )
  }

  dedup_step(
    step_fn,
    df,
    name_cols,
    reference_list,
    flag_type,
    flag_label,
    dedup_cols = dedup_cols
  )
}

.flag_reference_matches_direct <- function(df, name_cols, reference_list, flag_type, flag_label) {
  # Initialize result
  df_result <- df

  # Add cleaning_flag column if it doesn't exist
  if (!"cleaning_flag" %in% names(df_result)) {
    df_result$cleaning_flag <- NA_character_
  }

  reference_type <- reference_list_type_from_label(flag_label)

  # Filter to active entries only
  active_refs <- normalize_reference_list_tbl(reference_list, reference_type) %>%
    dplyr::filter(active)

  # Skip if no active references
  if (nrow(active_refs) == 0) {
    return(list(
      cleaned_data = df_result,
      audit_trail = tibble::tibble(
        row_id = integer(),
        field = character(),
        step = character(),
        original_value = character(),
        new_value = character(),
        reason = character()
      )
    ))
  }

  validation <- validate_reference_list_patterns(active_refs, reference_type)
  errors <- validation$severity == "error"
  if (any(errors)) {
    stop(paste(validation$message[errors], collapse = " "), call. = FALSE)
  }

  # Determine flag prefix
  flag_prefix <- if (flag_type == "blocking") "BLOCK" else "WARN"

  # Pre-compile all regex patterns ONCE (outside all loops) - fixes O(rows*terms) compilation
  exact_ref_indices <- which(active_refs$match_mode %in% c("literal_exact", "literal_word"))
  exact_patterns_lower <- tolower(active_refs$pattern[exact_ref_indices])
  compiled_patterns <- lapply(seq_len(nrow(active_refs)), function(i) {
    pattern <- active_refs$pattern[i]
    match_mode <- active_refs$match_mode[i]

    if (identical(match_mode, "literal_exact")) {
      return(NULL)
    }
    if (identical(match_mode, "regex")) {
      return(stringr::regex(pattern, ignore_case = TRUE))
    }

    escaped_pattern <- stringr::str_replace_all(pattern, "([\\\\/.\\[\\](){}|?+*^$])", "\\\\\\1")
    stringr::regex(paste0("\\b", escaped_pattern, "\\b"), ignore_case = TRUE)
  })

  # Pre-allocate audit trail vectors (avoids O(n^2) growing-list pattern)
  audit_row_ids <- integer()
  audit_fields <- character()
  audit_steps <- character()
  audit_originals <- character()
  audit_news <- character()
  audit_reasons <- character()

  # Track which rows already have a flag. Blocking rules may supersede warnings.
  flag_populated <- !is.na(df_result$cleaning_flag) & df_result$cleaning_flag != ""
  already_flagged <- if (identical(flag_type, "blocking")) {
    flag_populated & startsWith(df_result$cleaning_flag, "BLOCK:")
  } else {
    flag_populated
  }

  # Process each name column
  for (col_name in name_cols) {
    col_values <- df_result[[col_name]]
    # Built-in disclosure patterns suppress that field at lookup time.
    # Blocking the whole row would also suppress independent CAS evidence.
    disclosure <- if (identical(reference_type, "block_patterns")) is_disclosure_name(col_values)
    col_values_lower <- tolower(trimws(col_values))

    # Get row IDs (use original_row_id if available)
    row_ids <- if ("original_row_id" %in% names(df_result)) {
      df_result$original_row_id
    } else {
      seq_len(nrow(df_result))
    }

    # === PASS 1: Exact match (vectorized via match()) ===
    exact_match_idx <- match(col_values_lower, exact_patterns_lower)
    has_exact_match <- if (length(exact_ref_indices) > 0) {
      !is.na(exact_match_idx) & !already_flagged & !is.na(col_values)
    } else {
      rep(FALSE, length(col_values))
    }

    if (any(has_exact_match)) {
      matched_indices <- which(has_exact_match)
      ref_indices <- exact_ref_indices[exact_match_idx[matched_indices]]

      # Set flags (vectorized assignment)
      df_result$cleaning_flag[matched_indices] <- paste0(flag_prefix, ": ", flag_label, " [exact]")
      already_flagged[matched_indices] <- TRUE

      # Build audit entries (vectorized append)
      audit_row_ids <- c(audit_row_ids, as.integer(row_ids[matched_indices]))
      audit_fields <- c(audit_fields, rep(col_name, length(matched_indices)))
      audit_steps <- c(audit_steps, rep(paste0("flag_", flag_type), length(matched_indices)))
      audit_originals <- c(audit_originals, col_values[matched_indices])
      audit_news <- c(audit_news, df_result$cleaning_flag[matched_indices])
      audit_reasons <- c(
        audit_reasons,
        paste0(
          "Matched '",
          active_refs$term[ref_indices],
          "' (source: ",
          active_refs$source[ref_indices],
          ", match type: exact) in ",
          col_name
        )
      )
    }

    # === PASS 2: Substring match (loop over terms, vectorized str_detect per term) ===
    # Only check rows that aren't already flagged and have non-NA values
    candidates <- which(!already_flagged & !is.na(col_values))

    if (length(candidates) > 0) {
      for (ref_idx in seq_along(compiled_patterns)) {
        if (is.null(compiled_patterns[[ref_idx]])) {
          next
        }

        # Skip if no candidates left
        if (length(candidates) == 0) {
          break
        }

        # Vectorized str_detect over candidate rows (no per-row regex compilation)
        candidate_values <- col_values[candidates]
        matches <- stringr::str_detect(candidate_values, compiled_patterns[[ref_idx]])
        matches[is.na(matches)] <- FALSE

        if (!is.null(disclosure) && active_refs$source[ref_idx] %in% "app_default") {
          matches <- matches & !disclosure[candidates]
        }

        if (any(matches)) {
          matched_positions <- candidates[matches]

          # Set flags
          df_result$cleaning_flag[matched_positions] <- paste0(flag_prefix, ": ", flag_label, " [substring]")
          already_flagged[matched_positions] <- TRUE

          # Build audit entries
          audit_row_ids <- c(audit_row_ids, as.integer(row_ids[matched_positions]))
          audit_fields <- c(audit_fields, rep(col_name, length(matched_positions)))
          audit_steps <- c(audit_steps, rep(paste0("flag_", flag_type), length(matched_positions)))
          audit_originals <- c(audit_originals, col_values[matched_positions])
          audit_news <- c(audit_news, df_result$cleaning_flag[matched_positions])
          match_reason <- paste0(
            "Matched '",
            active_refs$term[ref_idx],
            "' (source: ",
            active_refs$source[ref_idx],
            ", match type: substring) in ",
            col_name
          )
          audit_reasons <- c(
            audit_reasons,
            rep(match_reason, length(matched_positions))
          )

          # Remove matched rows from candidates (shrinks search space)
          candidates <- candidates[!matches]
        }
      }
    }
  }

  # Build audit trail from vectors (single tibble construction - O(1) vs O(n) bind_rows)
  audit_trail <- if (length(audit_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = audit_row_ids,
      field = audit_fields,
      step = audit_steps,
      original_value = audit_originals,
      new_value = audit_news,
      reason = audit_reasons
    )
  }

  list(
    cleaned_data = df_result,
    audit_trail = audit_trail
  )
}

#' Detect non-ASCII characters in a character vector
#'
#' Helper function that scans a character vector for non-ASCII characters.
#' Returns a list of unique non-ASCII characters with their Unicode codepoints
#' and occurrence counts.
#'
#' @param x Character vector to scan
#' @return Named list keyed by "U+XXXX" with elements: char, codepoint, count
#' @export
detect_non_ascii_chars <- function(x) {
  # Handle NA and empty vectors
  if (length(x) == 0 || all(is.na(x))) {
    return(list())
  }

  # Remove NAs for processing
  x_clean <- x[!is.na(x)]

  # Find all non-ASCII characters
  non_ascii_list <- list()

  for (val in x_clean) {
    # Check if value contains non-ASCII
    if (grepl("[^\x01-\x7F]", val)) {
      # Extract individual characters
      chars <- strsplit(val, "")[[1]]

      for (char in chars) {
        # Check if this character is non-ASCII
        if (grepl("[^\x01-\x7F]", char)) {
          # Get codepoint
          codepoint_int <- utf8ToInt(char)
          codepoint_str <- sprintf("U+%04X", codepoint_int)

          # Add or increment count
          if (codepoint_str %in% names(non_ascii_list)) {
            non_ascii_list[[codepoint_str]]$count <- non_ascii_list[[codepoint_str]]$count + 1
          } else {
            non_ascii_list[[codepoint_str]] <- list(
              char = char,
              codepoint = codepoint_str,
              count = 1
            )
          }
        }
      }
    }
  }

  return(non_ascii_list)
}

#' Perform post-curation Unicode QC (read-only detection)
#'
#' Scans a dataframe for non-ASCII characters without modifying the data.
#' This is a QC function for post-curation detection of Unicode that may
#' not have been handled by clean_unicode.
#'
#' Returns a report of:
#' - How many rows contain non-ASCII characters
#' - Which row indices have non-ASCII
#' - What specific Unicode characters were found (with codepoints and counts)
#'
#' @param df Dataframe to scan (typically post-curation resolution_state)
#' @param skip_cols Optional column names to leave out, such as untagged source columns that the
#'   cleaning step keeps as written.
#' @return List with: rows_with_non_ascii (integer), row_indices (integer vector),
#'   unhandled_chars (named list keyed by "U+XXXX")
#'
#' @examples
#' df <- tibble::tibble(name = c("acetone", "\u03B1-tocopherol"))
#' result <- perform_unicode_qc(df)
#' result$rows_with_non_ascii  # => 1
#' result$row_indices  # => c(2)
#' result$unhandled_chars[["U+03B1"]]$count  # => 1
#' @export
perform_unicode_qc <- function(df, skip_cols = NULL) {
  # Handle empty dataframe
  if (nrow(df) == 0 || ncol(df) == 0) {
    return(list(
      rows_with_non_ascii = 0,
      row_indices = integer(),
      unhandled_chars = list()
    ))
  }

  # Get character columns
  char_cols <- setdiff(names(df)[sapply(df, is.character)], skip_cols)

  # Handle no character columns
  if (length(char_cols) == 0) {
    return(list(
      rows_with_non_ascii = 0,
      row_indices = integer(),
      unhandled_chars = list()
    ))
  }

  # Track rows with non-ASCII
  rows_with_issues <- integer()
  all_non_ascii_chars <- list()
  non_ascii_pattern <- "[^\x01-\x7F]"

  # Scan each character column. grepl() is FALSE for NA cells.
  for (col_name in char_cols) {
    col_data <- df[[col_name]]
    if (length(col_data) >= 1000L && .Call(C_column_profile, col_data, FALSE) >= 0L) {
      next
    }
    hit_rows <- unname(grep(non_ascii_pattern, col_data))
    if (length(hit_rows) == 0) {
      next
    }
    rows_with_issues <- union(rows_with_issues, hit_rows)

    # Split only the hit cells, keeping cell order and in-cell order
    chars <- unlist(strsplit(col_data[hit_rows], ""), use.names = FALSE)
    chars <- chars[grepl(non_ascii_pattern, chars)]
    uchars <- unique(chars)
    ucodes <- sprintf("U+%04X", vapply(uchars, utf8ToInt, integer(1), USE.NAMES = FALSE))
    codepoints <- ucodes[match(chars, uchars)]

    # Merge into all_non_ascii_chars in first-occurrence order (accumulating counts)
    keys <- unique(codepoints)
    counts <- as.numeric(tabulate(match(codepoints, keys), length(keys)))
    first_pos <- match(keys, codepoints)
    for (i in seq_along(keys)) {
      key <- keys[i]
      if (key %in% names(all_non_ascii_chars)) {
        all_non_ascii_chars[[key]]$count <- all_non_ascii_chars[[key]]$count + counts[i]
      } else {
        all_non_ascii_chars[[key]] <- list(
          char = chars[first_pos[i]],
          codepoint = key,
          count = counts[i]
        )
      }
    }
  }

  all_non_ascii_chars <- Filter(
    function(info) !info$char %in% names(unicode_map),
    all_non_ascii_chars
  )

  # Return result
  list(
    rows_with_non_ascii = length(rows_with_issues),
    row_indices = sort(rows_with_issues),
    unhandled_chars = all_non_ascii_chars
  )
}

#' Run complete cleaning pipeline with audit trail tracking
#'
#' Orchestrates multiple cleaning steps:
#' 0. Row lineage injection (always)
#' 1. Unicode to ASCII conversion
#' 2. Whitespace and punctuation artifact stripping
#' 3. CAS normalization (if tag_map provided)
#' 4. CAS rescue from text (if tag_map provided)
#' 5. Multi-CAS detection (if tag_map provided)
#'
#' Each step generates an audit trail. Final audit trail combines all changes.
#'
#' @param df Dataframe to clean
#' @param tag_map Optional named list mapping column names to types ("CASRN", "Name", "Other").
#'   "Synonym" columns are left as-is (see [format_synonyms()]).
#' @param reference_lists Optional list of reference data (unused in Phase 11, reserved for future)
#' @param use_dedup Logical. When TRUE (default), uses dedup_step() wrappers
#'   and pre-check predicates for performance optimization. Set to FALSE for
#'   benchmark comparison against the non-dedup baseline path.
#' @param mask Optional named list of logicals switching cleaning steps on or off
#'   (`unicode`, `whitespace`, `cas`, `names`, `synonyms`, `isotopes`, `multi`, `chiral`,
#'   `truncated`, `bare_formula`, `reference_flags`). Missing entries use the defaults.
#' @param unicode_cols Optional column names for the Unicode-to-ASCII step. `NULL` (default)
#'   converts every character column. The app and [curate_headless()] pass the tagged columns,
#'   so untagged columns such as site or sample IDs keep the source text.
#' @return List with cleaned_data (tibble), audit_trail (tibble), and new_tags (list)
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("  acetone  ", "cafe\u0301"))
#' result <- run_cleaning_pipeline(df)
#' result$cleaned_data  # => tibble with cleaned values
#' result$audit_trail   # => tibble with change records
#'
#' # With CAS processing
#' df <- tibble::tibble(cas = c("67641", "no cas"), name = c("acetone", "ethanol 64-17-5"))
#' tag_map <- list(cas = "CASRN", name = "Name")
#' result <- run_cleaning_pipeline(df, tag_map)
#' result$new_tags  # => list(cas_extract_name = "CASRN")
#' @export
run_cleaning_pipeline <- function(
  df,
  tag_map = NULL,
  reference_lists = NULL,
  use_dedup = TRUE,
  mask = NULL,
  unicode_cols = NULL
) {
  run_cleaning_pipeline_masked(
    df = df,
    tag_map = tag_map,
    reference_lists = reference_lists,
    mask = mask,
    use_dedup = use_dedup,
    respect_prechecks = TRUE,
    unicode_cols = unicode_cols
  )
}

default_cleaning_step_mask <- function() {
  list(
    unicode = TRUE,
    whitespace = TRUE,
    cas = TRUE,
    names = TRUE,
    synonyms = TRUE,
    isotopes = TRUE,
    multi = TRUE,
    chiral = TRUE,
    truncated = TRUE,
    bare_formula = FALSE,
    reference_flags = FALSE
  )
}

normalize_cleaning_step_mask <- function(mask = NULL) {
  normalized <- default_cleaning_step_mask()
  if (is.null(mask)) {
    return(normalized)
  }

  for (key in intersect(names(normalized), names(mask))) {
    normalized[[key]] <- isTRUE(mask[[key]])
  }

  normalized
}

# Character columns the Unicode-to-ASCII step converts: the named ones, or all when none are named.
unicode_step_columns <- function(df, cols = NULL) {
  char_cols <- names(df)[vapply(df, is.character, logical(1))]
  if (is.null(cols)) char_cols else intersect(char_cols, cols)
}

rows_all_empty <- function(df, cols) {
  if (length(cols) == 0 || nrow(df) == 0) {
    return(rep(TRUE, nrow(df)))
  }

  has_value <- Reduce(
    `|`,
    lapply(cols, function(col) {
      value <- df[[col]]
      !is.na(value) & nzchar(trimws(as.character(value)))
    })
  )
  !has_value
}

run_cleaning_pipeline_masked <- function(
  df,
  tag_map = NULL,
  reference_lists = NULL,
  mask = NULL,
  use_dedup = TRUE,
  respect_prechecks = TRUE,
  unicode_cols = NULL
) {
  mask <- normalize_cleaning_step_mask(mask)
  reference_lists <- reference_lists %||% list()

  run_step <- function(step_fn, df_in, ..., dedup_cols = character()) {
    dedup_cols <- intersect(dedup_cols, names(df_in))
    if (isTRUE(use_dedup) && length(dedup_cols) > 0) {
      dedup_step(step_fn, df_in, ..., dedup_cols = dedup_cols)
    } else {
      step_fn(df_in, ...)
    }
  }

  audit_parts <- list()
  new_tags <- list()
  df_work <- inject_row_lineage(df)

  # Mappings such as the degree sign -> "deg " can leave stray spaces, and the
  # whitespace step may be masked off, so collapse space runs (including spaces
  # left at a line end) in the cells this step changed. Line breaks and tabs stay.
  clean_unicode_cells <- function(x) {
    out <- clean_unicode(x)
    changed <- which(!is.na(x) & out != x)
    spaced <- gsub(" {2,}", " ", out[changed])
    out[changed] <- trimws(gsub(" +(?=\r?\n)", "", spaced, perl = TRUE), whitespace = "[ ]")
    out
  }

  unicode_targets <- unicode_step_columns(df_work, unicode_cols)
  unicode_step_fn <- function(df_in, ...) {
    df_out <- df_in %>%
      dplyr::mutate(dplyr::across(tidyselect::all_of(unicode_targets), clean_unicode_cells))
    audit <- build_audit_trail(df_in, df_out, "unicode_to_ascii", function(field) {
      paste0("Convert unicode characters to ASCII equivalents (and collapse resulting spaces) in ", field)
    })
    list(cleaned_data = df_out, audit_trail = audit)
  }

  unicode_needed <- !isTRUE(respect_prechecks) || precheck_unicode_to_ascii(df_work, unicode_targets)$should_run
  if (mask$unicode && length(unicode_targets) && unicode_needed) {
    unicode_result <- run_step(
      unicode_step_fn,
      df_work,
      dedup_cols = unicode_targets
    )
    df_work <- unicode_result$cleaned_data
    audit_parts[[length(audit_parts) + 1]] <- unicode_result$audit_trail
  }

  trim_step_fn <- function(df_in, ...) {
    df_out <- df_in %>%
      dplyr::mutate(dplyr::across(tidyselect::where(is.character), clean_text_field))
    audit <- build_audit_trail(df_in, df_out, "trim_whitespace_punctuation", function(field) {
      paste0("Strip leading/trailing whitespace and punctuation artifacts from ", field)
    })
    list(cleaned_data = df_out, audit_trail = audit)
  }

  # The UI estimates changes separately. Here the trim itself is cheaper than a dry run.
  if (mask$whitespace) {
    trim_result <- run_step(
      trim_step_fn,
      df_work,
      dedup_cols = names(df_work)[vapply(df_work, is.character, logical(1))]
    )
    df_work <- trim_result$cleaned_data
    audit_parts[[length(audit_parts) + 1]] <- trim_result$audit_trail
  }

  if (!is.null(tag_map)) {
    if (is.list(tag_map)) {
      tag_map <- unlist(tag_map, use.names = TRUE)
    }
    # Synonym lists are lookup evidence, not cleaning targets: rescuing "CAS" out
    # of a "a; 71-43-2; b" cell would break the list and add a CASRN column.
    tag_map <- tag_map[tag_map != "Synonym"]

    cas_cols <- names(tag_map)[tag_map == "CASRN"]
    should_run_cas <- mask$cas && length(cas_cols) > 0
    if (should_run_cas && isTRUE(respect_prechecks)) {
      should_run_cas <- precheck_normalize_cas(df_work, tag_map)$should_run
    }
    if (should_run_cas) {
      cas_result <- run_step(normalize_cas_fields, df_work, tag_map, dedup_cols = cas_cols)
      df_work <- cas_result$cleaned_data
      audit_parts[[length(audit_parts) + 1]] <- cas_result$audit_trail
      new_tags <- c(new_tags, cas_result$new_tags %||% list())
    }

    tag_map_after_cas <- c(tag_map, new_tags)
    rescue_result <- rescue_cas_from_text(df_work, tag_map_after_cas)
    df_work <- rescue_result$cleaned_data
    audit_parts[[length(audit_parts) + 1]] <- rescue_result$audit_trail
    new_tags <- c(new_tags, rescue_result$new_tags)

    tag_map_updated <- c(tag_map, new_tags)
    df_work <- detect_multi_cas(df_work, tag_map_updated)

    name_cols <- names(tag_map)[tag_map == "Name"]
    if (length(name_cols) > 0) {
      if (mask$names) {
        # Before pass 1, which strips "(total)"-style enclosures.
        qualifier_result <- flag_measurement_qualifier(df_work, name_cols)
        df_work <- qualifier_result$cleaned_data
        audit_parts[[length(audit_parts) + 1]] <- qualifier_result$audit_trail

        should_run_name_pass1 <- TRUE
        if (isTRUE(respect_prechecks)) {
          should_run_name_pass1 <- precheck_name_cleaning(df_work, name_cols)$should_run
        }

        if (should_run_name_pass1) {
          name_chain_pass1 <- function(df_in, name_cols_inner, reference_lists_inner) {
            local_audits <- list()

            # Preserve disclosure text and source prefixes before generic
            # cleaning can remove words or turn a placeholder into a query.
            df_name <- df_in
            preserve <- lapply(df_in[name_cols_inner], function(x) {
              which(is_disclosure_name(x) | grepl(source_prefix_pattern, x, perl = TRUE))
            })
            for (col in name_cols_inner) {
              df_name[[col]][preserve[[col]]] <- NA_character_
            }
            chiral_result <- protect_chiral_designations(df_name, name_cols_inner)
            df_name <- chiral_result$cleaned_data
            local_audits[[length(local_audits) + 1]] <- chiral_result$audit_trail

            enclosure_result <- strip_terminal_enclosures(df_name, name_cols_inner)
            df_name <- enclosure_result$cleaned_data
            local_audits[[length(local_audits) + 1]] <- enclosure_result$audit_trail

            unspec_result <- strip_terminal_unspecified(df_name, name_cols_inner)
            df_name <- unspec_result$cleaned_data
            local_audits[[length(local_audits) + 1]] <- unspec_result$audit_trail

            if (!is.null(reference_lists_inner$strip_terms)) {
              # Leave purity, technical labels and salt families to contextual cleaning.
              terms <- reference_lists_inner$strip_terms
              redundant <- terms$source %in%
                "app_default" &
                terms$term %in%
                  c("pure", "purified", "chemical", "technical", "grade", "and its salts", "and its \\w+ salts")
              strip_ref_result <- apply_strip_terms(
                df_name,
                name_cols_inner,
                terms[!redundant, , drop = FALSE],
                protect = TRUE
              )
              df_name <- strip_ref_result$cleaned_data
              local_audits[[length(local_audits) + 1]] <- strip_ref_result$audit_trail
            }

            df_name <- df_name %>%
              dplyr::mutate(dplyr::across(
                dplyr::all_of(name_cols_inner),
                ~ {
                  .x %>%
                    stringr::str_squish() %>%
                    stringr::str_remove("\\(\\s*\\)\\s*$") %>%
                    stringr::str_trim() %>%
                    stringr::str_remove("(?<![0-9,(\\[][EZRS][)\\]])[,;*_-][,;*_ -]*$") %>%
                    stringr::str_trim()
                }
              ))

            # Purity may become visible only after a custom label is gone.
            quality_result <- strip_quality_adjectives(df_name, name_cols_inner)
            df_name <- quality_result$cleaned_data
            local_audits[[length(local_audits) + 1]] <- quality_result$audit_trail

            enclosure_result2 <- strip_terminal_enclosures(df_name, name_cols_inner)
            df_name <- enclosure_result2$cleaned_data
            local_audits[[length(local_audits) + 1]] <- enclosure_result2$audit_trail

            for (col in name_cols_inner) {
              idx <- preserve[[col]]
              df_name[[col]][idx] <- df_in[[col]][idx]
            }

            list(
              cleaned_data = df_name,
              audit_trail = dplyr::bind_rows(local_audits),
              new_tags = enclosure_result$new_tags
            )
          }

          pass1_result <- run_step(
            name_chain_pass1,
            df_work,
            name_cols,
            reference_lists,
            dedup_cols = c(name_cols, paste0("formula_extract_", name_cols), "cleaning_flag")
          )
          df_work <- pass1_result$cleaned_data
          audit_parts[[length(audit_parts) + 1]] <- pass1_result$audit_trail

          pass1_new_tags <- pass1_result$new_tags %||% list()
          new_tags <- c(new_tags, pass1_new_tags)
          tag_map_updated <- c(tag_map_updated, pass1_new_tags)
        }

        if (mask$synonyms) {
          synonym_result <- split_synonyms(df_work, name_cols, tag_map_updated)
          df_work <- synonym_result$cleaned_data
          audit_parts[[length(audit_parts) + 1]] <- synonym_result$audit_trail
        }

        df_work <- df_work %>%
          dplyr::mutate(dplyr::across(
            dplyr::all_of(name_cols),
            ~ {
              .x %>%
                stringr::str_squish() %>%
                stringr::str_remove_all("\\(\\s*\\)") %>%
                stringr::str_trim()
            }
          ))

        # Keep CAS-only rows (including CAS rescued out of a name) for CAS search.
        tag_vec <- unlist(tag_map_updated, use.names = TRUE)
        id_cols <- intersect(c(name_cols, names(tag_vec)[tag_vec == "CASRN"]), names(df_work))
        df_work <- df_work[!rows_all_empty(df_work, id_cols), , drop = FALSE]
      }

      run_isotope <- mask$isotopes
      run_multi <- mask$multi
      run_chiral <- mask$chiral

      if (isTRUE(respect_prechecks)) {
        isotope_lookup_val <- reference_lists$isotope_lookup
        if (run_isotope && !is.null(isotope_lookup_val)) {
          # Modern lookups use expansion itself as the precheck. Only legacy
          # shortcode tables have a separate, cheaper predicate.
          lookup <- if (is.data.frame(isotope_lookup_val)) isotope_lookup_val else isotope_lookup_val$lookup
          if (!all(c("symbol", "mass") %in% names(lookup))) {
            run_isotope <- precheck_isotope_shortcodes(df_work, name_cols, isotope_lookup_val)$should_run
          }
        }
        if (run_multi) {
          run_multi <- precheck_multi_analyte(df_work, name_cols)$should_run
        }
        if (run_chiral) {
          run_chiral <- precheck_chiral_restore(df_work, name_cols)$should_run
        }
      }

      if (run_isotope || run_multi || run_chiral) {
        name_chain_pass2 <- function(
          df_in,
          name_cols_inner,
          isotope_lookup_inner,
          run_isotope_inner,
          run_multi_inner,
          run_chiral_inner
        ) {
          local_audits <- list()
          df_name <- df_in

          if (run_isotope_inner) {
            isotope_result <- expand_isotope_shortcodes(df_name, name_cols_inner, isotope_lookup_inner)
            # A skipped precheck used to leave the schema alone when there were
            # no matches. Keep warning-only changes such as unat.
            if (
              isTRUE(respect_prechecks) &&
                !is.null(isotope_lookup_inner) &&
                !"cleaning_flag" %in% names(df_name) &&
                all(is.na(isotope_result$cleaned_data$cleaning_flag))
            ) {
              isotope_result$cleaned_data$cleaning_flag <- NULL
            }
            df_name <- isotope_result$cleaned_data
            local_audits[[length(local_audits) + 1]] <- isotope_result$audit_trail
          }

          if (run_multi_inner) {
            multi_result <- flag_multi_analyte(df_name, name_cols_inner)
            df_name <- multi_result$cleaned_data
            local_audits[[length(local_audits) + 1]] <- multi_result$audit_trail
          }

          if (run_chiral_inner) {
            chiral_restore_result <- restore_chiral_designations(df_name, name_cols_inner)
            df_name <- chiral_restore_result$cleaned_data
            local_audits[[length(local_audits) + 1]] <- chiral_restore_result$audit_trail
          }

          list(cleaned_data = df_name, audit_trail = dplyr::bind_rows(local_audits))
        }

        pass2_result <- run_step(
          name_chain_pass2,
          df_work,
          name_cols,
          reference_lists$isotope_lookup,
          run_isotope,
          run_multi,
          run_chiral,
          dedup_cols = c(name_cols, "cleaning_flag")
        )
        df_work <- pass2_result$cleaned_data
        audit_parts[[length(audit_parts) + 1]] <- pass2_result$audit_trail
      }

      if (mask$truncated) {
        truncated_result <- detect_truncated_compound_names(df_work, name_cols)
        df_work <- truncated_result$cleaned_data
        audit_parts[[length(audit_parts) + 1]] <- truncated_result$audit_trail
      }

      if (mask$bare_formula) {
        formula_result <- detect_bare_formulas(df_work, name_cols, reference_lists$isotope_lookup)
        df_work <- formula_result$cleaned_data
        audit_parts[[length(audit_parts) + 1]] <- formula_result$audit_trail
      }

      if (mask$reference_flags && !is.null(reference_lists)) {
        func_cats <- reference_lists$functional_categories
        if (!is.null(func_cats) && nrow(func_cats) > 0) {
          func_result <- flag_reference_matches(df_work, name_cols, func_cats, "warning", "functional category")
          df_work <- func_result$cleaned_data
          audit_parts[[length(audit_parts) + 1]] <- func_result$audit_trail
        }

        stop_words <- reference_lists$stop_words
        if (!is.null(stop_words) && nrow(stop_words) > 0) {
          stop_result <- flag_reference_matches(df_work, name_cols, stop_words, "warning", "stop word")
          df_work <- stop_result$cleaned_data
          audit_parts[[length(audit_parts) + 1]] <- stop_result$audit_trail
        }

        block_pats <- reference_lists$block_patterns
        if (!is.null(block_pats) && nrow(block_pats) > 0) {
          block_result <- flag_reference_matches(df_work, name_cols, block_pats, "blocking", "block pattern")
          df_work <- block_result$cleaned_data
          audit_parts[[length(audit_parts) + 1]] <- block_result$audit_trail
        }
      }
    }
  }

  audit_trail <- if (length(audit_parts) == 0) {
    empty_cleaning_audit()
  } else {
    dplyr::bind_rows(audit_parts)
  }

  list(
    cleaned_data = df_work,
    audit_trail = audit_trail,
    new_tags = new_tags
  )
}

# ==============================================================================
# Phase 23: Isotope Cleaning - Three New Cleaning Functions
# ==============================================================================

#' Prefix for chiral designation placeholders
#'
#' Used by protect_chiral_designations() to replace chiral markers before
#' downstream enclosure stripping (Step 6a) removes them.
CHIRAL_PLACEHOLDER_PREFIX <- "###CHIRAL_"

#' Protect chiral designations from downstream stripping
#'
#' Replaces chiral markers - (+), (-), (R), (S), (R,S), (dl), etc. - with
#' numbered placeholders (###CHIRAL_n###) and sets a WARNING flag.
#' Must run BEFORE strip_terminal_enclosures() (Step 6a).
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @return List with cleaned_data (tibble) and audit_trail (tibble)
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("(+)-catechin", "acetone"))
#' protect_chiral_designations(df, c("chemical_name"))
#' @export
protect_chiral_designations <- function(df, name_cols) {
  # Regex pattern for chiral markers in parentheses (per D-09)
  # Matches: (+), (-), (+-), (+/-), (R), (S), (R,S), (S,R), (d), (l), (dl), (D), (L), (DL)
  CHIRAL_REGEX <- "\\((\\+|-|\\+-|\\+/-|R,S|S,R|R|S|[dD][lL]|[dD]|[lL])\\)"

  df_result <- df

  # Add cleaning_flag column if missing
  if (!"cleaning_flag" %in% names(df_result)) {
    df_result$cleaning_flag <- NA_character_
  }

  # Pre-allocate audit vectors
  audit_row_ids <- integer()
  audit_fields <- character()
  audit_originals <- character()
  audit_news <- character()

  # Process each name column
  for (col_name in name_cols) {
    if (!col_name %in% names(df_result)) {
      next
    }

    col_values <- df_result[[col_name]]

    # Vectorized detection: find rows with chiral markers
    has_chiral <- grepl(CHIRAL_REGEX, col_values, perl = TRUE)
    has_chiral[is.na(has_chiral)] <- FALSE
    chiral_idx <- which(has_chiral)

    if (length(chiral_idx) == 0) {
      next
    }

    # Process only rows with chiral markers
    original_values <- col_values[chiral_idx]
    protected_values <- character(length(chiral_idx))

    for (i in seq_along(chiral_idx)) {
      original_value <- original_values[i]

      # Find chiral markers
      matches <- gregexpr(CHIRAL_REGEX, original_value, perl = TRUE)
      match_positions <- regmatches(original_value, matches)[[1]]

      # Replace each chiral marker with a content-encoded placeholder
      protected_value <- original_value
      for (marker in match_positions) {
        inner <- sub("^\\((.+)\\)$", "\\1", marker)
        token <- inner |>
          stringr::str_replace_all("\\+", "PLUS") |>
          stringr::str_replace_all("/", "SLASH") |>
          stringr::str_replace_all("-", "MINUS") |>
          stringr::str_replace_all(",", "_COMMA_")
        placeholder <- paste0(CHIRAL_PLACEHOLDER_PREFIX, token, "###")
        protected_value <- sub(CHIRAL_REGEX, placeholder, protected_value, perl = TRUE)
      }

      protected_values[i] <- protected_value
    }

    # Vectorized updates
    df_result[[col_name]][chiral_idx] <- protected_values

    # Vectorized flag update
    existing_flags <- df_result$cleaning_flag[chiral_idx]
    new_flag <- "WARNING: chiral designation"
    df_result$cleaning_flag[chiral_idx] <- append_cleaning_flag(existing_flags, new_flag)

    # Collect audit entries
    audit_row_ids <- c(audit_row_ids, as.integer(chiral_idx))
    audit_fields <- c(audit_fields, rep(col_name, length(chiral_idx)))
    audit_originals <- c(audit_originals, original_values)
    audit_news <- c(audit_news, protected_values)
  }

  # Build audit trail from vectors
  audit_trail <- if (length(audit_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = audit_row_ids,
      field = audit_fields,
      step = rep("protect_chiral_designations", length(audit_row_ids)),
      original_value = audit_originals,
      new_value = audit_news,
      reason = paste0("Chiral designation detected in ", audit_fields, "; protected with placeholder")
    )
  }

  list(
    cleaned_data = df_result,
    audit_trail = audit_trail
  )
}

#' Restore chiral designation placeholders to original markers
#'
#' Reverses protect_chiral_designations() by replacing `###CHIRAL_{TOKEN}###` back
#' to the original chiral marker (e.g., ###CHIRAL_PLUS### -> (+)).
#' Must run AFTER all name cleaning steps and BEFORE ComptoxR lookup.
#'
#' @param df Dataframe with name columns that may contain chiral placeholders
#' @param name_cols Character vector of Name-tagged column names
#' @return List with cleaned_data (tibble) and audit_trail (tibble)
#' @export
restore_chiral_designations <- function(df, name_cols) {
  CHIRAL_RESTORE_REGEX <- "###CHIRAL_([A-Za-z_]+)###"

  decode_chiral_token <- function(token) {
    token |>
      stringr::str_replace_all("PLUS", "+") |>
      stringr::str_replace_all("SLASH", "/") |>
      stringr::str_replace_all("MINUS", "-") |>
      stringr::str_replace_all("_COMMA_", ",")
  }

  df_result <- df

  # Pre-allocate audit vectors
  audit_row_ids <- integer()
  audit_fields <- character()
  audit_originals <- character()
  audit_news <- character()

  for (col_name in name_cols) {
    if (!col_name %in% names(df_result)) {
      next
    }

    col_values <- df_result[[col_name]]

    # Vectorized detection: find rows with chiral placeholders
    has_placeholder <- grepl(CHIRAL_RESTORE_REGEX, col_values, perl = TRUE)
    has_placeholder[is.na(has_placeholder)] <- FALSE
    restore_idx <- which(has_placeholder)

    if (length(restore_idx) == 0) {
      next
    }

    # Process only rows with placeholders
    original_values <- col_values[restore_idx]
    restored_values <- character(length(restore_idx))

    for (i in seq_along(restore_idx)) {
      original_value <- original_values[i]
      restored_value <- original_value
      placeholders <- regmatches(restored_value, gregexpr(CHIRAL_RESTORE_REGEX, restored_value, perl = TRUE))[[1]]

      for (ph in placeholders) {
        token <- sub("^###CHIRAL_(.+)###$", "\\1", ph)
        original_marker <- paste0("(", decode_chiral_token(token), ")")
        restored_value <- sub(ph, original_marker, restored_value, fixed = TRUE)
      }

      restored_values[i] <- restored_value
    }

    # Vectorized update
    df_result[[col_name]][restore_idx] <- restored_values

    # Collect audit entries
    audit_row_ids <- c(audit_row_ids, as.integer(restore_idx))
    audit_fields <- c(audit_fields, rep(col_name, length(restore_idx)))
    audit_originals <- c(audit_originals, original_values)
    audit_news <- c(audit_news, restored_values)
  }

  # Build audit trail from vectors
  audit_trail <- if (length(audit_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = audit_row_ids,
      field = audit_fields,
      step = rep("restore_chiral_designations", length(audit_row_ids)),
      original_value = audit_originals,
      new_value = audit_news,
      reason = rep("Restored chiral designation placeholder(s) after cleaning", length(audit_row_ids))
    )
  }

  list(
    cleaned_data = df_result,
    audit_trail = audit_trail
  )
}

# Skip only the chain notation during carbon substitution. A different token
# in the same name can still be an isotope (e.g. C14-labelled C12 alcohol).
CARBON_CHAIN_PATTERN <- local({
  length_code <- "\\bc\\s*-?\\s*\\d{1,2}\\b"
  prefix <- "\\b(?:alcohols?|branched|benzyl|fatty acids?|paraffins?|esters?|amines?)[ ,(-]+"
  # Keep ambiguous or damaged ranges literal. A locant list followed by a
  # chemical name (C-14-2,4-D) is evidence for an isotope prefix instead.
  range <- paste0(
    length_code,
    "\\s*(?:-|to)\\s*(?:c\\s*-?\\s*)?\\d{1,2}(?!\\d)(?!\\s*,\\s*\\d+(?:\\s*,\\s*\\d+)*\\s*-[a-z])"
  )
  suffix <- paste0(
    "[ -]+(?!labell?ed\\b)(?:(?:(?:fatty|n)[ -]+)?(?:alcohols?|alkanes?|ethoxylates?|ethoxylated|paraffins?|esters?|amines?|fatty acids?)\\b",
    "|(?:[a-z]+ +)?olefins?\\b|(?:iso|rich)\\b(?=[^;]*ethox))"
  )
  paste0(
    "(?i:",
    range,
    "|",
    length_code,
    suffix,
    "|",
    prefix,
    length_code,
    "(?![ -]+labell?ed\\b))",
    "|\\b[Cc]\\d{1,2}-(?!(?i:labell?ed)\\b)[A-Z]{2,}\\b"
  )
})

#' Expand isotope shortcodes to canonical Name-Mass format (vectorized)
#'
#' Two-pass approach applied column-at-a-time:
#' 1. Naked shortcode expansion: u234 -> Uranium-234 (using cached isotope lookup)
#' 2. Spelled-out normalization: radium 226 -> Radium-226
#' Plus special case: unat -> WARNING flag (unresolvable natural uranium mixture)
#'
#' Exclusions per ISOT-03:
#' - Carbon backbone patterns (C12H22O11) - NOT expanded
#' - Deuterium d-prefix patterns (d-glucose) - NOT expanded
#' - Isotope prefixes in compound names (14C-glucose) - NOT expanded
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @param isotope_lookup Optional pre-built lookup from load_isotope_lookup().
#'   If NULL, falls back to building from ComptoxR::pt$isotope directly.
#' @return List with cleaned_data (tibble) and audit_trail (tibble)
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("u234", "radium 226", "C12H22O11"))
#' expand_isotope_shortcodes(df, c("chemical_name"))
#' @export
expand_isotope_shortcodes <- function(df, name_cols, isotope_lookup = NULL) {
  empty_audit <- tibble::tibble(
    row_id = integer(),
    field = character(),
    step = character(),
    original_value = character(),
    new_value = character(),
    reason = character()
  )

  if (nrow(df) == 0) {
    return(list(cleaned_data = df, audit_trail = empty_audit))
  }

  # Resolve lookup: use cached, or build from local package data.

  if (!is.null(isotope_lookup)) {
    lookup <- if (is.data.frame(isotope_lookup)) isotope_lookup else isotope_lookup$lookup
    ELEMENT_ALT_NAMES <- if (!is.data.frame(isotope_lookup) && "elem_alt_names" %in% names(isotope_lookup)) {
      isotope_lookup$elem_alt_names
    } else {
      .isotope_element_alt_names()
    }
  } else {
    built_lookup <- .build_isotope_lookup(resolve_wqx_cas = FALSE)
    lookup <- built_lookup$lookup
    ELEMENT_ALT_NAMES <- built_lookup$elem_alt_names
  }

  if (is.null(lookup) || nrow(lookup) == 0) {
    return(list(cleaned_data = df, audit_trail = empty_audit))
  }

  # Screen once per column before applying individual rules. Keep the
  # separators permissive and use the actual mass strings (including 91m).
  labels <- unique(c(lookup$symbol, lookup$element_name, names(ELEMENT_ALT_NAMES)))
  candidate_pattern <- paste0(
    "(?<![0-9A-Za-z])(?i:(?:",
    paste(stringr::str_escape(labels), collapse = "|"),
    "))[\\s-]*(?:",
    paste(stringr::str_escape(unique(lookup$mass)), collapse = "|"),
    ")\\b"
  )

  df_result <- df
  audit_rows <- list()
  local_changed_idx <- integer(0)

  if (!"cleaning_flag" %in% names(df_result)) {
    df_result$cleaning_flag <- NA_character_
  }

  for (col_name in name_cols) {
    if (!col_name %in% names(df_result)) {
      next
    }

    vals <- df_result[[col_name]]
    original_vals <- vals

    # ---- Vectorized exclusion masks ----
    is_na <- is.na(vals)
    is_unat <- !is_na & grepl("^unat$", vals, ignore.case = TRUE)
    is_d_prefix <- !is_na & !is_unat & grepl("^[dD]-[a-z]", vals)
    is_compound_prefix <- !is_na & !is_unat & !is_d_prefix & grepl("^\\d+[A-Z][a-z]?-", vals)

    # Rows eligible for expansion
    eligible <- !is_na & !is_unat & !is_d_prefix & !is_compound_prefix

    # ---- Special case: unat -> WARNING flag ----
    if (any(is_unat)) {
      unat_idx <- which(is_unat)
      existing <- df_result$cleaning_flag[unat_idx]
      new_flag <- "WARNING: unresolvable isotope (unat)"
      df_result$cleaning_flag[unat_idx] <- ifelse(
        is.na(existing),
        new_flag,
        paste0(existing, "; ", new_flag)
      )
    }

    if (!any(eligible)) {
      next
    }

    eligible[eligible] <- grepl(candidate_pattern, vals[eligible], perl = TRUE)
    if (!any(eligible)) {
      next
    }
    work_vals <- vals[eligible]

    # Alkyl distributions can list several lengths separated by percentages.
    is_chain_length <- grepl("(?i:alkyl)|\\bC(?!1[234]\\b)\\d{1,2}\\b", work_vals, perl = TRUE)

    # An ascending range sets the context for the entire distribution.
    # A descending pair can instead start a locant, as in C-14-2,4-D.
    bounds <- stringr::str_match(
      work_vals,
      "(?i)\\bc\\s*-?\\s*(\\d{1,2})\\s*(?:-|to)\\s*(?:c\\s*-?\\s*)?(\\d{1,2})\\b"
    )
    is_chain_length <- is_chain_length |
      (!is.na(bounds[, 1]) & as.integer(bounds[, 2]) <= as.integer(bounds[, 3]))

    collapsed_text <- paste(tolower(work_vals), collapse = " ")

    # Pass 1 filter: keep only isotopes whose symbol appears in the text
    symbols_present <- vapply(
      lookup$symbol,
      function(sym) {
        grepl(tolower(sym), collapsed_text, fixed = TRUE)
      },
      logical(1)
    )
    filtered_lookup <- lookup[symbols_present, , drop = FALSE]

    # ---- Pass 1: Naked shortcode expansion (filtered subset only) ----
    if (nrow(filtered_lookup) > 0) {
      for (i in seq_len(nrow(filtered_lookup))) {
        sym <- filtered_lookup$symbol[i]
        mass_num <- filtered_lookup$mass[i]
        canonical <- filtered_lookup$canonical[i]

        pattern <- paste0(
          "(?<![0-9A-Za-z])(?i:",
          stringr::str_escape(sym),
          ")(?:\\s*[- ]\\s*)?(",
          stringr::str_escape(mass_num),
          ")\\b(?![A-Z])"
        )
        target <- TRUE
        if (toupper(sym) == "C") {
          # In an alkyl distribution only explicit labels override the name-level guard.
          if (any(is_chain_length)) {
            labelled <- paste0(pattern, "(?=[ -]+(?i:labell?ed)\\b)")
            work_vals[is_chain_length] <- gsub(labelled, canonical, work_vals[is_chain_length], perl = TRUE)
          }
          pattern <- paste0("(?:", CARBON_CHAIN_PATTERN, ")(*SKIP)(*F)|", pattern)
          target <- !is_chain_length
        }
        work_vals[target] <- gsub(pattern, canonical, work_vals[target], perl = TRUE)
      }
    }

    # ---- Pass 2: Spelled-out normalization (prefiltered) ----
    # Deduplicate to unique (element_name, mass, canonical) combos
    spelled_lookup <- unique(lookup[, c("element_name", "mass", "canonical")])

    # Filter to element names actually present in text
    elem_names_present <- vapply(
      spelled_lookup$element_name,
      function(nm) {
        grepl(tolower(nm), collapsed_text, fixed = TRUE)
      },
      logical(1)
    )

    # Also check alt names
    alt_names_present <- vapply(
      spelled_lookup$element_name,
      function(nm) {
        alts <- names(ELEMENT_ALT_NAMES)[ELEMENT_ALT_NAMES == nm]
        any(vapply(alts, function(a) grepl(tolower(a), collapsed_text, fixed = TRUE), logical(1)))
      },
      logical(1)
    )

    filtered_spelled <- spelled_lookup[elem_names_present | alt_names_present, , drop = FALSE]

    if (nrow(filtered_spelled) > 0) {
      for (i in seq_len(nrow(filtered_spelled))) {
        elem_name <- filtered_spelled$element_name[i]
        mass_num <- filtered_spelled$mass[i]
        canonical <- filtered_spelled$canonical[i]

        names_to_match <- elem_name
        alt_matches <- names(ELEMENT_ALT_NAMES)[ELEMENT_ALT_NAMES == elem_name]
        if (length(alt_matches) > 0) {
          names_to_match <- c(names_to_match, alt_matches)
        }

        for (match_name in names_to_match) {
          spelled_pattern <- paste0(
            "(?i)\\b",
            stringr::str_escape(match_name),
            "(?:\\s+|-)",
            stringr::str_escape(mass_num),
            "\\b"
          )
          work_vals <- gsub(spelled_pattern, canonical, work_vals, perl = TRUE)
        }
      }
    }

    # ---- Write back and build audit trail ----
    vals[eligible] <- work_vals
    df_result[[col_name]] <- vals

    changed_mask <- eligible & (vals != original_vals)
    if (any(changed_mask)) {
      changed_idx <- which(changed_mask)
      local_changed_idx <- union(local_changed_idx, changed_idx)
      reasons <- ifelse(
        original_vals[changed_idx] != vals[changed_idx] &
          grepl("[a-z]\\d", original_vals[changed_idx], ignore.case = TRUE),
        paste0("Isotope shortcode expanded in ", col_name),
        paste0("Isotope form normalized in ", col_name)
      )

      rids <- if ("original_row_id" %in% names(df_result)) {
        df_result$original_row_id[changed_idx]
      } else {
        changed_idx
      }
      audit_rows[[length(audit_rows) + 1]] <- tibble::tibble(
        row_id = as.integer(rids),
        field = col_name,
        step = "expand_isotope_shortcodes",
        original_value = original_vals[changed_idx],
        new_value = vals[changed_idx],
        reason = reasons
      )
    }
  }

  audit_trail <- if (length(audit_rows) == 0) empty_audit else dplyr::bind_rows(audit_rows)

  # ---- Flag isotope-matched rows and populate isotope_dtxsid ----
  if (length(local_changed_idx) > 0) {
    if ("dtxsid" %in% names(lookup)) {
      dtxsid_map <- stats::setNames(lookup$dtxsid, lookup$canonical)
      dtxsid_map <- dtxsid_map[!is.na(dtxsid_map)]
    } else {
      dtxsid_map <- character(0)
    }

    if (!"isotope_dtxsid" %in% names(df_result)) {
      df_result$isotope_dtxsid <- NA_character_
    }

    for (ridx in local_changed_idx) {
      existing_flag <- df_result$cleaning_flag[ridx]
      df_result$cleaning_flag[ridx] <- if (is.na(existing_flag)) {
        "isotope_match"
      } else {
        paste0(existing_flag, "; isotope_match")
      }

      if (length(dtxsid_map) > 0) {
        for (col_name in name_cols) {
          if (!col_name %in% names(df_result)) {
            next
          }
          val <- df_result[[col_name]][ridx]
          if (!is.na(val) && val %in% names(dtxsid_map)) {
            df_result$isotope_dtxsid[ridx] <- dtxsid_map[[val]]
            break
          }
        }
      }
    }
  }

  list(cleaned_data = df_result, audit_trail = audit_trail)
}

#' Flag rows containing naked multi-analyte expressions
#'
#' Flags rows where name columns contain naked " + ", " and ", " & ", or " / "
#' between tokens as "WARNING: potential multi-analyte". Does NOT modify cell
#' values (flag only per D-11). See [multi_analyte_separator_pattern()].
#'
#' A naked " + " means a plus sign surrounded by whitespace and NOT inside parentheses.
#' "(+)-catechin" is NOT flagged - the + is inside parentheses. " & " and " / "
#' are likewise skipped inside a parenthetical group, e.g. "endosulfan (alpha & beta)".
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @return List with cleaned_data (tibble) and audit_trail (tibble)
#'
#' @examples
#' df <- tibble::tibble(chemical_name = c("nitrate + nitrite", "(+)-catechin", "acetone"))
#' flag_multi_analyte(df, c("chemical_name"))
#' @export
flag_multi_analyte <- function(df, name_cols) {
  df_result <- df

  # Add cleaning_flag column if missing
  if (!"cleaning_flag" %in% names(df_result)) {
    df_result$cleaning_flag <- NA_character_
  }

  # Shared separator pattern (naked " + "/" and " plus paren-guarded " & "/" / ")
  sep_pattern <- multi_analyte_separator_pattern()

  # Pre-allocate audit vectors
  audit_row_ids <- integer()
  audit_fields <- character()
  audit_originals <- character()

  # Get row IDs (use original_row_id if available)
  row_ids <- if ("original_row_id" %in% names(df_result)) {
    df_result$original_row_id
  } else {
    seq_len(nrow(df_result))
  }

  for (col_name in name_cols) {
    if (!col_name %in% names(df_result)) {
      next
    }

    col_values <- df_result[[col_name]]

    # Vectorized pattern detection
    has_sep <- has_multi_analyte_separator(col_values)
    has_sep[is.na(has_sep)] <- FALSE

    # Find rows to flag (non-NA values that match any separator)
    to_flag <- which(!is.na(col_values) & has_sep)
    if (length(to_flag) > 0) {
      already_reviewed <- rep(FALSE, length(col_values))
      if ("multi_analyte_resolution" %in% names(df_result)) {
        reviewed_state <- trimws(as.character(df_result$multi_analyte_resolution))
        already_reviewed <- already_reviewed | (!is.na(reviewed_state) & nzchar(reviewed_state))
      }
      if ("cleaning_flag" %in% names(df_result)) {
        existing_flag <- as.character(df_result$cleaning_flag)
        already_reviewed <- already_reviewed |
          (!is.na(existing_flag) & grepl("(^|;\\s*)REVIEWED: multi-analyte", existing_flag, perl = TRUE))
      }
      to_flag <- to_flag[!already_reviewed[to_flag]]
    }

    if (length(to_flag) > 0) {
      # Vectorized flag update
      df_result$cleaning_flag[to_flag] <- append_cleaning_flag(
        df_result$cleaning_flag[to_flag],
        multi_analyte_warning_label()
      )

      # Collect audit entries
      audit_row_ids <- c(audit_row_ids, as.integer(row_ids[to_flag]))
      audit_fields <- c(audit_fields, rep(col_name, length(to_flag)))
      audit_originals <- c(audit_originals, col_values[to_flag])
    }
  }

  # Build audit trail from vectors
  audit_trail <- if (length(audit_row_ids) == 0) {
    tibble::tibble(
      row_id = integer(),
      field = character(),
      step = character(),
      original_value = character(),
      new_value = character(),
      reason = character()
    )
  } else {
    tibble::tibble(
      row_id = audit_row_ids,
      field = audit_fields,
      step = rep("flag_multi_analyte", length(audit_row_ids)),
      original_value = audit_originals,
      new_value = audit_originals,
      reason = paste0("Potential multi-analyte expression detected in ", audit_fields)
    )
  }

  list(
    cleaned_data = df_result,
    audit_trail = audit_trail
  )
}

# Fraction terms say how a sample was measured; "as X" says what it is reported as.
MEASUREMENT_FRACTION_PATTERN <- "\\b(total recoverable|total|dissolved|suspended|recoverable|unfiltered|filtered|particulate|acid[- ]soluble|extractable|bioavailable)\\b"
REPORTING_BASIS_PATTERN <- "\\b[Aa][Ss]\\s+(N|P|NO3|PO4|NH4|CaCO3|CN|SiO2|SO4|S|Cl2|element)\\b"
# Names where "total" etc. is part of a standard parameter name, not a qualifier.
# TKN is deliberately absent: Total Kjeldahl nitrogen is not N2 either.
MEASUREMENT_QUALIFIER_EXCEPTIONS <- "(?i)mixed forms|organic carbon|inorganic carbon|\\b(TOC|TIC|PCBs?|THMs?|TPH)\\b|polychlorinated biphenyls|trihalomethanes|petroleum hydrocarbons|residual chlorine|solids"

#' Flag measurement qualifiers in names
#'
#' Fraction terms ("Copper, dissolved") and reporting bases ("Nitrate (as N)")
#' describe a measurement, not a chemical. Appends
#' `WARNING: measurement qualifier [<terms>]` to `cleaning_flag`; the name is
#' unchanged. Runs before enclosure stripping so "(total)" is still visible.
#'
#' @param df Dataframe with name columns
#' @param name_cols Character vector of Name-tagged column names
#' @return List with cleaned_data (tibble) and audit_trail (tibble)
#' @keywords internal
flag_measurement_qualifier <- function(df, name_cols) {
  if (!"cleaning_flag" %in% names(df)) {
    df$cleaning_flag <- NA_character_
  }
  row_ids <- if ("original_row_id" %in% names(df)) df$original_row_id else seq_len(nrow(df))
  audit <- list()

  for (col_name in intersect(name_cols, names(df))) {
    x <- as.character(df[[col_name]])
    hit <- which(
      !is.na(x) &
        (grepl(MEASUREMENT_FRACTION_PATTERN, x, ignore.case = TRUE, perl = TRUE) |
          grepl(REPORTING_BASIS_PATTERN, x, perl = TRUE)) &
        !grepl(MEASUREMENT_QUALIFIER_EXCEPTIONS, x, perl = TRUE)
    )
    if (length(hit) == 0) {
      next
    }

    terms <- vapply(
      hit,
      function(i) {
        found <- c(
          tolower(regmatches(x[i], gregexpr(MEASUREMENT_FRACTION_PATTERN, x[i], ignore.case = TRUE, perl = TRUE))[[1]]),
          regmatches(x[i], gregexpr(REPORTING_BASIS_PATTERN, x[i], perl = TRUE))[[1]]
        )
        paste(unique(found), collapse = ", ")
      },
      character(1)
    )
    flag <- paste0(measurement_qualifier_warning_label(), " [", terms, "]")
    existing <- df$cleaning_flag[hit]
    df$cleaning_flag[hit] <- append_cleaning_flag(existing, flag)
    audit[[length(audit) + 1]] <- tibble::tibble(
      row_id = as.integer(row_ids[hit]),
      field = col_name,
      step = "flag_measurement_qualifier",
      original_value = x[hit],
      new_value = x[hit],
      reason = paste0("Measurement qualifier in ", col_name, ": ", terms)
    )
  }

  list(
    cleaned_data = df,
    audit_trail = if (length(audit)) dplyr::bind_rows(audit) else empty_cleaning_audit()
  )
}

measurement_qualifier_warning_label <- function() {
  "WARNING: measurement qualifier"
}

multi_analyte_warning_label <- function() {
  "WARNING: potential multi-analyte"
}

empty_cleaning_audit <- function() {
  tibble::tibble(
    row_id = integer(),
    field = character(),
    step = character(),
    original_value = character(),
    new_value = character(),
    reason = character()
  )
}

#' Identify rows still needing multi-analyte review
#'
#' @param df Cleaned data frame.
#' @return Logical vector, TRUE for rows containing the unresolved multi-analyte warning.
#' @export
is_multi_analyte_review_row <- function(df) {
  if (is.null(df) || nrow(df) == 0 || !"cleaning_flag" %in% names(df)) {
    return(rep(FALSE, nrow(df %||% data.frame())))
  }

  flag <- as.character(df$cleaning_flag)
  !identity_col(df, "split_suppression_reason") %in% "registered_name_and_cas" &
    !is.na(flag) &
    grepl(
      paste0("(^|;\\s*)", gsub("([\\^$.|?*+(){}\\[\\]\\\\])", "\\\\\\1", multi_analyte_warning_label()), "($|\\s*;)"),
      flag,
      perl = TRUE
    )
}

append_reviewed_multi_analyte_flag <- function(flag, status) {
  reviewed <- paste0("REVIEWED: multi-analyte ", status)
  if (is.na(flag) || !nzchar(trimws(as.character(flag)))) {
    return(reviewed)
  }

  parts <- trimws(unlist(strsplit(as.character(flag), ";", fixed = TRUE)))
  parts <- parts[nzchar(parts)]
  parts <- parts[parts != multi_analyte_warning_label()]
  paste(unique(c(parts, reviewed)), collapse = "; ")
}

carry_forward_isotope_element <- function(parts) {
  last_prefix <- NA_character_

  vapply(
    parts,
    function(part) {
      value <- trimws(part)
      if (!nzchar(value)) {
        return(value)
      }

      if (grepl("^\\d{2,3}$", value) && !is.na(last_prefix)) {
        return(paste0(last_prefix, "-", value))
      }

      match <- regexec("^([A-Za-z][A-Za-z ]*?)[ -]+(\\d{2,3})$", value, perl = TRUE)
      pieces <- regmatches(value, match)[[1]]
      if (length(pieces) == 3) {
        last_prefix <<- trimws(pieces[2])
        return(paste0(last_prefix, "-", pieces[3]))
      }

      value
    },
    character(1),
    USE.NAMES = FALSE
  )
}

#' Suggest split parts for a multi-analyte value
#'
#' @param value Character analyte value.
#' @return Character vector of suggested parts. Returns character(0) for blank values.
#' @export
suggest_multi_analyte_parts <- function(value) {
  if (is.null(value) || length(value) == 0 || is.na(value[1])) {
    return(character(0))
  }

  value <- trimws(as.character(value[1]))
  if (!nzchar(value)) {
    return(character(0))
  }

  normalized <- if (credible_unspaced_component_list(value)) {
    gsub("/", "\n", value, fixed = TRUE)
  } else {
    gsub(multi_analyte_separator_pattern(), "\n", value, perl = TRUE)
  }
  parts <- trimws(unlist(strsplit(normalized, "\n", fixed = TRUE)))
  parts <- parts[nzchar(parts)]

  unique(carry_forward_isotope_element(parts))
}

multi_analyte_field_for_row <- function(df, row_index, name_cols) {
  valid_name_cols <- intersect(name_cols, names(df))
  if (length(valid_name_cols) == 0) {
    stop("No Name columns are available for multi-analyte resolution.", call. = FALSE)
  }

  row_values <- df[row_index, valid_name_cols, drop = FALSE]
  split_counts <- vapply(row_values, function(value) length(suggest_multi_analyte_parts(value)), integer(1))
  if (any(split_counts > 1L)) {
    return(names(split_counts)[which(split_counts > 1L)[1]])
  }

  non_blank <- vapply(
    row_values,
    function(value) {
      value <- as.character(value[1])
      !is.na(value) && nzchar(trimws(value))
    },
    logical(1)
  )
  if (any(non_blank)) {
    return(names(non_blank)[which(non_blank)[1]])
  }

  valid_name_cols[1]
}

normalize_multi_analyte_action <- function(action) {
  normalized <- tolower(trimws(as.character(action)[1]))
  normalized <- gsub("[ _-]+", "_", normalized)
  if (normalized %in% c("keep", "keep_combined", "combined")) {
    return("keep")
  }
  if (normalized %in% c("split", "rename")) {
    return(normalized)
  }
  stop("action must be one of: split, keep, rename.", call. = FALSE)
}

normalize_multi_analyte_values <- function(values) {
  if (is.null(values) || length(values) == 0) {
    return(character(0))
  }

  if (length(values) == 1 && is.character(values)) {
    values <- unlist(strsplit(values, "\r\n|\n|;", perl = TRUE))
  }

  values <- trimws(as.character(values))
  values[!is.na(values) & nzchar(values)]
}

ensure_multi_analyte_resolution_columns <- function(df) {
  if (!"multi_analyte_resolution" %in% names(df)) {
    df$multi_analyte_resolution <- NA_character_
  }
  if (!"multi_analyte_source_value" %in% names(df)) {
    df$multi_analyte_source_value <- NA_character_
  }
  if (!"multi_analyte_part_index" %in% names(df)) {
    df$multi_analyte_part_index <- NA_integer_
  }
  if (!"multi_analyte_part_count" %in% names(df)) {
    df$multi_analyte_part_count <- NA_integer_
  }
  if (!"cleaning_flag" %in% names(df)) {
    df$cleaning_flag <- NA_character_
  }
  df
}

multi_analyte_row_id <- function(df, row_index) {
  if ("original_row_id" %in% names(df)) {
    return(as.integer(df$original_row_id[row_index]))
  }
  as.integer(row_index)
}

#' CAS values present in a row across CASRN-tagged columns
#'
#' @param df Cleaned data frame.
#' @param row_index One-based row position.
#' @param cas_cols Character vector of CASRN-tagged column names.
#' @return Character vector of non-blank CAS values (order follows `cas_cols`).
#' @noRd
row_cas_values <- function(df, row_index, cas_cols) {
  cas_cols <- intersect(cas_cols, names(df))
  if (length(cas_cols) == 0) {
    return(character(0))
  }
  vals <- as.character(unlist(df[row_index, cas_cols, drop = TRUE], use.names = FALSE))
  vals <- trimws(vals)
  vals[!is.na(vals) & nzchar(vals)]
}

#' Order-independent signature for a review row (Name values + CAS set)
#'
#' Two rows with the same signature are the "same substance" for the purpose of
#' fanning one review decision to all matching flagged rows. CAS values are
#' sorted so column order does not affect the key.
#'
#' @param df Cleaned data frame.
#' @param row_index One-based row position.
#' @param name_cols Character vector of Name-tagged column names.
#' @param cas_cols Character vector of CASRN-tagged column names.
#' @return Single string key.
#' @noRd
review_row_signature <- function(df, row_index, name_cols, cas_cols) {
  name_cols <- intersect(name_cols, names(df))
  name_vals <- if (length(name_cols) == 0) {
    character(0)
  } else {
    v <- trimws(as.character(unlist(df[row_index, name_cols, drop = TRUE], use.names = FALSE)))
    v[is.na(v)] <- ""
    v
  }
  cas_set <- sort(unique(row_cas_values(df, row_index, cas_cols)))
  # Prefixed groups + delimiters unlikely in chemical names/CAS avoid collisions.
  paste0(
    "name=",
    paste(name_vals, collapse = " ~|~ "),
    " cas=",
    paste(cas_set, collapse = ", ")
  )
}

#' Review rows sharing the target row's Name + CAS signature
#'
#' @param df Cleaned data frame.
#' @param target_row_index One-based row position whose signature to match.
#' @param candidate_row_indices Integer vector of review-row positions to test.
#' @param name_cols Character vector of Name-tagged column names.
#' @param cas_cols Character vector of CASRN-tagged column names.
#' @return Subset of `candidate_row_indices` matching the target (target included).
#' @noRd
find_matching_review_rows <- function(df, target_row_index, candidate_row_indices, name_cols, cas_cols) {
  if (length(candidate_row_indices) == 0) {
    return(candidate_row_indices)
  }
  target <- review_row_signature(df, target_row_index, name_cols, cas_cols)
  sigs <- vapply(
    candidate_row_indices,
    function(i) review_row_signature(df, i, name_cols, cas_cols),
    character(1)
  )
  candidate_row_indices[sigs == target]
}

#' Stage one bulk review action across many rows
#'
#' Builds a [resolve_review_row()] spec per row from that row's own defaults
#' (suggested name parts and its CAS values), as the single-row editor does.
#' Each spec is trial-resolved so rows the action cannot apply to are skipped
#' with a reason instead of failing the whole batch at apply time.
#'
#' @param df Cleaned data frame.
#' @param row_indices One-based row positions to stage.
#' @param name_cols,cas_cols Name- and CASRN-tagged column names.
#' @param name_action `"split"` or `"keep"`.
#' @param pairing `"position"` or `"broadcast"`.
#' @return List with `decisions` (specs keyed by row index) and `skipped`
#'   (data frame of row_index and reason).
#' @noRd
bulk_review_specs <- function(df, row_indices, name_cols, cas_cols, name_action, pairing) {
  decisions <- list()
  skipped <- data.frame(row_index = integer(), reason = character())
  for (ri in row_indices) {
    field <- multi_analyte_field_for_row(df, ri, name_cols)
    spec <- list(
      name_action = name_action,
      name_parts = suggest_multi_analyte_parts(df[[field]][ri]),
      cas_parts = row_cas_values(df, ri, cas_cols),
      pairing = pairing
    )
    trial <- tryCatch(
      {
        resolve_review_row(df[ri, , drop = FALSE], name_cols, 1L, spec, cas_cols)
        NULL
      },
      error = conditionMessage
    )
    if (is.null(trial)) {
      decisions[[as.character(ri)]] <- spec
    } else {
      skipped[nrow(skipped) + 1L, ] <- list(ri, trial)
    }
  }
  list(decisions = decisions, skipped = skipped)
}

#' Resolve one flagged review row (multi-analyte and/or multi-CAS)
#'
#' Single coordinated engine behind [resolve_multi_analyte_row()]. Splits the
#' selected Name value and, when `pairing = "position"`, assigns CAS values from
#' `spec$cas_parts` across the resulting rows so a row flagged for both reasons
#' cannot be split twice into garbage.
#'
#' @param df Cleaned data frame.
#' @param name_cols Character vector of Name-tagged column names.
#' @param row_index One-based row position in `df`.
#' @param spec List describing the disposition:
#'   * `name_action`: `"split"`, `"keep"`, or `"rename"`.
#'   * `name_parts`: split parts or rename value (character or newline/`;` text).
#'     For split, `NULL`/empty falls back to `suggest_multi_analyte_parts()`.
#'   * `cas_parts`: CAS values to assign (character or newline/`;` text). Ignored
#'     unless `pairing = "position"`.
#'   * `pairing`: `"position"` pairs name/CAS parts one-to-one (counts must match,
#'     or one side has length 1); `"broadcast"` (default) leaves CAS columns intact.
#' @param cas_cols Character vector of CASRN-tagged column names.
#' @return List with `cleaned_data` and `audit_trail`.
#' @export
resolve_review_row <- function(df, name_cols, row_index, spec, cas_cols = character(0)) {
  df_result <- ensure_multi_analyte_resolution_columns(tibble::as_tibble(df))
  row_index <- suppressWarnings(as.integer(row_index)[1])

  if (is.na(row_index) || row_index < 1L || row_index > nrow(df_result)) {
    stop("row_index must be a valid 1-based row position.", call. = FALSE)
  }

  name_action <- normalize_multi_analyte_action(spec$name_action %||% spec$action)
  pairing <- tolower(trimws(as.character(spec$pairing %||% "broadcast")[1]))
  if (!pairing %in% c("position", "broadcast")) {
    pairing <- "broadcast"
  }

  field <- multi_analyte_field_for_row(df_result, row_index, name_cols)
  original_value <- as.character(df_result[[field]][row_index])
  if (length(original_value) == 0 || is.na(original_value)) {
    original_value <- NA_character_
  }
  row_id <- multi_analyte_row_id(df_result, row_index)

  # --- resolve the name axis into the name vector for the resulting rows ---
  if (name_action == "keep") {
    name_vec <- original_value
    status <- "kept combined"
    resolution <- "keep_combined"
  } else if (name_action == "rename") {
    renamed <- normalize_multi_analyte_values(spec$name_parts %||% spec$values)
    if (length(renamed) != 1L) {
      stop("rename requires exactly one non-empty value.", call. = FALSE)
    }
    name_vec <- renamed[1]
    status <- "renamed"
    resolution <- "rename"
  } else {
    name_vec <- normalize_multi_analyte_values(spec$name_parts %||% spec$values)
    if (length(name_vec) == 0) {
      name_vec <- suggest_multi_analyte_parts(original_value)
    }
    if (length(name_vec) < 2L) {
      stop("split requires at least two non-empty values.", call. = FALSE)
    }
    status <- "split"
    resolution <- "split"
  }

  # --- resolve the CAS axis and reconcile row counts via position pairing ---
  cas_cols <- intersect(cas_cols, names(df_result))
  cas_parts <- if (pairing == "position") normalize_multi_analyte_values(spec$cas_parts) else character(0)
  assign_cas <- pairing == "position" && length(cas_parts) >= 1L && length(cas_cols) >= 1L
  n_name <- length(name_vec)

  if (assign_cas) {
    n_cas <- length(cas_parts)
    if (n_name == 1L && n_cas > 1L) {
      name_vec <- rep(name_vec, n_cas)
      cas_vec <- cas_parts
    } else if (n_cas == 1L && n_name > 1L) {
      cas_vec <- rep(cas_parts, n_name)
    } else if (n_name == n_cas) {
      cas_vec <- cas_parts
    } else {
      stop(
        "position pairing requires equal name and CAS counts, or one name / one CAS.",
        call. = FALSE
      )
    }
  } else {
    cas_vec <- NULL
  }

  part_count <- length(name_vec)
  cas_split <- assign_cas && part_count > 1L

  # --- expand into the resulting rows ---
  expanded <- df_result[rep(row_index, part_count), , drop = FALSE]
  expanded[[field]] <- name_vec
  # A source CAS repeated across children is candidate evidence, not proof that
  # it represents each component. Preserve it and require scoped correspondence.
  source_cas <- if (length(cas_cols)) as.character(df_result[[cas_cols[1]]][row_index]) else NA_character_
  expanded$multi_analyte_source_cas <- source_cas
  exact_component_mapping <- assign_cas && length(cas_parts) == part_count && length(cas_parts) > 1L
  expanded$component_cas_unresolved <- part_count > 1L &&
    !is.na(source_cas) &&
    nzchar(trimws(source_cas)) &&
    !exact_component_mapping
  if (assign_cas) {
    expanded[[cas_cols[1]]] <- cas_vec
    for (extra_col in cas_cols[-1]) {
      expanded[[extra_col]] <- NA_character_
    }
  }
  expanded$cleaning_flag <- vapply(
    expanded$cleaning_flag,
    append_reviewed_multi_analyte_flag,
    character(1),
    status = status
  )
  expanded$multi_analyte_resolution <- resolution
  expanded$multi_analyte_source_value <- original_value
  expanded$multi_analyte_part_index <- seq_len(part_count)
  expanded$multi_analyte_part_count <- part_count
  # Recorded only for position pairing, so a replay can repeat the CAS assignment.
  if (assign_cas) {
    expanded$multi_analyte_cas_parts <- paste(cas_parts, collapse = "; ")
  }
  # Resolving the row clears the multi-CAS review flag regardless of disposition.
  if ("multi_cas" %in% names(expanded)) {
    expanded$multi_cas <- FALSE
  }
  if ("multi_cas_count" %in% names(expanded) && assign_cas) {
    expanded$multi_cas_count <- 1L
  }

  before <- if (row_index > 1L) df_result[seq_len(row_index - 1L), , drop = FALSE] else df_result[0, , drop = FALSE]
  after <- if (row_index < nrow(df_result)) {
    df_result[(row_index + 1L):nrow(df_result), , drop = FALSE]
  } else {
    df_result[0, , drop = FALSE]
  }

  # --- audit trail ---
  if (part_count == 1L) {
    audit_reason <- switch(
      resolution,
      keep_combined = "Kept as combined analyte",
      rename = "Renamed multi-analyte value",
      "Resolved review row"
    )
    audit_trail <- tibble::tibble(
      row_id = row_id,
      field = field,
      step = "multi_analyte_resolution",
      original_value = original_value,
      new_value = name_vec[1],
      reason = audit_reason
    )
  } else if (cas_split && n_name == 1L) {
    # Name kept, CAS split into separate rows.
    audit_trail <- tibble::tibble(
      row_id = rep(row_id, part_count),
      field = rep(cas_cols[1], part_count),
      step = rep("multi_analyte_resolution", part_count),
      original_value = rep(original_value, part_count),
      new_value = cas_vec,
      reason = sprintf("Split multi-CAS into part %d of %d", seq_len(part_count), part_count)
    )
  } else {
    reason_stub <- if (cas_split) "multi-analyte + CAS" else "multi-analyte"
    audit_trail <- tibble::tibble(
      row_id = rep(row_id, part_count),
      field = rep(field, part_count),
      step = rep("multi_analyte_resolution", part_count),
      original_value = rep(original_value, part_count),
      new_value = name_vec,
      reason = sprintf("Split %s into part %d of %d", reason_stub, seq_len(part_count), part_count)
    )
  }

  list(
    cleaned_data = dplyr::bind_rows(before, expanded, after),
    audit_trail = audit_trail
  )
}

#' Resolve one flagged multi-analyte row
#'
#' Thin wrapper over [resolve_review_row()] for name-only resolution. Retained
#' for the headless path and existing callers.
#'
#' @param df Cleaned data frame.
#' @param name_cols Character vector of Name-tagged column names.
#' @param row_index One-based row position in `df`.
#' @param action One of `"split"`, `"keep"`, or `"rename"`.
#' @param values Split parts or rename value. For split, NULL uses
#'   `suggest_multi_analyte_parts()` on the selected Name value.
#' @param cas_cols CASRN-tagged column names. CAS values are left unchanged, but
#'   a repeated source CAS is recorded and requires component review.
#' @return List with `cleaned_data` and `audit_trail`.
#' @export
resolve_multi_analyte_row <- function(df, name_cols, row_index, action, values = NULL, cas_cols = character(0)) {
  resolve_review_row(
    df,
    name_cols = name_cols,
    row_index = row_index,
    spec = list(name_action = action, name_parts = values, pairing = "broadcast"),
    cas_cols = cas_cols
  )
}

#' Apply multiple multi-analyte resolutions
#'
#' @param df Cleaned data frame.
#' @param name_cols Character vector of Name-tagged column names.
#' @param resolutions Data frame/list with `action`, optional `value` or
#'   `values`, optional `note`, and one of two row keys:
#'   * `name` and optional `casrn`: every row whose first Name column equals
#'     `name` and whose first CASRN column equals `casrn`. A blank `casrn`
#'     matches rows with a blank CAS only. This key survives rows moving in
#'     the input.
#'   * `row_index` (or `row`): when `df` has an `original_row_id` column the
#'     key is matched against it (as written by `pending.csv`); otherwise it
#'     is a 1-based row position. It takes precedence, with a warning, when
#'     `name` is also present.
#'
#'   `value` holds the rename value, or split parts separated by `;`. A `note`
#'   is appended to the audit trail reason. An optional `cas_value` holds CAS
#'   numbers separated by `;` to assign to the resulting rows by position (one
#'   per part, or one for all parts); without it CAS values are left unchanged.
#' @inheritParams resolve_multi_analyte_row
#' @return List with `cleaned_data` and `audit_trail`.
#' @export
apply_multi_analyte_resolutions <- function(df, name_cols, resolutions = NULL, cas_cols = character(0)) {
  if (is.null(resolutions) || length(resolutions) == 0) {
    return(list(cleaned_data = df, audit_trail = empty_cleaning_audit()))
  }

  spec <- tibble::as_tibble(resolutions)
  row_col <- intersect(c("row_index", "row"), names(spec))[1]
  keyed <- is.na(row_col) && "name" %in% names(spec)
  if (!(keyed || !is.na(row_col)) || !"action" %in% names(spec)) {
    stop("resolutions must include name (or row_index) and action columns.", call. = FALSE)
  }
  if (!is.na(row_col) && "name" %in% names(spec)) {
    warning(
      sprintf(
        "resolutions has both %s and name; rows are matched by %s. Drop %s to match by name and CASRN.",
        row_col,
        row_col,
        row_col
      ),
      call. = FALSE
    )
  }

  if (keyed) {
    # One name + CASRN key resolves every row that carries it.
    if (!"casrn" %in% names(spec)) {
      spec$casrn <- NA_character_
    }
    spec$casrn[is_blank_text(spec$casrn)] <- NA_character_
    rows <- lapply(seq_len(nrow(spec)), function(i) {
      keyed_resolution_rows(df, name_cols[1], cas_cols[1], spec$name[i], spec$casrn[i])
    })
    bad <- lengths(rows) == 0L | duplicated(spec[c("name", "casrn")])
    if (any(bad)) {
      stop(
        "multi_analyte_resolutions keys must be unique and match a row; bad keys: ",
        paste(sprintf("name=%s casrn=%s", spec$name[bad], spec$casrn[bad]), collapse = "; "),
        call. = FALSE
      )
    }
    spec <- spec[rep(seq_len(nrow(spec)), lengths(rows)), , drop = FALSE]
    spec$row_index <- unlist(rows)
    row_col <- "row_index"
  } else if ("original_row_id" %in% names(df)) {
    # pending.csv keys rows by original_row_id, which drifts from row position
    # after any split. Resolve ids to positions once, against the frame as it is now.
    ids <- suppressWarnings(as.integer(spec[[row_col]]))
    hits <- match(ids, df$original_row_id)
    dup <- ids %in% df$original_row_id[duplicated(df$original_row_id)]
    if (anyNA(hits) || any(dup)) {
      stop(
        "row_index must match exactly one original_row_id; bad ids: ",
        paste(unique(ids[is.na(hits) | dup]), collapse = ", "),
        call. = FALSE
      )
    }
    spec[[row_col]] <- hits
  }

  spec$.row_order <- seq_len(nrow(spec))
  spec <- spec[order(suppressWarnings(as.integer(spec[[row_col]])), decreasing = TRUE), , drop = FALSE]

  df_result <- df
  audit_parts <- list()
  for (i in seq_len(nrow(spec))) {
    values <- if ("values" %in% names(spec)) {
      spec$values[[i]]
    } else if ("value" %in% names(spec)) {
      spec$value[[i]]
    } else {
      NULL
    }

    cas_value <- if ("cas_value" %in% names(spec)) spec$cas_value[[i]] else NA_character_
    resolved <- resolve_review_row(
      df_result,
      name_cols = name_cols,
      row_index = spec[[row_col]][[i]],
      spec = list(
        name_action = spec$action[[i]],
        name_parts = values,
        cas_parts = cas_value,
        pairing = if (all(is_blank_text(cas_value))) "broadcast" else "position"
      ),
      cas_cols = cas_cols
    )
    df_result <- resolved$cleaned_data
    if ("note" %in% names(spec) && !is_blank_text(spec$note[[i]])) {
      resolved$audit_trail$reason <- paste0(resolved$audit_trail$reason, " (note: ", spec$note[[i]], ")")
    }
    audit_parts[[length(audit_parts) + 1L]] <- resolved$audit_trail
  }

  list(
    cleaned_data = df_result,
    audit_trail = dplyr::bind_rows(audit_parts)
  )
}

is_blank_text <- function(x) {
  mapped <- map_repeated_text(x, is_blank_text)
  if (!is.null(mapped)) {
    return(mapped)
  }
  is.na(x) | !nzchar(trimws(as.character(x)))
}

# Row positions whose first Name and first CASRN column equal a resolution key.
# A blank casrn matches a blank CAS only, so a decision never spreads to a
# same-named row that carries its own CAS.
keyed_resolution_rows <- function(df, name_col, cas_col, name, casrn) {
  cas <- if (is.na(cas_col)) rep(NA_character_, nrow(df)) else as.character(df[[cas_col]])
  same_name <- !is.na(df[[name_col]]) & as.character(df[[name_col]]) == name
  which(same_name & if (is_blank_text(casrn)) is_blank_text(cas) else !is.na(cas) & cas == casrn)
}

# Rewrite row-keyed resolutions by name + CASRN so a replay survives rows
# moving in the input. Returns NULL when the rewrite would change which rows
# are resolved or how: rows sharing a key decided differently or only in part.
key_multi_analyte_resolutions <- function(df, resolutions, name_col, cas_col) {
  spec <- tibble::as_tibble(resolutions)
  row_col <- intersect(c("row_index", "row"), names(spec))[1]
  if (is.na(row_col)) {
    return(spec)
  }
  if (is.na(name_col)) {
    return(NULL)
  }

  pos <- suppressWarnings(as.integer(spec[[row_col]]))
  if ("original_row_id" %in% names(df)) {
    pos <- match(pos, df$original_row_id)
  }
  parts <- if ("values" %in% names(spec)) {
    lapply(spec$values, normalize_multi_analyte_values)
  } else if ("value" %in% names(spec)) {
    lapply(spec$value, normalize_multi_analyte_values)
  } else {
    rep(list(character(0)), nrow(spec))
  }
  value <- vapply(parts, paste, character(1), collapse = "; ")

  keyed <- tibble::tibble(
    name = as.character(df[[name_col]][pos]),
    casrn = if (is.na(cas_col)) NA_character_ else as.character(df[[cas_col]][pos]),
    action = vapply(spec$action, normalize_multi_analyte_action, character(1), USE.NAMES = FALSE),
    value = value,
    cas_value = if ("cas_value" %in% names(spec)) as.character(spec$cas_value) else NA_character_,
    note = if ("note" %in% names(spec)) as.character(spec$note) else NA_character_
  )
  for (col in c("casrn", "value", "cas_value", "note")) {
    keyed[[col]][is_blank_text(keyed[[col]])] <- NA_character_
  }
  keyed <- dplyr::distinct(keyed)

  # A part holding ";" would be re-split on the way back in.
  round_trips <- identical(lapply(value, normalize_multi_analyte_values), parts)
  if (!round_trips || anyDuplicated(pos) || anyNA(keyed$name) || anyDuplicated(keyed[c("name", "casrn")])) {
    return(NULL)
  }
  rows <- lapply(seq_len(nrow(keyed)), function(i) {
    keyed_resolution_rows(df, name_col, cas_col, keyed$name[i], keyed$casrn[i])
  })
  if (!setequal(unlist(rows), pos)) {
    return(NULL)
  }
  keyed[!vapply(keyed, function(x) all(is.na(x)), logical(1))]
}

# Rebuild the keyed resolution table from the lineage columns that
# resolve_review_row() leaves on resolved rows, so the app can replay decisions
# it applied by row position, also after a workbook upload. Stops when
# replaying the table would not give this data back.
# ponytail: one round of decisions and the first Name column only. A child row
# resolved again, or a mixture in a later Name column, stops here; record the
# decisions at apply time if those cases matter.
multi_analyte_resolutions_from_lineage <- function(df, name_col, cas_col, audit = NULL) {
  done <- which(!is.na(df[["multi_analyte_resolution"]]))
  if (!length(done) || is.na(name_col)) {
    return(NULL)
  }
  lineage <- function(col) {
    if (col %in% names(df)) as.character(df[[col]][done]) else rep(NA_character_, length(done))
  }
  audit <- tibble::as_tibble(audit %||% empty_cleaning_audit())
  audit <- audit[audit$step %in% "multi_analyte_resolution", , drop = FALSE]
  rows <- tibble::tibble(
    name = lineage("multi_analyte_source_value"),
    casrn = lineage("multi_analyte_source_cas"),
    action = sub("keep_combined", "keep", lineage("multi_analyte_resolution"), fixed = TRUE),
    part = as.integer(df$multi_analyte_part_index[done]),
    count = as.integer(df$multi_analyte_part_count[done]),
    part_name = as.character(df[[name_col]][done]),
    cas_value = lineage("multi_analyte_cas_parts"),
    note = stringr::str_match(audit$reason, " \\(note: (.*)\\)$")[, 2][
      match(multi_analyte_row_id(df, done), audit$row_id)
    ]
  )
  rows$casrn[is_blank_text(rows$casrn)] <- NA_character_
  open <- df[-done, , drop = FALSE]

  keyed <- lapply(split(rows, vctrs::vec_group_id(rows[c("name", "casrn")])), function(g) {
    n <- g$count[1]
    part_names <- lapply(seq_len(n), function(i) unique(g$part_name[g$part %in% i]))
    reproducible <- !is.na(g$name[1]) &&
      length(unique(g$action)) == 1L &&
      length(unique(g$cas_value)) == 1L &&
      all(g$count %in% n) &&
      all(lengths(part_names) == 1L) &&
      all(tabulate(g$part, n) == nrow(g) / n) &&
      # A kept name that is not the source value was read from another column.
      (g$action[1] != "keep" || all(g$part_name %in% g$name[1])) &&
      !length(keyed_resolution_rows(open, name_col, cas_col, g$name[1], g$casrn[1]))
    value <- switch(
      g$action[1],
      keep = NA_character_,
      rename = part_names[[1]][1],
      paste(unlist(part_names), collapse = "; ")
    )
    # A part holding ";" would be re-split on the way back in.
    if (reproducible && g$action[1] == "split") {
      reproducible <- identical(normalize_multi_analyte_values(value), unlist(part_names))
    }
    tibble::tibble(
      name = g$name[1],
      casrn = g$casrn[1],
      action = g$action[1],
      value = value,
      cas_value = g$cas_value[1],
      note = g$note[!is.na(g$note)][1],
      reproducible = reproducible
    )
  })
  keyed <- dplyr::bind_rows(keyed)
  bad <- !keyed$reproducible
  if (any(bad) || !all(audit$field %in% c(name_col, cas_col))) {
    stop(
      "Multi-analyte decisions cannot be replayed by name and CASRN",
      if (any(bad)) paste0(" for: ", paste(keyed$name[bad], collapse = " | ")),
      ". Rows sharing a name and CASRN were resolved differently, only in part, more than once, ",
      "or outside the first Name column.",
      call. = FALSE
    )
  }
  keyed$reproducible <- NULL
  keyed[!vapply(keyed, function(x) all(is.na(x)), logical(1))]
}

#' Apply staged review decisions in one batch
#'
#' Applies a set of [resolve_review_row()] specs keyed by row index. Decisions
#' are applied in descending row-index order so each positional split leaves the
#' earlier rows' positions intact.
#'
#' @param df Cleaned data frame.
#' @param name_cols Character vector of Name-tagged column names.
#' @param decisions Named list keyed by row index; each element is a `spec` list
#'   accepted by [resolve_review_row()].
#' @param cas_cols Character vector of CASRN-tagged column names.
#' @return List with `cleaned_data` and `audit_trail`.
#' @export
apply_review_resolutions <- function(df, name_cols, decisions, cas_cols = character(0)) {
  if (is.null(decisions) || length(decisions) == 0) {
    return(list(cleaned_data = df, audit_trail = empty_cleaning_audit()))
  }

  row_indices <- suppressWarnings(as.integer(names(decisions)))
  order_desc <- order(row_indices, decreasing = TRUE)

  df_result <- df
  audit_parts <- list()
  for (i in order_desc) {
    resolved <- resolve_review_row(
      df_result,
      name_cols = name_cols,
      row_index = row_indices[i],
      spec = decisions[[i]],
      cas_cols = cas_cols
    )
    df_result <- resolved$cleaned_data
    audit_parts[[length(audit_parts) + 1L]] <- resolved$audit_trail
  }

  list(
    cleaned_data = df_result,
    audit_trail = dplyr::bind_rows(audit_parts)
  )
}
