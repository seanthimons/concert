# Consensus Logic: DTXSID comparison across tagged columns
#
# Row-level classification and QC tier scoring for chemical inventory data.
# Consumes output from prototype_pipeline.R (map_results_to_rows).

# ============================================================================
# find_dtxsid_cols
# ============================================================================

#' Auto-detect DTXSID columns by name pattern
#'
#' @param df Data frame with lookup results
#' @return Character vector of column names matching "dtxsid" or "dtxsid_*"
#' @export
find_dtxsid_cols <- function(df) {
  if ("lookup_evidence_columns" %in% names(df)) {
    registry <- unique(as.character(df$lookup_evidence_columns))
    registry <- registry[!is.na(registry) & nzchar(registry)]
    cols <- unique(unlist(strsplit(registry, ";", fixed = TRUE), use.names = FALSE))
    return(intersect(cols, names(df)))
  }
  grep("^dtxsid$|^dtxsid_", names(df), value = TRUE)
}

source_column_name <- function(dtxsid_col) {
  if (identical(dtxsid_col, "dtxsid")) {
    return("Name")
  }
  sub("^dtxsid_", "", dtxsid_col)
}

tagged_lookup_source <- function(col, column_tags) {
  source <- source_column_name(col)
  if (!source %in% names(column_tags) && startsWith(source, "lookup_")) {
    # map_results_to_rows protects existing input fields with a lookup_ prefix.
    source <- sub("^lookup_", "", source)
    while (!source %in% names(column_tags) && endsWith(source, "_lookup")) {
      source <- sub("_lookup$", "", source)
    }
  }
  source
}

source_field_column <- function(dtxsid_col, prefix) {
  if (identical(dtxsid_col, "dtxsid")) {
    return(prefix)
  }
  sub("^dtxsid_", paste0(prefix, "_"), dtxsid_col)
}

is_wqx_tier <- function(x) {
  !is.na(x) & grepl("^wqx_", x)
}

normalize_identity_evidence_name <- function(x) {
  x <- as.character(x)
  x[is.na(x)] <- NA_character_
  normalized <- gsub("[^a-z0-9]+", "", tolower(x))
  normalized[!nzchar(normalized)] <- NA_character_
  normalized
}

is_wqx_evidence_only <- function(id, tier, preferred) {
  is.na(id) & is_wqx_tier(tier) & !is.na(preferred) & nzchar(trimws(preferred))
}

find_wqx_evidence_only_cols <- function(df, dtxsid_cols, row_idx) {
  cols <- character(0)
  for (col in dtxsid_cols) {
    tier_col <- source_field_column(col, "source_tier")
    pref_col <- source_field_column(col, "preferredName")
    if (!tier_col %in% names(df) || !pref_col %in% names(df)) {
      next
    }

    dtxsid_val <- df[[col]][row_idx]
    tier_val <- as.character(df[[tier_col]][row_idx])
    pref_val <- as.character(df[[pref_col]][row_idx])

    if (is_wqx_evidence_only(dtxsid_val, tier_val, pref_val)) {
      cols <- c(cols, col)
    }
  }
  cols
}

# Each WQX-only name must match some ID-backed name on the same row.
# A row without any usable ID-backed names cannot establish a conflict.
wqx_evidence_conflicts <- function(df, dtxsid_cols, rows) {
  conflict <- rep(FALSE, nrow(df))
  if (!length(rows)) {
    return(conflict)
  }

  evidence <- lapply(dtxsid_cols, function(col) {
    tier <- df[[source_field_column(col, "source_tier")]]
    pref <- df[[source_field_column(col, "preferredName")]]
    if (is.null(tier) || is.null(pref)) {
      return(integer())
    }
    rows[is_wqx_evidence_only(df[[col]][rows], as.character(tier[rows]), as.character(pref[rows]))]
  })
  mixed <- unique(unlist(evidence, use.names = FALSE))
  if (!length(mixed)) {
    return(conflict)
  }

  # Include the row number in each key so matches cannot cross rows.
  named_id <- rep(FALSE, nrow(df))
  keys <- vector("list", length(dtxsid_cols))
  for (j in seq_along(dtxsid_cols)) {
    col <- dtxsid_cols[j]
    pref <- df[[source_field_column(col, "preferredName")]]
    if (is.null(pref)) {
      next
    }
    idx <- mixed[!is.na(df[[col]][mixed])]
    name <- normalize_identity_evidence_name(pref[idx])
    valid <- !is.na(name)
    if (!any(valid)) {
      next
    }
    named_id[idx[valid]] <- TRUE
    keys[[j]] <- paste(idx[valid], name[valid], sep = ":")
  }
  keys <- unlist(keys, use.names = FALSE)
  for (j in seq_along(dtxsid_cols)) {
    idx <- evidence[[j]]
    idx <- idx[named_id[idx]]
    if (!length(idx)) {
      next
    }
    pref <- df[[source_field_column(dtxsid_cols[j], "preferredName")]]
    name <- normalize_identity_evidence_name(pref[idx])
    mismatch <- !is.na(name) & !paste(idx, name, sep = ":") %in% keys
    conflict[idx[mismatch]] <- TRUE
  }
  conflict
}

# ============================================================================
# compute_qc_tier
# ============================================================================

#' Compute numeric QC tier for a consensus classification
#'
#' @param status Character: "agree", "agree_caveat", "disagree", "single", "error"
#' @param n_matched Integer: number of columns that matched (had same DTXSID)
#' @param n_total Integer: number of tagged columns that apply to the row (K).
#'   [classify_consensus()] counts only the columns listed in the row's
#'   `lookup_evidence_columns`, so a row without an extracted CAS does not
#'   count that column and its tier number is one smaller than before 0.6.14.
#' @return Integer QC tier (1 = best, K+1 = worst)
#' @export
compute_qc_tier <- function(status, n_matched, n_total) {
  tier <- switch(
    status,
    "agree" = 1L,
    "agree_caveat" = 1L + as.integer(n_total - n_matched),
    "single" = as.integer(n_total),
    "wqx" = as.integer(n_total),
    "disagree" = as.integer(n_total + 1L),
    "error" = as.integer(n_total + 2L),
    NA_integer_
  )
  tier
}

# ============================================================================
# classify_consensus
# ============================================================================

#' Classify consensus across tagged columns for each row
#'
#' NOTE: This function returns status values "agree", "agree_caveat", "single",
#' "wqx", "disagree", and "error". Downstream code (manual validation flow, retry merge)
#' may add additional status values: "manual" (manually-entered DTXSID) and
#' "unresolvable" (error persisting after retry).
#'
#' A qualifier fallback without confirming CAS evidence stays in `disagree`
#' for manual review even when it is the only candidate.
#'
#' @param df Data frame with DTXSID columns from map_results_to_rows()
#' @param dtxsid_cols Character vector of DTXSID column names to compare
#' @return Original df with added columns: consensus_status, consensus_dtxsid,
#'         consensus_source, qc_tier
#' @export
classify_consensus <- function(df, dtxsid_cols) {
  classify_lookup_consensus(df, dtxsid_cols, NULL)
}

