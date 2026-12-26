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
    paste0("(?i)\\bCAS(?:RN|[ -]*(?:Reg\\. *)?No\\.?)?\\s*[:#]?\\s*0*", digits, "(?![0-9])")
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
cas_evidence <- function(state, rs) {
  clean <- state$cleaning_result$cleaned_data
  tags <- state$merged_chemical_tags
  cols <- names(tags)[unlist(tags) %in% c("Name", "Other", "Synonym", "CASRN")]
  used <- cols[vapply(cols, function(col) any(!is_blank_text(clean[[col]])), logical(1))]
  suffixes <- lookup_suffixes(used, names(clean))
  original <- rs$original_row_id %||% seq_len(nrow(rs))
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
    fallback <- !supplied & tier[idx] %in% c("cas", "cas_no_match")
    number <- rep(NA_character_, length(idx))
    use <- supplied | fallback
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
      method = ifelse(fallback, "name_fallback", method),
      casrn = number,
      confidence = cas_confidence(text, number, supplied && !generated),
      lookup_tier = tier[idx],
      dtxsid = identity_col(rs, field)[idx]
    )
  })
  dplyr::bind_rows(parts)
}
