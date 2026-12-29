generic_description <- function(x) {
  x <- tolower(trimws(x))
  x %in%
    c("fragrance", "perfume", "parfum", "surfactant", "pigment", "proprietary", "flavor", "colourant", "colorant") |
    grepl("^(pigment (red|green|blue|yellow|orange|violet|white|black|brown)|trade secret fragrance)$", x)
}

# Keep automated evidence intact so a reviewer can still pick the proposed substance.
assess_identity_quality <- function(df, tags, suffixes, synonym_queries = NULL) {
  tags <- tags[names(suffixes)]
  n <- nrow(df)
  selected <- df$consensus_dtxsid
  risk <- rep(NA_character_, n)
  corroborated <- rep(FALSE, n)
  for (col in names(tags)[unlist(tags) == "CASRN"]) {
    id <- identity_col(df, paste0("dtxsid", suffixes[[col]]))
    corroborated <- corroborated | (!is.na(selected) & !is.na(id) & selected == id)
  }
  # Require a whole preferred label and an independent CAS field. A
  # conjunction alone cannot distinguish a registered mixture from a list.
  name_cols <- names(tags)[unlist(tags) == "Name"]
  df$split_suppression_reason <- rep(NA_character_, n)
  multi <- is_multi_analyte_review_row(df)
  for (col in names(tags)[unlist(tags) %in% c("Name", "Synonym", "Other")]) {
    value <- trimws(as.character(synonym_queries[[col]] %||% df[[col]]))
    preferred <- identity_col(df, paste0("preferredName", suffixes[[col]]))
    id <- identity_col(df, paste0("dtxsid", suffixes[[col]]))
    if (any(multi) && identical(name_cols, col)) {
      registered <- grepl(
        "^(terpenes and terpenoids,|siloxanes and silicones,|ceramic materials and wares,)|, (polymer with |reaction products with |branched,? (cyclic )?and linear$)",
        value,
        ignore.case = TRUE
      )
      keep <- multi &
        registered &
        corroborated &
        df$consensus_status %in% "agree" &
        !is.na(id) &
        id == selected &
        !is.na(preferred) &
        tolower(value) == tolower(trimws(preferred)) &
        !identity_col(df, "multi_cas", FALSE) %in% TRUE
      df$split_suppression_reason[which(keep)] <- "registered_name_and_cas"
    }
    hit <- !corroborated & !is.na(selected) & !is.na(id) & selected == id
    short <- grepl("^[A-Za-z]{2,5}$", value) & (is.na(preferred) | tolower(value) != tolower(trimws(preferred)))
    risk[hit & short & is.na(risk)] <- "ambiguous_abbreviation"
    risk[hit & (generic_description(value) | name_scope(value, preferred) %in% "narrower")] <- "generic_description"
  }
  if (any(corroborated & df$consensus_status %in% "single")) {
    evidence <- cas_only_evidence(df, tags, selected)
    conflict <- evidence$position[evidence$action %in% "would_hold"]
    risk[conflict] <- "cas_family_conflict"
  }
  # A unique alias or CAS lookup alone does not justify adding an isotope.
  # Keep the registry candidate for review, including when shadow mode is off.
  rows <- which(is.na(risk) & !is_blank_text(selected) & df$consensus_status %in% "single")
  if (length(rows) && length(name_cols)) {
    risk[rows] <- single_identity_risk(df, rows, selected[rows], suffixes, name_cols)
  }
  df$verification_reason <- risk
  df
}

recheck_scored_identity <- function(df, rows, tags, fields, synonym_queries) {
  rows <- rows[
    !identity_col(df, "verification_reason")[rows] %in%
      c("cas_lookup_failed", "inconsistent_cas_identity", "alternate_lookup_failed")
  ]
  if (!length(rows)) {
    return(df)
  }

  sources <- vapply(fields, tagged_lookup_source, character(1), column_tags = tags)
  sources[fields == "dtxsid"] <- names(tags)[unlist(tags) == "Name"][1]
  suffixes <- stats::setNames(sub("^dtxsid", "", fields), sources)
  suffixes <- suffixes[sources %in% intersect(names(tags), names(df))]
  trial <- df[rows, , drop = FALSE]
  # Evaluate suggestions without turning them into decisions.
  for (field in unique(trial$.suggested_column)) {
    idx <- which(trial$.suggested_column == field)
    trial$consensus_dtxsid[idx] <- trial[[field]][idx]
  }
  quality <- assess_identity_quality(trial, tags, suffixes, lapply(synonym_queries, `[`, rows))
  held <- which(!is.na(quality$verification_reason))
  if (length(held)) {
    df$verification_reason <- identity_col(df, "verification_reason")
    df$verification_status <- identity_col(df, "verification_status")
    df$verification_reason[rows[held]] <- quality$verification_reason[held]
    df$verification_status[rows[held]] <- "insufficient_evidence"
  }
  df
}