classify_lookup_consensus <- function(df, dtxsid_cols, inputs) {
  row_k <- rep.int(length(dtxsid_cols), nrow(df))
  if ("lookup_evidence_columns" %in% names(df)) {
    registry <- as.character(df$lookup_evidence_columns)
    patterns <- unique(registry)
    counts <- vapply(
      strsplit(patterns, ";", fixed = TRUE),
      function(cols) length(intersect(cols, dtxsid_cols)),
      integer(1)
    )
    row_k <- counts[match(registry, patterns)]
  }

  # A name tied between equally ranked DTXSIDs (see search_exact) has no DTXSID
  # of its own. It agrees when every other source picks one of the tied DTXSIDs,
  # disagrees when another source picks something else, and with no other source
  # the row stays unresolved (error) so the candidates go to review.
  tie_conflict <- rep(FALSE, nrow(df))
  for (j in seq_along(dtxsid_cols)) {
    tie_col <- source_field_column(dtxsid_cols[j], "tied_dtxsids")
    if (!tie_col %in% names(df)) {
      next
    }
    for (i in which(!is.na(df[[tie_col]]) & is.na(df[[dtxsid_cols[j]]]))) {
      others <- vapply(dtxsid_cols[-j], function(col) as.character(df[[col]][i]), character(1))
      others <- unique(others[!is.na(others)])
      if (length(others) == 0) {
        next
      }
      tied_ids <- strsplit(df[[tie_col]][i], "; ", fixed = TRUE)[[1]]
      if (all(others %in% tied_ids)) {
        df[[dtxsid_cols[j]]][i] <- others[1]
        # The name column held every tied name, joined in the same order as the DTXSIDs. Keep the
        # settled DTXSID's name, or NA when a name itself holds "; " and the positions cannot line up.
        name_col <- source_field_column(dtxsid_cols[j], "preferredName")
        if (name_col %in% names(df) && !is.na(df[[name_col]][i])) {
          tied_names <- strsplit(df[[name_col]][i], "; ", fixed = TRUE)[[1]]
          aligned <- length(tied_names) == length(tied_ids)
          df[[name_col]][i] <- if (aligned) tied_names[match(others[1], tied_ids)] else NA_character_
        }
      } else {
        tie_conflict[i] <- TRUE
      }
    }
  }

  # Resolve ties before grouping CAS hits. Keep all original fields available
  # for review, including the competing IDs when one CAS maps inconsistently.
  duplicates <- list()
  if (!is.null(inputs) && length(dtxsid_cols) > 1L) {
    evidence <- cas_evidence(inputs, df)
    repeat_hits <- evidence[evidence$duplicate_cas, ]
    duplicates <- split(repeat_hits$position, repeat_hits$evidence_column)
    row_k <- row_k - tabulate(repeat_hits$position, nbins = nrow(df))
  }

  # Compare each independent source to the first ID on its row.
  n <- nrow(df)
  present <- integer(n)
  conflict <- rep(FALSE, n)
  consensus_dtxsid <- consensus_source <- consensus_name <- rep(NA_character_, n)
  wqx_source <- rep(NA_character_, n)
  for (col in dtxsid_cols) {
    hit <- !is.na(df[[col]])
    hit[duplicates[[col]]] <- FALSE
    id <- as.character(df[[col]])
    first <- hit & present == 0L
    conflict <- conflict | (hit & present > 0L & id != consensus_dtxsid)
    consensus_dtxsid[first] <- id[first]
    consensus_source[first] <- source_column_name(col)
    present <- present + hit

    # The first WQX source supplies the canonical name for rows without an ID.
    tier <- df[[source_field_column(col, "source_tier")]]
    if (is.null(tier)) {
      next
    }
    take <- which(is.na(wqx_source) & is_wqx_tier(tier))
    if (!length(take)) {
      next
    }
    wqx_source[take] <- source_column_name(col)
    pref <- df[[source_field_column(col, "preferredName")]]
    if (!is.null(pref)) consensus_name[take] <- as.character(pref[take])
  }

  has_wqx <- !is.na(wqx_source)
  consensus_name[present > 0L] <- NA_character_
  mixed <- which(has_wqx & present > 0L & !conflict)
  conflict <- conflict | wqx_evidence_conflicts(df, dtxsid_cols, mixed)

  consensus_status <- rep("disagree", n)
  consensus_status[present == 0L] <- "error"
  wqx_only <- present == 0L & has_wqx
  consensus_status[wqx_only] <- "wqx"
  consensus_source[wqx_only] <- wqx_source[wqx_only]
  consensus_status[!conflict & present == 1L] <- "single"
  agree <- !conflict & present > 1L
  consensus_status[agree & present == row_k] <- "agree"
  consensus_status[agree & present < row_k] <- "agree_caveat"
  consensus_source[agree] <- "consensus"

  # A stripped name alone cannot establish which qualified substance was meant.
  consensus_status[tie_conflict | qualifier_fallback_holds(df, dtxsid_cols)] <- "disagree"
  disagree <- consensus_status == "disagree"
  consensus_dtxsid[disagree] <- NA_character_
  consensus_source[disagree] <- NA_character_

  qc_tier <- integer(n)
  for (status in unique(consensus_status)) {
    idx <- consensus_status == status
    qc_tier[idx] <- compute_qc_tier(status, present[idx], row_k[idx])
  }

  df$consensus_status <- consensus_status
  df$consensus_dtxsid <- consensus_dtxsid
  df$consensus_source <- consensus_source
  df$consensus_name <- consensus_name
  df$qc_tier <- qc_tier

  df
}

# ============================================================================
# init_resolution_state
# ============================================================================

#' Initialize resolution state on a classified data frame
#'
#' Adds .pinned column (FALSE), .manual_entry column (FALSE), public
#' row_flag column (NA_character_), and row_flag_reason column
#' (NA_character_) if not already present. Also adds
#' .resolution_method and .resolution_reason to track decisions. The reason
#' records any hold for a stripped name without confirming CAS evidence.
#'
#' Valid .resolution_method values: "auto", "suggested-accept", "bulk-accept", "manual", NA.
#'
#' @param df Data frame (typically output of classify_consensus)
#' @return df with .pinned, .manual_entry, row_flag, row_flag_reason, .resolution_method, and .resolution_reason columns
#' @export
init_resolution_state <- function(df) {
  if (!".pinned" %in% names(df)) {
    df$.pinned <- FALSE
  }
  if (!".manual_entry" %in% names(df)) {
    df$.manual_entry <- FALSE
  }
  if (!"row_flag" %in% names(df)) {
    df$row_flag <- NA_character_
  }
  if (!"row_flag_reason" %in% names(df)) {
    df$row_flag_reason <- NA_character_
  }
  if (!".resolution_method" %in% names(df)) {
    df$.resolution_method <- NA_character_
  }
  if (!".resolution_reason" %in% names(df)) {
    reason <- rep(NA_character_, nrow(df))
    reason[qualifier_fallback_holds(df, find_dtxsid_cols(df))] <- QUALIFIER_FALLBACK_HOLD
    df$.resolution_reason <- reason
  }
  df
}

