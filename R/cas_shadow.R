shadow_cas <- function() identical(getOption("concert.cas_evidence"), "shadow")

# Score the specific number that was used. A different CAS elsewhere in the
# same cell cannot legitimize digits concatenated across unrelated tokens.
cas_confidence <- function(raw, cas, supplied) {
  confidence <- rep(NA_character_, length(raw))
  valid <- !is.na(cas)
  confidence[valid] <- "high"
  idx <- which(valid & (is.na(raw) | trimws(raw) != cas))
  if (!length(idx)) {
    return(confidence)
  }
  text <- raw[idx]
  number <- cas[idx]
  digits <- gsub("-", "", number, fixed = TRUE)
  literal <- stringr::str_detect(text, paste0("(?<![0-9])0*", number, "(?![0-9])"))
  labelled <- stringr::str_detect(
    text,
    paste0(cas_label_pattern, "0*", digits, "(?![0-9])")
  )
  repaired <- supplied & (grepl("^[0-9[:space:].*-]+$", text) | repair_cas_date_coercion(text)$repair == number)
  # An uninterrupted number or product code is ambiguous. Joining numeric
  # locants across words or commas is not a defensible CAS reconstruction.
  token <- stringr::str_detect(
    text,
    paste0("(?<![0-9])0*", gsub("(?<=[0-9])(?=[0-9])", "[-.]*", digits, perl = TRUE), "(?![0-9])")
  )
  confidence[idx] <- dplyr::case_when(
    literal ~ "high",
    repaired | labelled ~ "repaired",
    token ~ "ambiguous",
    TRUE ~ "rejected"
  )
  confidence
}

# Derive evidence after loading the primary result, including cache hits.
# Keep it out of the resolution data, fingerprints, and review group keys.
cas_evidence <- function(state, rs, synonym_queries = state$synonym_queries) {
  clean <- state$cleaning_result$cleaned_data
  tags <- state$merged_chemical_tags
  cols <- names(tags)[unlist(tags) %in% c("Name", "Other", "Synonym", "CASRN")]
  used <- cols[vapply(cols, function(col) any(!is_blank_text(clean[[col]])), logical(1))]
  suffixes <- lookup_suffixes(used, names(clean))
  original <- rs[["original_row_id"]] %||% seq_len(nrow(rs))
  raw <- state$clean_data
  input <- if ("original_row_id" %in% names(raw)) match(original, raw$original_row_id) else original
  parts <- lapply(used, function(col) {
    suffix <- suffixes[[col]]
    field <- paste0("dtxsid", suffix)
    tier <- identity_col(rs, paste0("source_tier", suffix))
    value <- as.character(clean[[col]])
    generated <- !col %in% names(raw) && startsWith(col, "cas_extract_")
    source <- if (generated) sub("^cas_extract_", "", col) else col
    if (!source %in% names(raw)) {
      source <- sub("_[0-9]+$", "", source)
    }
    supplied <- tags[[col]] == "CASRN"
    method <- if (generated) {
      "extracted"
    } else if (supplied) {
      "cas_field"
    } else {
      "name"
    }
    idx <- which(!is_blank_text(value) | !is.na(rs[[field]]))
    # A synonym list contributes the selected query, not the entire cell.
    query <- synonym_queries[[col]]
    if (!is.null(query)) {
      value[!is.na(query)] <- query[!is.na(query)]
    }
    fallback <- !supplied & tier[idx] %in% c("cas", "cas_no_match")
    number <- rep(NA_character_, length(idx))
    # CompTox may answer a bare CAS on the exact-name route before fallback.
    bare <- !supplied & !fallback & grepl("^[0-9-]+$", trimws(value[idx]))
    use <- supplied | fallback | bare
    number[use] <- as_cas(value[idx[use]])
    text <- as.character(identity_col(raw, source)[input[idx]])
    tibble::tibble(
      position = idx,
      row_index = original[idx],
      source_column = source,
      original_value = text,
      lookup_column = col,
      lookup_value = value[idx],
      evidence_column = field,
      method = ifelse(fallback, "name_fallback", ifelse(bare & !is.na(number), "cas_as_name", method)),
      casrn = number,
      confidence = cas_confidence(text, number, supplied && !generated),
      lookup_tier = tier[idx],
      dtxsid = identity_col(rs, field)[idx]
    )
  })
  evidence <- dplyr::bind_rows(parts)
  if (!length(parts)) {
    # Source DTXSIDs alone do not generate name or CAS lookups.
    evidence <- tibble::tibble(
      position = integer(),
      row_index = original[0],
      source_column = character(),
      original_value = character(),
      lookup_column = character(),
      lookup_value = character(),
      evidence_column = character(),
      method = character(),
      casrn = character(),
      confidence = character(),
      lookup_tier = character(),
      dtxsid = character()
    )
  }
  # Prefer explicit numbers to repairs and genuine CAS fields to fallbacks.
  # Different returned IDs for the same number must still disagree.
  hit <- !is.na(evidence$dtxsid)
  idx <- which(hit & !is.na(evidence$casrn))
  idx <- idx[order(
    match(evidence$confidence[idx], c("high", "repaired", "ambiguous", "rejected")),
    match(evidence$method[idx], c("cas_field", "extracted", "cas_as_name", "name_fallback"))
  )]
  duplicate <- rep(FALSE, nrow(evidence))
  duplicate[idx] <- duplicated(evidence[idx, c("position", "casrn", "dtxsid")])
  evidence$duplicate_cas <- duplicate
  evidence$counted <- hit & !duplicate & !evidence$confidence %in% c("ambiguous", "rejected")
  evidence
}