quality_review_rows <- function(df) {
  held <- identity_col(df, "verification_reason") %in%
    c(
      "generic_description",
      "unsupported_isotope",
      "chemical_scope_conflict",
      "cas_family_conflict",
      "ambiguous_abbreviation",
      "inconsistent_cas_identity",
      "alternate_lookup_failed",
      "cas_lookup_failed"
    )
  reviewed <- identity_col(df, ".pinned", FALSE) %in%
    TRUE &
    identity_col(df, ".resolution_method") %in% c("manual", "user-pick")
  held <- held | (unresolved_identity_conflicts(df) & !reviewed)
  held &
    !is.na(identity_col(df, "consensus_dtxsid")) &
    !identity_col(df, "consensus_status") %in% "manual" &
    !identity_decision_current_rows(df)
}

# Map primary lookup failures through the same keys used by search, including
# synonym components. A failed conflict check is visible even on a local hit.
primary_verification <- function(df, dedup, suffixes) {
  retry <- getOption("concert.lookup_session")$retry
  keys <- dedup$dedup_key_map
  keys <- keys[!is.na(keys$dedup_key) & nzchar(keys$dedup_key) & !keys$row_idx %in% dedup$skipped_rows, ]
  cas <- keys[keys$tag_type == "CASRN", ]
  names <- keys[keys$tag_type != "CASRN" & keys$dedup_key %in% dedup$unique_names, ]
  cas_key <- as_cas(cas$dedup_key)
  row <- seq_len(nrow(df))
  df$cas_lookup_failed <- row %in% cas$row_idx[cas_key %in% retry$cas]
  failed <- c(retry$exact_name, retry$name_ties, retry$cichem_conflict)
  name_failed <- names$dedup_key %in% c(failed, retry$starts_with)
  if ("fallback_query" %in% names(names)) {
    name_failed <- name_failed | names$fallback_query %in% failed
  }
  if (length(retry$cas_from_names)) {
    name_failed <- name_failed | as_cas(names$dedup_key) %in% retry$cas_from_names
  }
  df$name_lookup_failed <- row %in%
    names$row_idx[name_failed] |
    row %in% cas$row_idx[cas_key %in% retry$cichem_conflict]

  alternate <- row %in%
    names$row_idx[
      name_failed &
        !is_descriptor_query(names$dedup_key) &
        (!is.na(identity_col(names, "lookup_audit")) | has_composition(names$dedup_key))
    ]

  # A broader label is consistent with more than one form of silica.
  # In particular, a generic silica hit cannot displace an explicit quartz CAS.
  attempt <- which(!is.na(names[["descriptor_id"]]))
  if (length(attempt)) {
    rows <- names$row_idx[attempt]
    query <- tolower(names$fallback_query[attempt])
    mismatch <- df$consensus_status[rows] %in% "single" & df$consensus_dtxsid[rows] != names$descriptor_id[attempt]
    for (col in intersect(unique(cas$column_name), names(suffixes))) {
      if (startsWith(col, "cas_extract_")) {
        next
      }
      suffix <- suffixes[[col]]
      id <- identity_col(df, paste0("dtxsid", suffix))[rows]
      label <- tolower(identity_col(df, paste0("preferredName", suffix))[rows])
      compatible <- stringr::str_detect(label, stringr::fixed(query)) %in%
        TRUE |
        (query == "silica" & grepl("quartz|cristobalite|tridymite|silicon dioxide", label))
      held <- which(mismatch & !is.na(id) & id == df$consensus_dtxsid[rows] & !compatible)
      df$verification_reason[rows[held]] <- "cas_family_conflict"
    }
  }

  # Group distinct CAS/identity pairs, never a self-join on repeated rows.
  id <- df$consensus_dtxsid[cas$row_idx]
  pairs <- unique(data.frame(cas = cas_key, id = id))
  pairs <- pairs[!is.na(pairs$cas) & !is.na(pairs$id), ]
  conflict <- row %in% cas$row_idx[cas_key %in% pairs$cas[duplicated(pairs$cas)]]
  attempted <- row %in% c(names$row_idx, cas$row_idx[!is.na(cas_key)])
  reason <- df$verification_reason
  df$verification_status <- dplyr::case_when(
    conflict | df$consensus_status %in% "disagree" ~ "conflicting_identity",
    df$cas_lookup_failed | alternate ~ "lookup_failed",
    df$name_lookup_failed & reason %in% "cas_family_conflict" ~ "lookup_failed",
    !is.na(reason) ~ "insufficient_evidence",
    df$name_lookup_failed ~ "lookup_failed",
    df$consensus_status %in% "error" & attempted ~ "verified_no_match",
    is.na(df$consensus_dtxsid) ~ "insufficient_evidence",
    TRUE ~ NA_character_
  )
  df$verification_reason <- dplyr::case_when(
    conflict ~ "inconsistent_cas_identity",
    df$cas_lookup_failed ~ "cas_lookup_failed",
    alternate ~ "alternate_lookup_failed",
    !is.na(reason) ~ reason,
    df$name_lookup_failed ~ "name_check_failed",
    TRUE ~ NA_character_
  )
  df
}