# A verification flag records a decision; it cannot supply a missing identity.
# Reviewed WQX vocabulary names intentionally need not carry a DTXSID (#82).
verified_unresolved_rows <- function(df) {
  n <- nrow(df)
  field <- function(name) {
    if (name %in% names(df)) as.character(df[[name]]) else rep(NA_character_, n)
  }
  present <- function(x) !is.na(x) & nzchar(trimws(x))
  status <- field("consensus_status")
  reviewed_wqx <- !is.na(status) & status == "wqx" & present(field("consensus_name"))
  verified <- !is.na(field("row_flag")) & field("row_flag") == "VERIFIED"
  # Only a fully accepted suggestion leaves the queue; any remaining blocker keeps it (#92).
  accepted <- if (n) accepted_suggestion_rows(df) & identity_review_state(df)$identity_eligible else logical()
  unresolved <- status %in% c("error", "unresolvable", "disagree", "suggested") & !accepted
  verified & (unresolved | (!present(field("consensus_dtxsid")) & !reviewed_wqx))
}

# Explicitly reviewed vocabulary evidence may legitimately remain identifier-free.
reviewed_wqx_rows <- function(df) {
  name <- identity_col(df, "consensus_name")
  identity_col(df, "consensus_status") %in%
    "wqx" &
    !is.na(name) &
    nzchar(trimws(name)) &
    (identity_col(df, "row_flag") %in%
      "VERIFIED" |
      identity_col(df, "consensus_source") %in% "manual_wqx" |
      identity_col(df, ".resolution_method") %in% "manual_wqx" |
      (identity_col(df, ".pinned", FALSE) %in%
        TRUE &
        identity_col(df, ".resolution_method") %in% c("manual", "user-pick"))) &
    !identity_col(df, "row_flag") %in% c("FOLLOW-UP", "BAD") &
    !identity_col(df, "needs_review", FALSE) %in% TRUE
}

#' Valid row flag values
#'
#' @return Character vector of user-facing row flag values.
#' @export
valid_row_flags <- function() {
  c("BAD", "FOLLOW-UP", "VERIFIED")
}

#' Normalize a row flag value
#'
#' @param flag Character flag value, or NULL/NA/""/"CLEAR" to unset.
#' @return A valid uppercase flag, or NA_character_ when unset.
#' @export
normalize_row_flag <- function(flag) {
  if (is.null(flag) || length(flag) == 0 || is.na(flag[1])) {
    return(NA_character_)
  }

  normalized <- toupper(trimws(as.character(flag[1])))
  if (normalized %in% c("", "CLEAR")) {
    return(NA_character_)
  }

  valid_flags <- valid_row_flags()
  if (!normalized %in% valid_flags) {
    stop(
      "Invalid row_flag '",
      flag[1],
      "'. Valid flags are: ",
      paste(valid_flags, collapse = ", "),
      call. = FALSE
    )
  }

  normalized
}

normalize_row_flag_reason <- function(reason) {
  if (is.null(reason) || length(reason) == 0 || is.na(reason[1])) {
    return(NA_character_)
  }

  normalized <- trimws(as.character(reason[1]))
  if (!nzchar(normalized)) {
    return(NA_character_)
  }

  normalized
}

#' Set one row flag
#'
#' @param df Resolution state data frame.
#' @param row_idx Integer row index to update.
#' @param flag Flag value, or NULL/NA/""/"CLEAR" to unset.
#' @param reason Optional reviewer reason for BAD/FOLLOW-UP/follow-up flags.
#' @return Updated resolution state.
#' @export
set_row_flag <- function(df, row_idx, flag, reason = NULL) {
  set_row_flags(df, row_idx, flag, reason = reason)
}

#' Set row flags in bulk
#'
#' @param df Resolution state data frame.
#' @param row_indices Integer row indices to update.
#' @param flag Flag value, or NULL/NA/""/"CLEAR" to unset.
#' @param reason Optional reviewer reason to apply to all updated rows.
#' @return Updated resolution state.
#' @export
set_row_flags <- function(df, row_indices, flag, reason = NULL) {
  df <- init_resolution_state(df)

  if (is.null(row_indices) || length(row_indices) == 0) {
    return(df)
  }

  if (
    anyNA(row_indices) ||
      any(row_indices != as.integer(row_indices)) ||
      any(row_indices < 1L) ||
      any(row_indices > nrow(df))
  ) {
    stop("row_indices must be valid 1-based row positions.", call. = FALSE)
  }

  row_indices <- as.integer(row_indices)
  normalized_flag <- normalize_row_flag(flag)
  normalized_reason <- normalize_row_flag_reason(reason)

  df$row_flag[row_indices] <- normalized_flag
  df$row_flag_reason[row_indices] <- if (is.na(normalized_flag)) {
    NA_character_
  } else {
    normalized_reason
  }
  df
}

# ============================================================================
# get_resolution_options
# ============================================================================

RESOLUTION_STATUSES <- c("disagree", "auto_resolved", "suggested")

resolution_tier_label <- function(tier) {
  # Source tier human-readable labels
  tier_labels <- c(
    "exact" = "Exact match",
    "exact_tied" = "Exact match (tied)",
    "qualifier_fallback" = "Qualifier fallback",
    "cas" = "CAS lookup",
    "starts_with" = "Starts-with",
    "miss" = "No match",
    "cas_no_match" = "No match",
    "cas_invalid" = "No match",
    "wqx_exact" = "WQX Exact",
    "wqx_alias" = "WQX Alias",
    "wqx_fuzzy" = "WQX Fuzzy"
  )

  label <- unname(tier_labels[as.character(tier)])
  label[is.na(label)] <- "Unknown"
  label
}

resolution_column <- function(df, col, rows) {
  field <- function(prefix, default = NA_character_) {
    key <- source_field_column(col, prefix)
    if (key %in% names(df)) df[[key]][rows] else rep(default, length(rows))
  }
  id <- df[[col]][rows]
  preferred <- field("preferredName")
  tier <- field("source_tier")
  evidence <- is_wqx_evidence_only(id, as.character(tier), as.character(preferred))
  list(id = id, preferred = preferred, tier = tier, rank = field("rank", NA_real_), evidence = evidence)
}