# Reclassify only affected rows on a copy. Review edits, flags and pinned
# decisions always take precedence over an automated comparison.
cas_shadow_report <- function(state) {
  rs <- state$resolution_state
  evidence <- state$cas_evidence
  n <- nrow(rs)
  pos <- seq_len(n)
  original <- rs[["original_row_id"]] %||% pos
  current <- state$accepted_identity_state$accepted_dtxsid
  weak <- evidence$confidence %in% c("ambiguous", "rejected")
  excluded <- weak | evidence$duplicate_cas
  protected <- rs$.pinned %in%
    TRUE |
    !is.na(rs$row_flag) |
    rs$consensus_status %in% "manual" |
    identity_decision_current_rows(rs)
  # Duplicate-only rows already use independent hits in live consensus.
  affected <- which(pos %in% evidence$position[weak] & !protected)
  proposed <- current
  status <- rs$consensus_status
  if (length(affected)) {
    trial <- rs[affected, , drop = FALSE]
    fields <- find_dtxsid_cols(trial)
    for (field in fields) {
      drop <- which(excluded & evidence$evidence_column == field)
      index <- which(affected %in% evidence$position[drop])
      if (!length(index)) {
        next
      }
      trial[[field]][index] <- NA_character_
      # Removed votes are not missing checks in the QC denominator.
      registry <- paste0(";", trial$lookup_evidence_columns[index], ";")
      registry <- gsub(paste0(";", field, ";"), ";", registry, fixed = TRUE)
      trial$lookup_evidence_columns[index] <- gsub("^;|;$", "", registry)
      for (label in c("source_tier", "tied_dtxsids")) {
        col <- source_field_column(field, label)
        if (col %in% names(trial)) trial[[col]][index] <- NA_character_
      }
    }
    trial <- classify_consensus(trial, fields)
    # Recheck name specificity and split protection with only surviving CAS
    # support. Retain the live conflict and service-failure safeguards.
    active <- unique(evidence$lookup_column)
    suffixes <- lookup_suffixes(active, names(state$cleaning_result$cleaned_data))
    quality <- assess_identity_quality(
      trial,
      state$merged_chemical_tags,
      suffixes,
      lapply(state$synonym_queries, `[`, affected)
    )
    trial$split_suppression_reason <- quality$split_suppression_reason
    keep <- trial$verification_reason %in%
      c("cas_lookup_failed", "inconsistent_cas_identity", "alternate_lookup_failed")
    trial$verification_reason[!keep] <- quality$verification_reason[!keep]
    status[affected] <- trial$consensus_status
    proposed[affected] <- identity_review_state(trial)$accepted_dtxsid
  }
  tibble::tibble(
    position = pos,
    row_index = original,
    current_status = rs$consensus_status,
    shadow_status = status,
    independent_hits = tabulate(evidence$position[evidence$counted], nbins = n),
    duplicate_cas = pos %in% evidence$position[evidence$duplicate_cas],
    weak_cas = pos %in% evidence$position[weak],
    protected = protected,
    current_accepted_dtxsid = current,
    shadow_accepted_dtxsid = proposed,
    would_hold = !is.na(current) & is.na(proposed),
    would_accept = is.na(current) & !is.na(proposed),
    would_reassign = !is.na(current) & !is.na(proposed) & current != proposed
  )
}