# A mass number for a naturally monoisotopic element is not evidence of
# enrichment. CIAAW https://ciaaw.org/monoisotopic-elements.htm
natural_isotope_pattern <- r"(\[(?:9Be|19F|23Na|27Al|31P|45Sc|55Mn|59Co|75As|89Y|93Nb|103Rh|127I|133Cs|141Pr|159Tb|165Ho|169Tm|197Au|209Bi|231Pa)(?![a-z]))"

registry_isotope_label <- function(smiles, formula, explicit = FALSE) {
  atom <- gsub(natural_isotope_pattern, "[", smiles, perl = TRUE)
  atom[explicit] <- smiles[explicit]
  grepl(r"(\[[0-9]{1,3}[A-Za-z])", atom, perl = TRUE) |
    grepl(r"((?:D|T)(?![a-z]))", formula, perl = TRUE)
}

single_identity_risk <- function(df, rows, ids, suffixes, name_cols) {
  risk <- rep(NA_character_, length(rows))
  forms <- tryCatch(scope_original_forms(unique(ids)), error = function(e) NULL)
  if (!NROW(forms)) {
    return(risk)
  }
  j <- match(ids, forms$dtxsid)
  smiles <- forms$smiles[j]
  labeled <- registry_isotope_label(smiles, forms$formula[j])
  # Require a bare atom or a single neutral acid structure. A salt with
  # acidic groups and disconnected fragments is not a free acid.
  element <- grepl(r"(^\[(?:[0-9]+)?[A-Z][a-z]?\]$)", smiles)
  preferred <- rep(NA_character_, length(rows))
  for (suffix in suffixes) {
    match_id <- which(identity_col(df, paste0("dtxsid", suffix))[rows] == ids)
    preferred[match_id] <- identity_col(df, paste0("preferredName", suffix))[rows[match_id]]
  }
  acid <- is_neutral_acid(smiles, preferred)
  for (col in name_cols) {
    original <- trimws(as.character(df[[col]][rows]))
    value <- tolower(original)
    family <- element &
      grepl("^(inorganic|organic|total) [a-z]+$", value) &
      sub("^[a-z]+ ", "", value) == sub("-[0-9]+$", "", tolower(preferred))
    risk[which(family | (acid & grepl(" salts?$", value)))] <- "chemical_scope_conflict"
    check <- which(labeled & !is_blank_text(value))
    if (length(check)) {
      risk[check[!candidate_isotope_label(original[check])]] <- "unsupported_isotope"
    }
  }
  risk
}

is_neutral_acid <- function(smiles, preferred) {
  acid <- !is_blank_text(smiles) &
    !grepl(r"([.*+\-])", smiles) &
    grepl(r"((?:O[CPS]\(=O\)|[CPS]\(=O\)O|[CPS]\(O\)(?:\(O\))?=O))", smiles, perl = TRUE)
  acid & grepl(" acid$", preferred, ignore.case = TRUE)
}