#' Get available resolution options for a disagree row
#'
#' Returns rich metadata for each option including DTXSID, preferredName, and rank.
#' Options are sorted by rank (best match first, lowest rank number).
#'
#' @param df Classified data frame
#' @param row_idx Integer row index
#' @param dtxsid_cols Character vector of DTXSID column names
#' @param enrichment_cache Optional enrichment cache with CASRN, molecular
#'   formula, and molecular weight columns for DTXSID options.
#' @return Named list of column_name = list(dtxsid, preferredName, rank) for columns with data.
#'         Sorted by rank (best first). Empty list if row is not "disagree".
#' @export
get_resolution_options <- function(df, row_idx, dtxsid_cols, enrichment_cache = NULL) {
  if (!df$consensus_status[row_idx] %in% RESOLUTION_STATUSES) {
    return(list())
  }

  options <- list()
  for (col in dtxsid_cols) {
    option <- resolution_column(df, col, row_idx)
    val <- option$id
    if (!is.na(val) || option$evidence) {
      # Enrichment metadata from cache
      enrich_casrn <- NA_character_
      enrich_formula <- NA_character_
      enrich_mw <- NA_real_
      if (!is.na(val) && !is.null(enrichment_cache) && nrow(enrichment_cache) > 0) {
        match_idx <- which(enrichment_cache$dtxsid == val)
        if (length(match_idx) > 0) {
          enrich_casrn <- enrichment_cache$casrn[match_idx[1]]
          enrich_formula <- enrichment_cache$molecular_formula[match_idx[1]]
          enrich_mw <- enrichment_cache$molecular_weight[match_idx[1]]
        }
      }

      options[[col]] <- list(
        dtxsid = val,
        preferredName = option$preferred,
        rank = option$rank,
        source_column = source_column_name(col),
        source_tier = resolution_tier_label(option$tier),
        casrn = enrich_casrn,
        molecular_formula = enrich_formula,
        molecular_weight = enrich_mw,
        evidence_only = option$evidence
      )
    }
  }

  # Sort by rank (lowest/best first), NAs last
  if (length(options) > 1) {
    ranks <- sapply(options, function(o) if (is.na(o$rank)) Inf else as.numeric(o$rank))
    options <- options[order(ranks)]
  }

  options
}

# ============================================================================
# score_one_candidate
# ============================================================================

#' Token Jaccard similarity between two names
#'
#' Lowercase alphanumeric word overlap. Shared prefixes such as "Total" or
#' "Phosphorus" do not rescue names whose distinguishing token differs.
#'
#' @param a,b Character vectors of names (recycled).
#' @return Numeric vector in `[0, 1]`; NA where either name is missing.
#' @keywords internal
name_token_similarity <- function(a, b) {
  tokens <- function(x) lapply(strsplit(tolower(x), "[^a-z0-9]+"), function(t) unique(t[nzchar(t)]))
  sim <- as.numeric(mapply(
    function(x, y) {
      # Each token occurs once, so the shared count also gives the union size.
      shared <- sum(x %in% y)
      shared / max(length(x) + length(y) - shared, 1L)
    },
    tokens(a),
    tokens(b),
    USE.NAMES = FALSE
  ))
  sim[is.na(a) | is.na(b)] <- NA_real_
  sim
}

#' Compute similarity score for a single candidate against an input name
#'
#' Score formula (per D-03): max(JW(input, preferredName, synonym_1, ..., synonym_N)).
#' If candidate rank <= 3, add +0.05 bonus. Clamp final score to `[0, 1]`.
#' All synonym tiers treated equally (per D-04).
#'
#' @param input_name Character scalar -- user's original chemical name (per D-07)
#' @param preferred_name Character scalar -- candidate's CompTox preferred name (NA allowed)
#' @param synonyms_str Character scalar -- pipe-joined synonyms from enrichment cache (NA allowed)
#' @param rank Numeric scalar -- candidate's rank value (NA allowed; bonus only if <= 3)
#' @return Numeric scalar in `[0, 1]`, or NA_real_ if no valid comparison possible
#' @export
score_one_candidate <- function(input_name, preferred_name, synonyms_str, rank) {
  if (is.na(input_name) || nchar(trimws(input_name)) == 0) {
    return(NA_real_)
  }

  syns <- if (!is.na(synonyms_str)) strsplit(synonyms_str, "|", fixed = TRUE)[[1]] else character(0)
  score_candidate_names(input_name, list(c(preferred_name, syns)), rank)
}

# Compare aligned input/alias pairs in one call. Starting a thread pool for
# every short synonym list costs more than the actual Jaro comparisons.
score_candidate_names <- function(input, aliases, rank) {
  scores <- rep(NA_real_, length(input))
  group <- rep(seq_along(input), lengths(aliases))
  words <- unlist(aliases, use.names = FALSE)
  keep <- !is.na(words) & nzchar(trimws(words))
  if (!any(keep)) {
    return(scores)
  }
  group <- group[keep]
  sims <- 1 - stringdist::stringdist(tolower(input)[group], tolower(words[keep]), method = "jw", nthread = 1L)
  best <- vapply(split(sims, group), max, numeric(1), na.rm = TRUE)
  idx <- as.integer(names(best))
  bonus <- ifelse(!is.na(rank[idx]) & rank[idx] <= 3, 0.05, 0)
  scores[idx] <- pmin(1, best + bonus)
  scores
}

# Keep unresolved ties separate from selectable lookup columns. A semicolon
# inside a label can break alignment. Fall back to ID-keyed enrichment then.
tied_candidates <- function(state, col, rows) {
  ties <- state[[source_field_column(col, "tied_dtxsids")]]
  if (is.null(ties)) {
    return(NULL)
  }
  idx <- rows[is.na(state[[col]][rows]) & !is.na(ties[rows]) & nzchar(ties[rows])]
  if (!length(idx)) {
    return(NULL)
  }
  ids <- strsplit(ties[idx], "; *")
  labels <- strsplit(as.character(identity_col(state, source_field_column(col, "preferredName"))[idx]), "; *")
  sizes <- lengths(ids)
  mismatch <- lengths(labels) != sizes
  labels[mismatch] <- lapply(sizes[mismatch], function(n) rep(NA_character_, n))
  tibble::tibble(
    row = rep(idx, sizes),
    id = unlist(ids, use.names = FALSE),
    preferred = unlist(labels, use.names = FALSE)
  )
}

# Keep aliases and ranks attached to each source until the best match for
# each distinct substance has been computed.
candidate_scores <- function(state, cache, cols, tags, rows = which(state$consensus_status == "disagree")) {
  out <- tibble::tibble(best = rep(NA_real_, nrow(state)), column = NA_character_, runner_up = NA_real_)
  name_cols <- names(tags)[tags == "Name"]
  if (!length(name_cols) || !length(rows) || !length(cols)) {
    return(out)
  }
  input <- as.character(state[[name_cols[1]]])
  rows <- rows[!is.na(input[rows]) & nzchar(trimws(input[rows]))]
  parts <- lapply(cols, function(col) {
    idx <- rows[!is.na(state[[col]][rows])]
    candidates <- tibble::tibble(
      row = idx,
      id = state[[col]][idx],
      preferred = as.character(identity_col(state, source_field_column(col, "preferredName"))[idx])
    )
    tied <- tied_candidates(state, col, rows)
    if (!is.null(tied) && "preferredName" %in% names(cache)) {
      tied$preferred <- dplyr::coalesce(tied$preferred, cache$preferredName[match(tied$id, cache$dtxsid)])
    }
    candidates <- dplyr::bind_rows(candidates, tied)
    candidates$column <- rep(col, nrow(candidates))
    candidates$rank <- identity_col(state, source_field_column(col, "rank"), NA_real_)[candidates$row]
    candidates
  })
  options <- dplyr::bind_rows(parts)
  if (!nrow(options)) {
    return(out)
  }
  ids <- unique(options$id)
  keys <- match(options$id, ids)
  syns <- vector("list", length(ids))
  if ("synonyms" %in% names(cache)) {
    syns <- strsplit(as.character(cache$synonyms[match(ids, cache$dtxsid)]), "|", fixed = TRUE)
  }
  score <- rep(NA_real_, nrow(options))
  idx <- seq_along(score)
  for (block in split(idx, ceiling(idx / 256L))) {
    aliases <- Map(c, options$preferred[block], syns[keys[block]])
    score[block] <- score_candidate_names(input[options$row[block]], aliases, options$rank[block])
  }
  options$score <- score
  ranked <- options[order(options$row, -score), ]
  ranked <- ranked[!duplicated(ranked[c("row", "id")]), ]
  winners <- which(!duplicated(ranked$row))
  best <- ranked$row[winners]
  out$best[best] <- ranked$score[winners]
  out$column[best] <- ranked$column[winners]
  second <- winners[diff(c(winners, nrow(ranked) + 1L)) > 1L] + 1L
  out$runner_up[ranked$row[second]] <- ranked$score[second]
  # A third, unscored identity could defeat either apparent leader.
  out$runner_up[ranked$row[is.na(ranked$score)]] <- NA_real_
  out
}

# ============================================================================
# compute_similarity_scores
# ============================================================================

#' Compute similarity scores for all disagree rows in resolution_state
#'
#' For each disagree row, scores each candidate DTXSID by comparing the user's
#' original Name-tagged column value against the candidate's preferredName and
#' all cached synonyms. Separately stored tied identities contribute to the
#' comparison. Returns the best (max) candidate score per row.
#' Non-disagree rows get NA_real_.
#'
#' @param resolution_state Data frame with consensus_status, dtxsid_*, preferredName_*, rank_* columns
#' @param enrichment_cache Tibble with dtxsid and (optionally) synonyms columns
#' @param dtxsid_cols Character vector of dtxsid column names (e.g., c("dtxsid_Chemical", "dtxsid_CAS"))
#' @param column_tags Named list (col_name -> "Name"|"CASRN"|"Other") -- used to find input name column
#' @return resolution_state with similarity_score column added
#' @export
compute_similarity_scores <- function(resolution_state, enrichment_cache, dtxsid_cols, column_tags) {
  if (!any(column_tags == "Name", na.rm = TRUE)) {
    message("[scoring] No Name-tagged column found -- skipping similarity scoring")
  }
  scores <- candidate_scores(resolution_state, enrichment_cache, dtxsid_cols, column_tags)
  resolution_state$similarity_score <- scores$best
  resolution_state
}

# ============================================================================
# resolve_row
# ============================================================================

#' Resolve a single disagreement row by choosing a preferred column
#'
#' @param df Classified data frame
#' @param row_idx Integer row index
#' @param chosen_column Character: name of the dtxsid column to use
#' @param dtxsid_cols Character vector of DTXSID column names
#' @return Modified df with consensus filled and row pinned
#' @export
resolve_row <- function(df, row_idx, chosen_column, dtxsid_cols) {
  # Validate row status allows resolution (disagree, auto_resolved, or suggested)
  allowed_statuses <- c("disagree", "auto_resolved", "suggested")
  if (!df$consensus_status[row_idx] %in% allowed_statuses) {
    stop("Row ", row_idx, " cannot be resolved (status: ", df$consensus_status[row_idx], ")")
  }

  # Validate chosen_column exists and has data
  if (!chosen_column %in% dtxsid_cols) {
    stop("Column '", chosen_column, "' is not in dtxsid_cols")
  }

  val <- df[[chosen_column]][row_idx]
  pref_col <- source_field_column(chosen_column, "preferredName")
  tier_col <- source_field_column(chosen_column, "source_tier")
  pref_name <- if (pref_col %in% names(df)) as.character(df[[pref_col]][row_idx]) else NA_character_
  tier <- if (tier_col %in% names(df)) as.character(df[[tier_col]][row_idx]) else NA_character_
  is_wqx_evidence <- is.na(val) && is_wqx_tier(tier) && !is.na(pref_name) && nzchar(trimws(pref_name))
  if (is.na(val) && !is_wqx_evidence) {
    stop("Column '", chosen_column, "' has NA value for row ", row_idx)
  }

  # Initialize resolution state
  df <- init_resolution_state(df)

  # Set consensus
  df$consensus_status[row_idx] <- if (is_wqx_evidence) "wqx" else df$consensus_status[row_idx]
  df$consensus_dtxsid[row_idx] <- val
  if (is_wqx_evidence) {
    df$consensus_name[row_idx] <- pref_name
  }
  df$consensus_source[row_idx] <- source_column_name(chosen_column)
  df$.pinned[row_idx] <- TRUE
  df$.resolution_method[row_idx] <- "manual"
  # The reviewer overrode the hold; its reason no longer describes the row (#127).
  held <- isTRUE(startsWith(df$.resolution_reason[row_idx], "held:"))
  if (!is_wqx_evidence && unresolved_identity_conflicts(df)[row_idx]) {
    df$consensus_status[row_idx] <- "manual"
  }
  if (held) {
    df$.resolution_reason[row_idx] <- NA_character_
  }

  df
}

# ============================================================================
# apply_priority_chain
# ============================================================================

# Re-evaluate old automatic and bulk picks against the underlying lookup
# evidence. A saved pin may predate both the hold reason and verification.
unresolved_identity_conflicts <- function(df) {
  identity_col(df, "verification_status") %in%
    "conflicting_identity" |
    identity_col(df, ".resolution_reason") %in%
      c(
        EXACT_CAS_HOLD,
        ISOTOPE_CAS_HOLD,
        SCOPE_CAS_HOLD,
        QUALIFIED_CAS_HOLD,
        QUALIFIER_FALLBACK_HOLD,
        TIED_HOLD,
        TIED_CAS_HOLD,
        VERIFICATION_HOLD,
        INCOMPLETE_HOLD
      ) |
    unresolved_lookup_ties(df, find_dtxsid_cols(df))
}

# Rows a bulk path (priority chain, accept-all) must leave for a reviewer (#132).
bulk_blocked_rows <- function(df) {
  scope <- identity_scope_blockers(df)
  scope$scope |
    scope$conflict |
    scope$stale |
    unresolved_identity_conflicts(df) |
    identity_col(df, "row_flag") %in% c("BAD", "FOLLOW-UP")
}

#' Apply en masse column priority to resolve all non-pinned disagree rows
#'
#' @param df Classified data frame
#' @param priority_order Character vector of dtxsid column names ranked by preference
#' @param dtxsid_cols Character vector of all DTXSID column names
#' @return Modified df with consensus filled for resolved rows
#' @export
apply_priority_chain <- function(df, priority_order, dtxsid_cols) {
  df <- init_resolution_state(df)

  blocked <- bulk_blocked_rows(df)
  for (i in seq_len(nrow(df))) {
    # Only process disagree rows that are not pinned
    if (blocked[i] || !df$consensus_status[i] %in% "disagree") {
      next
    }
    if (isTRUE(df$.pinned[i])) {
      next
    }
    # Held rows need a reviewer; a bulk chain must not resolve them (#128).
    if (isTRUE(startsWith(df$.resolution_reason[i], "held:"))) {
      next
    }

    # Walk priority order, pick first with non-NA value
    for (col in priority_order) {
      val <- df[[col]][i]
      if (!is.na(val)) {
        df$consensus_dtxsid[i] <- val
        df$consensus_source[i] <- source_column_name(col)
        break
      }
    }
  }

  df
}

# ============================================================================
# classify_auto_resolve
# ============================================================================

QUALIFIER_FALLBACK_HOLD <- "held: stripped name requires matching CAS evidence"

qualifier_fallback_holds <- function(df, dtxsid_cols) {
  fallback <- unresolved <- rep(FALSE, nrow(df))
  cas_id <- fallback_id <- rep(NA_character_, nrow(df))
  for (col in dtxsid_cols) {
    tier <- df[[source_field_column(col, "source_tier")]]
    if (is.null(tier)) {
      next
    }
    stripped <- tier %in% "qualifier_fallback"
    fallback <- fallback | stripped
    unresolved <- unresolved | (stripped & is.na(df[[col]]))
    id <- df[[col]]
    cas <- tier %in% "cas" & !is.na(id)
    unresolved <- unresolved |
      (cas & !is.na(cas_id) & cas_id != id) |
      (stripped & !is.na(fallback_id) & fallback_id != id)
    cas_id[cas] <- id[cas]
    fallback_id[stripped] <- id[stripped]
  }
  fallback & (unresolved | is.na(cas_id) | cas_id != fallback_id)
}

# Consensus fills the lookup ID when the other sources select a tied member.
# Unsettled ties remain separate from the selected consensus ID, even on replay.
unresolved_lookup_ties <- function(df, cols) {
  unresolved <- rep(FALSE, nrow(df))
  for (col in cols) {
    tier <- identity_col(df, source_field_column(col, "source_tier"))
    ties <- identity_col(df, source_field_column(col, "tied_dtxsids"))
    unresolved <- unresolved | (is.na(df[[col]]) & (tier %in% "exact_tied" | (!is.na(ties) & nzchar(ties))))
  }
  unresolved
}

cas_conflict_reasons <- function(df, dtxsid_cols, column_tags, rows) {
  reason <- rep(NA_character_, nrow(df))
  if (!length(rows)) {
    return(reason)
  }
  name_cols <- names(column_tags)[column_tags == "Name"]
  # Older runs moved isomer labels into formula_extract_* during cleaning.
  fields <- intersect(c(name_cols, paste0("formula_extract_", name_cols)), names(df))
  qualified <- scoped <- rep(FALSE, length(rows))
  for (field in fields) {
    qualified <- qualified | stringr::str_detect(df[[field]][rows], ISOMER_OR_GRADE_PATTERN) %in% TRUE
    scoped <- scoped | grepl(REVIEW_SCOPE_PATTERN, df[[field]][rows], perl = TRUE)
  }
  cas_cols <- names(column_tags)[column_tags == "CASRN"]
  first_id <- rep(NA_character_, length(rows))
  has_cas <- has_exact <- has_isotope <- conflict <- rep(FALSE, length(rows))
  for (col in dtxsid_cols) {
    id <- df[[col]][rows]
    tier <- df[[source_field_column(col, "source_tier")]]
    source <- tagged_lookup_source(col, column_tags)
    from_cas <- if (is.null(tier)) source %in% cas_cols else tier[rows] %in% "cas"
    from_name <- !is.null(tier) && (source %in% name_cols || col == "dtxsid")
    exact <- if (from_name) tier[rows] %in% "exact" else FALSE
    # A perfect score against an expanded isotope name can be circular.
    isotope <- if (from_name) tier[rows] %in% "isotope_match" else FALSE
    has_isotope <- has_isotope | (isotope & !is.na(id))
    has_cas <- has_cas | (from_cas & !is.na(id))
    has_exact <- has_exact | (exact & !is.na(id))
    # Other fields can disagree even when the exact name and CAS agree.
    id[!qualified & !scoped & !from_cas & !exact & !isotope] <- NA_character_
    first_id <- dplyr::coalesce(first_id, id)
    conflict <- conflict | (!is.na(id) & id != first_id)
  }
  unresolved <- unresolved_lookup_ties(df, dtxsid_cols)[rows]
  reason[rows[unresolved]] <- TIED_HOLD
  reason[rows[unresolved & has_cas]] <- TIED_CAS_HOLD
  reason[rows[has_cas & conflict & has_exact]] <- EXACT_CAS_HOLD
  reason[rows[has_cas & conflict & has_isotope]] <- ISOTOPE_CAS_HOLD
  reason[rows[has_cas & conflict & scoped]] <- SCOPE_CAS_HOLD
  reason[rows[has_cas & conflict & qualified]] <- QUALIFIED_CAS_HOLD
  reason
}

INCOMPLETE_HOLD <- "held: incomplete comparison of competing identities"
VERIFICATION_HOLD <- "held: conflicting identity evidence requires review"
TIED_HOLD <- "held: unresolved tied lookup candidates"
TIED_CAS_HOLD <- "held: CAS lookup conflicts with tied candidates"
EXACT_CAS_HOLD <- "held: exact name and CAS lookup identify different substances"
ISOTOPE_CAS_HOLD <- "held: isotope name and CAS lookup identify different substances"
SCOPE_CAS_HOLD <- "held: chemical form or scope with conflicting CAS evidence"
QUALIFIED_CAS_HOLD <- "held: isomer or technical qualifier with conflicting CAS evidence"

#' Classify disagree rows as auto-resolved, suggested, or leave as disagree
#'
#' Runs after compute_similarity_scores(). For each disagree row, collects
#' per-candidate scores and applies threshold logic (D-01/D-02/D-03):
#'   - Auto-resolve: best score >= 0.95 AND gap >= 0.15
#'   - Suggest: best score >= 0.70 (but not auto-resolve eligible)
#'   - Leave as disagree: best score < 0.70
#'
#' A winning margin requires two distinct scored DTXSIDs and no unscored
#' competitors. A CAS outside an exact name tie requires manual review.
#' Unresolved conflicts cannot be automatically accepted.
#'
#' Rows are also held as disagree, with the reason in `.resolution_reason`,
#' when WQX name evidence conflicts with the DTXSID candidates, when a stripped
#' name lacks CAS confirmation, when a CAS hit conflicts with an exact or pre-resolved isotope name
#' or another match for a chemical form, family, isomer or technical grade, or when a
#' would-be suggestion's name has token Jaccard similarity below 0.5 with the input
#' (or either name is missing)
#' (see [name_token_similarity()]). Held rows are never bulk-accepted.
#'
#' @param resolution_state Data frame with consensus_status, similarity_score, dtxsid_*,
#'   preferredName_*, rank_* columns
#' @param enrichment_cache Tibble with dtxsid and (optionally) synonyms columns
#' @param dtxsid_cols Character vector of dtxsid column names
#' @param column_tags Named list (col_name -> "Name"|"CASRN"|"Other")
#' @param auto_threshold Numeric, minimum score for auto-resolve (default 0.95, per D-01)
#' @param gap_threshold Numeric, minimum gap between best and second-best (default 0.15, per D-03)
#' @param suggest_threshold Numeric, minimum score for suggestion (default 0.70, per D-02)
#' @return resolution_state with updated consensus_status, .pinned, .resolution_method,
#'   .resolution_reason, and .suggested_column columns
#' @export
classify_auto_resolve <- function(
  resolution_state,
  enrichment_cache,
  dtxsid_cols,
  column_tags,
  auto_threshold = 0.95,
  gap_threshold = 0.15,
  suggest_threshold = 0.70
) {
  classify_scored_candidates(
    mark_identity_scope(resolution_state, column_tags, dtxsid_cols),
    enrichment_cache,
    dtxsid_cols,
    column_tags,
    auto_threshold,
    gap_threshold,
    suggest_threshold
  )
}

classify_scored_candidates <- function(
  resolution_state,
  enrichment_cache,
  dtxsid_cols,
  column_tags,
  auto_threshold = 0.95,
  gap_threshold = 0.15,
  suggest_threshold = 0.70,
  scores = NULL,
  synonym_queries = NULL,
  primary = FALSE
) {
  resolution_state <- init_resolution_state(resolution_state)

  # Add .suggested_column column if not present
  if (!".suggested_column" %in% names(resolution_state)) {
    resolution_state$.suggested_column <- NA_character_
  }

  # Identify the Name-tagged column (same pattern as compute_similarity_scores)
  name_cols <- names(column_tags)[column_tags == "Name"]
  if (length(name_cols) == 0) {
    message("[classify_auto_resolve] No Name-tagged column found -- skipping classification")
    return(resolution_state)
  }
  name_col <- name_cols[1]

  # Only process non-pinned disagree rows
  # Use vectorized !is.na() + logical comparison rather than isTRUE() (scalar-only)
  pinned_vec <- !is.na(resolution_state$.pinned) & resolution_state$.pinned
  disagree_idx <- which(
    resolution_state$consensus_status == "disagree" & !pinned_vec
  )

  if (length(disagree_idx) == 0) {
    return(resolution_state)
  }

  # These rows are re-decided below; a reason or suggestion from an earlier run
  # is stale (#127).
  resolution_state$.resolution_reason[disagree_idx] <- NA_character_
  resolution_state$.suggested_column[disagree_idx] <- NA_character_

  # Pre-build column name -> source name map (avoids repeated lookups in loop)
  source_names <- stats::setNames(
    vapply(dtxsid_cols, source_column_name, character(1)),
    dtxsid_cols
  )

  # Held rows stay disagree so bulk acceptance can never pick them. Reasons are
  # assigned after the loop: per-row data frame writes dominate its cost.
  verification_conflict <- identity_col(resolution_state, "verification_status") %in% "conflicting_identity"
  # Primary verification provisionally flags every disagreement. Only a
  # freshly compared, complete win can clear that preliminary flag. A separate
  # verification reason or a conflict replayed outside this stage still holds.
  preliminary <- primary & verification_conflict & is.na(identity_col(resolution_state, "verification_reason"))
  held_reason <- cas_conflict_reasons(resolution_state, dtxsid_cols, column_tags, disagree_idx)
  fallback <- qualifier_fallback_holds(resolution_state, dtxsid_cols)
  wqx_conflict <- wqx_evidence_conflicts(resolution_state, dtxsid_cols, disagree_idx)

  if (is.null(scores)) {
    eligible <- disagree_idx[!fallback[disagree_idx] & !wqx_conflict[disagree_idx] & is.na(held_reason[disagree_idx])]
    scores <- candidate_scores(resolution_state, enrichment_cache, dtxsid_cols, column_tags, eligible)
  }

  for (i in disagree_idx) {
    if (fallback[i]) {
      held_reason[i] <- QUALIFIER_FALLBACK_HOLD
      next
    }
    input_name <- as.character(resolution_state[[name_col]][i])
    if (is.na(input_name) || nchar(trimws(input_name)) == 0) {
      next
    }

    # WQX name evidence carries no DTXSID, so it is never scored. Scoring the
    # rest would let a lone CAS hit win with a trivial gap.
    if (wqx_conflict[i]) {
      held_reason[i] <- "held: WQX name evidence conflicts with DTXSID candidates"
      next
    }

    if (!is.na(held_reason[i])) {
      next
    }

    best_score <- scores$best[i]
    best_col <- scores$column[i]
    if (is.na(best_score) || is.na(scores$runner_up[i]) || is.na(resolution_state[[best_col]][i])) {
      held_reason[i] <- INCOMPLETE_HOLD
      next
    }
    gap <- best_score - scores$runner_up[i]
    # Jaro rewards a shared prefix ("Phosphorus, total" vs "Phosphorus-31"), so a
    # suggestion must also share most name tokens. NA similarity fails closed.
    drift <- if (best_score >= suggest_threshold) {
      pref_col <- source_field_column(best_col, "preferredName")
      name_token_similarity(
        input_name,
        if (pref_col %in% names(resolution_state)) resolution_state[[pref_col]][i] else NA_character_
      )
    } else {
      NA_real_
    }

    if (best_score >= auto_threshold && gap >= gap_threshold) {
      # A review suggestion can still be informative, but similarity alone
      # cannot certify a winner over unresolved conflicting evidence.
      if (verification_conflict[i] && !preliminary[i]) {
        held_reason[i] <- VERIFICATION_HOLD
        next
      }
      # Auto-resolve: clear winner with sufficient margin
      resolution_state$consensus_status[i] <- "auto_resolved"
      resolution_state$.pinned[i] <- TRUE
      resolution_state$.resolution_method[i] <- "auto"
      resolution_state$.resolution_reason[i] <- sprintf(
        "score=%.2f, gap=%.2f, threshold=%.2f",
        best_score,
        gap,
        auto_threshold
      )
      resolution_state$consensus_dtxsid[i] <- resolution_state[[best_col]][i]
      resolution_state$consensus_source[i] <- source_names[[best_col]]
      resolution_state$.suggested_column[i] <- best_col
    } else if (best_score >= suggest_threshold && !isTRUE(drift >= 0.5)) {
      held_reason[i] <- sprintf("held: name token similarity=%.2f < 0.50", drift)
    } else if (best_score >= suggest_threshold) {
      # Suggest: good score but not conclusive enough to auto-resolve
      resolution_state$consensus_status[i] <- "suggested"
      # .pinned stays FALSE -- user must act
      resolution_state$.resolution_method[i] <- NA_character_
      resolution_state$.resolution_reason[i] <- sprintf(
        "score=%.2f, gap=%.2f, suggest_threshold=%.2f",
        best_score,
        gap,
        suggest_threshold
      )
      resolution_state$.suggested_column[i] <- best_col
    }
    # else: leave as "disagree" -- best score below suggest_threshold
  }

  held <- !is.na(held_reason)
  resolution_state$.resolution_reason[held] <- held_reason[held]
  # A disagree row had no winner when initial identity checks ran.
  chosen <- disagree_idx[!is.na(resolution_state$.suggested_column[disagree_idx])]
  resolved <- chosen[preliminary[chosen] & resolution_state$consensus_status[chosen] == "auto_resolved"]
  if (length(resolved)) {
    resolution_state$verification_status[resolved] <- NA_character_
  }
  recheck_scored_identity(resolution_state, chosen, column_tags, dtxsid_cols, synonym_queries)
}

# ============================================================================
# accept_all_suggestions
# ============================================================================

#' Accept all suggested resolutions in bulk
#'
#' For each row with consensus_status == "suggested" that is not pinned,
#' resolves to the best-scoring candidate (stored in .suggested_column).
#' Sets .resolution_method to "bulk-accept" and .pinned to TRUE.
#'
#' @param df Data frame with consensus_status, .suggested_column, dtxsid_* columns
#' @param dtxsid_cols Character vector of DTXSID column names
#' @return Modified df with suggested rows resolved
#' @export
accept_all_suggestions <- function(df, dtxsid_cols) {
  df <- init_resolution_state(df)

  blocked <- bulk_blocked_rows(df)
  for (i in seq_len(nrow(df))) {
    if (blocked[i] || is.na(df$consensus_status[i]) || df$consensus_status[i] != "suggested") {
      next
    }
    if (isTRUE(df$.pinned[i])) {
      next
    }

    best_col <- df$.suggested_column[i]
    if (is.na(best_col) || !best_col %in% dtxsid_cols) {
      next
    }

    val <- df[[best_col]][i]
    if (is.na(val)) {
      next
    }

    df$consensus_dtxsid[i] <- val
    df$consensus_source[i] <- source_column_name(best_col)
    df$.pinned[i] <- TRUE
    df$.resolution_method[i] <- "bulk-accept"
    # Preserve existing .resolution_reason from classification
  }

  df
}

# ============================================================================
# audit_bulk_accepted
# ============================================================================

#' List bulk-accepted pins that current identity holds would refuse
#'
#' The holds in [classify_auto_resolve()] and the bulk-accept blockers apply only
#' to new classification; rows pinned by [accept_all_suggestions()] replay from
#' saved sessions unchanged. This re-runs those holds over the existing
#' `"bulk-accept"` rows and lists the ones that would now be held, so they can be
#' re-reviewed (#128). It does not modify `df`.
#'
#' A row is listed when any of these holds:
#'   - WQX name evidence conflicts with the DTXSID candidates;
#'   - a CAS hit conflicts with an exact Name hit or another match for an
#'     isomer, technical grade, chemical form or family;
#'   - the accepted candidate's preferred name has token Jaccard similarity below
#'     0.5 with the input name, or either name is missing
#'     (see [name_token_similarity()]);
#'   - a current bulk blocker applies (identity scope, identity conflict, stale
#'     scope review, or a BAD/FOLLOW-UP row flag).
#'
#' @param df Resolution state with `.resolution_method`, `consensus_dtxsid`,
#'   `.suggested_column`, and `dtxsid_*`/`preferredName_*` columns.
#' @param dtxsid_cols Character vector of DTXSID column names.
#' @param column_tags Named list (col_name -> "Name"|"CASRN"|"Other"); the first
#'   Name-tagged column supplies the input name.
#' @return Tibble of rows that would now be held, with `row_id`, `input_name`,
#'   `consensus_dtxsid`, `accepted_name`, `token_similarity`, and `reason`.
#'   Zero rows when nothing needs re-review. `row_id` is the position in `df`.
#' @export
audit_bulk_accepted <- function(df, dtxsid_cols, column_tags) {
  df <- init_resolution_state(df)
  name_cols <- names(column_tags)[column_tags == "Name"]
  if (length(name_cols) == 0) {
    stop("audit_bulk_accepted() needs a Name-tagged column in column_tags.", call. = FALSE)
  }
  name_col <- name_cols[1]
  if (!name_col %in% names(df)) {
    stop("audit_bulk_accepted(): Name column '", name_col, "' is not in df.", call. = FALSE)
  }
  suggested <- identity_col(df, ".suggested_column")

  rows <- which(identity_col(df, ".resolution_method") %in% "bulk-accept")
  fallback <- qualifier_fallback_holds(df, dtxsid_cols)
  cas_conflict <- cas_conflict_reasons(df, dtxsid_cols, column_tags, rows)
  blocked <- bulk_blocked_rows(df)
  wqx_conflict <- wqx_evidence_conflicts(df, dtxsid_cols, rows)

  # The column the reviewer accepted: the recorded suggestion while it still
  # carries the pinned DTXSID, else whichever candidate does.
  accepted_name <- rep(NA_character_, nrow(df))
  for (i in rows) {
    pinned_id <- as.character(df$consensus_dtxsid[i])
    carries_id <- vapply(dtxsid_cols, function(c) identical(as.character(df[[c]][i]), pinned_id), logical(1))
    col <- if (!is.na(suggested[i]) && suggested[i] %in% dtxsid_cols[carries_id]) {
      suggested[i]
    } else if (any(carries_id)) {
      dtxsid_cols[carries_id][1]
    } else {
      NA_character_
    }
    pref_col <- if (is.na(col)) NA_character_ else source_field_column(col, "preferredName")
    if (!is.na(pref_col) && pref_col %in% names(df)) accepted_name[i] <- as.character(df[[pref_col]][i])
  }

  input_name <- as.character(df[[name_col]])
  similarity <- rep(NA_real_, nrow(df))
  similarity[rows] <- name_token_similarity(input_name[rows], accepted_name[rows])

  reason <- rep(NA_character_, nrow(df))
  for (i in rows) {
    reason[i] <- if (wqx_conflict[i]) {
      "held: WQX name evidence conflicts with DTXSID candidates"
    } else if (fallback[i]) {
      QUALIFIER_FALLBACK_HOLD
    } else if (!is.na(cas_conflict[i])) {
      cas_conflict[i]
    } else if (!isTRUE(similarity[i] >= 0.5)) {
      if (is.na(similarity[i])) {
        "held: name token similarity unavailable"
      } else {
        sprintf("held: name token similarity=%.2f < 0.50", similarity[i])
      }
    } else if (blocked[i]) {
      "blocked: identity scope, conflict, stale scope review, or row flag needs review"
    } else {
      NA_character_
    }
  }

  held <- which(!is.na(reason))
  tibble::tibble(
    row_id = held,
    input_name = input_name[held],
    consensus_dtxsid = as.character(df$consensus_dtxsid[held]),
    accepted_name = accepted_name[held],
    token_similarity = similarity[held],
    reason = reason[held]
  )
}
