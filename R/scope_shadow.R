# A diagnostic only. Never mutate resolution_state, even temporarily. One
# record per relevant tagged name, keyed by position as well as source row.
scope_shadow_report <- function(state) {
  rs <- state$resolution_state
  review <- state$accepted_identity_state
  tags <- unlist(state$tag_map)
  names_in <- intersect(names(tags)[tags == "Name"], names(rs))
  fields <- find_dtxsid_cols(rs)
  sources <- vapply(fields, tagged_lookup_source, character(1), column_tags = tags)
  sources[fields == "dtxsid"] <- names_in[1]
  cas_fields <- fields[sources %in% names(tags)[tags == "CASRN"]]
  candidate <- identity_col(rs, "consensus_dtxsid")
  held <- grepl("unresolved_scope", review$identity_blockers, fixed = TRUE)
  cas_source <- cas_label <- cas <- rep(NA_character_, nrow(rs))
  for (field in cas_fields) {
    hit <- which(rs[[field]] == candidate)
    cas_source[hit] <- identity_col(rs, source_field_column(field, "searchName"))[hit]
    cas_label[hit] <- identity_col(rs, source_field_column(field, "preferredName"))[hit]
    cas[hit] <- as.character(rs[[sources[[field]]]][hit])
  }
  protected <- identity_col(rs, ".pinned", FALSE) %in%
    TRUE |
    !is.na(identity_col(rs, "row_flag")) |
    identity_decision_current_rows(rs)
  by_name <- lapply(names_in, function(col) {
    value <- as.character(rs[[col]])
    field <- fields[match(col, sources)]
    # Single-word families can map to a remarkably specific product even
    # when its registry synonym and CAS agree.
    bare <- tolower(trimws(value))
    broad <- grepl(
      "^(?:(?:organic|inorganic|metal) )?(?:[a-z]+(?:ates|ides|ites)|salts?|hydrochloride|hydrobromide)$",
      bare,
      perl = TRUE
    )
    label <- dplyr::coalesce(identity_col(rs, source_field_column(field, "preferredName")), cas_label)
    generic <- generic_description(value) | (broad & (is.na(label) | bare != tolower(label)))
    families <- which(family_description(value))
    generic[families] <- generic[families] |
      is.na(label[families]) |
      scope_mismatch(value[families], label[families]) %in% TRUE
    i <- which((held | (generic & review$identity_eligible)) & !is.na(value) & nzchar(trimws(value)))
    lookup <- function(prefix) identity_col(rs, source_field_column(field, prefix))[i]
    tibble::tibble(
      position = i,
      original_row_id = (rs$original_row_id %||% seq_len(nrow(rs)))[i],
      column = rep(col, length(i)),
      name = value[i],
      casrn = cas[i],
      dtxsid = candidate[i],
      preferred = label[i],
      generic = generic[i],
      name_source = lookup("searchName"),
      cas_source = cas_source[i],
      same_cichem_record = grepl("^CICHEM", name_source) &
        sub(" .*", "", name_source) == sub(" .*", "", cas_source),
      matching_hits = lookup("source_tier") %in%
        "exact" &
        !is.na(casrn) &
        !is.na(dtxsid) &
        lookup("dtxsid") == dtxsid &
        rs$consensus_status[i] %in% "agree",
      same_label = !is.na(lookup("preferredName")) & !is.na(cas_label[i]) & preferred == cas_label[i],
      accepted_dtxsid = review$accepted_dtxsid[i],
      blockers = review$identity_blockers[i],
      verification = identity_col(rs, "verification_status")[i],
      protected = protected[i]
    )
  })
  if (!length(by_name)) {
    return(NULL)
  }
  report <- dplyr::bind_rows(by_name)
  forms <- tryCatch(scope_original_forms(unique(report$dtxsid[report$matching_hits %in% TRUE])), error = function(e) {
    NULL
  })
  j <- match(report$dtxsid, forms$dtxsid)
  report$local_casrn <- as.character(forms$casrn)[j]
  report$smiles <- as.character(forms$smiles)[j]
  report$formula <- as.character(forms$formula)[j]
  evidence <- scope_form_evidence(report)
  multiple <- duplicated(report$position) | duplicated(report$position, fromLast = TRUE)
  eligible <- report$matching_hits &
    report$same_label &
    report$blockers %in% "unresolved_scope" &
    !multiple &
    !report$protected &
    is.na(report$verification)
  report$evidence <- evidence
  report$would_hold <- report$generic & !is.na(report$accepted_dtxsid) & !report$protected
  report$action <- dplyr::case_when(
    report$verification %in% "lookup_failed" ~ "retry_lookup",
    report$would_hold ~ "would_hold",
    eligible & evidence %in% c("water_count_match", "ion_ratio_match", "pigment_index") ~ "review_candidate",
    TRUE ~ "manual_review"
  )
  report
}

# A bare hydrate or an absent water fragment cannot establish stoichiometry.
scope_form_evidence <- function(report) {
  hydrate <- tolower(stringr::str_extract(report$name, HYDRATE_PATTERN))
  prefixes <- c("mono", "di", "tri", "tetra", "penta", "hexa", "hepta", "octa", "nona", "deca", "undeca", "dodeca")
  counts <- function(x) match(x, c("anhydrous", paste0(prefixes, "hydrate"))) - 1L
  expected <- counts(hydrate)
  named <- counts(tolower(stringr::str_extract(report$preferred, HYDRATE_PATTERN)))
  formula <- stringr::str_match(paste(report$preferred, report$formula), r"([.\x{00b7}]\s*([1-9]\d*)?H2O\b)")
  water <- as.numeric(formula[, 2])
  water[!is.na(formula[, 1]) & is.na(water)] <- 1
  waters <- stringr::str_count(report$smiles, r"((?:^|\.)O(?=\.|$))")
  waters[is.na(report$local_casrn) | grepl("[*| ]", report$smiles) | waters == 0] <- NA_integer_
  disagree <- !is.na(water) & !is.na(waters) & water != waters
  water <- dplyr::coalesce(water, waters)
  disagree <- disagree | (!is.na(named) & !is.na(water) & named != water)
  water <- dplyr::coalesce(water, named)
  # A Colour Index suffix identifies a pigment variant. It says nothing
  # about stoichiometry. Require the same colour and base number.
  index <- r"(^(?:c\.?\s*i\.?\s*)?(pigment\s+[a-z]+\s+\d+))"
  source_index <- stringr::str_match(tolower(report$name), paste0(index, ":\\d+$"))[, 2]
  preferred_index <- stringr::str_match(tolower(report$preferred), paste0(index, "(?:,|$)"))[, 2]
  salts <- scope_ion_evidence(report)
  dplyr::case_when(
    report$generic ~ "generic_scope",
    !is.na(report$local_casrn) & report$local_casrn != report$casrn ~ "registry_mismatch",
    source_index == preferred_index ~ "pigment_index",
    disagree | stringr::str_count(report$name, HYDRATE_PATTERN) > 1 ~ "ambiguous_hydration",
    !is.na(expected) & !is.na(water) & expected != water ~ "water_count_conflict",
    hydrate %in% "anhydrous" ~ "anhydrous_unconfirmed",
    !is.na(expected) & is.na(water) ~ "water_count_unconfirmed",
    expected == water &
      grepl(
        paste(
          RATIO_PATTERN,
          CARBON_RANGE_PATTERN,
          HYDROHALIDE_PATTERN,
          r"((?i)\b(?:salt|free acid|free base)\b)",
          sep = "|"
        ),
        report$name,
        perl = TRUE
      ) ~ "additional_qualifiers",
    expected == water ~ "water_count_match",

    TRUE ~ salts
  )
}

# Query only the original substance. Desalted structures lose the evidence
# this comparison needs. Opening a private read-only connection avoids installs.
scope_original_forms <- function(ids, alias_names = NULL) {
  path <- getOption("ComptoxR.dsstox_path", file.path(tools::R_user_dir("ComptoxR", "data"), "dsstox.duckdb"))
  if (!length(ids) || !file.exists(path)) {
    return(NULL)
  }
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = path, read_only = TRUE)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  forms <- DBI::dbGetQuery(
    con,
    "
    WITH forms AS (
      SELECT DTXSID, parent_col, min(d.values) AS form
      FROM dsstox d SEMI JOIN unnest($1::VARCHAR[]) AS t(id) ON d.DTXSID = t.id
      WHERE parent_col IN ('SMILES', 'MOLECULAR_FORMULA', 'CASRN', 'INCHIKEY')
      GROUP BY DTXSID, parent_col HAVING count(DISTINCT d.values) = 1
    )
    SELECT DTXSID AS dtxsid,
      max(form) FILTER (WHERE parent_col = 'SMILES') AS smiles,
      max(form) FILTER (WHERE parent_col = 'MOLECULAR_FORMULA') AS formula,
      max(form) FILTER (WHERE parent_col = 'CASRN') AS casrn,
      max(form) FILTER (WHERE parent_col = 'INCHIKEY') AS inchikey
    FROM forms GROUP BY DTXSID",
    params = list(list(unname(ids)))
  )
  if (is.null(alias_names)) {
    return(forms)
  }
  aliases <- DBI::dbGetQuery(
    con,
    "
    SELECT DISTINCT DTXSID, upper(d.values) AS label
    FROM dsstox d SEMI JOIN unnest($1::VARCHAR[]) AS t(id) ON d.DTXSID = t.id
    WHERE parent_col IN ('PREFERRED_NAME','IDENTIFIER') AND upper(d.values) IN (SELECT unnest($2::VARCHAR[]))",
    params = list(list(ids), list(unique(toupper(alias_names))))
  )
  list(forms = forms, aliases = paste(aliases$DTXSID, aliases$label))
}

scope_ion_evidence <- function(report) {
  # In the supported acid-first convention, A:B means A acid residues
  # and B counterions. Do not sort the ratio or count anonymous fragments.
  pattern <- r"(^(.+?)[, ]+((?:mono|di|tri|tetra)?)(sodium|potassium|lithium|ammonium|calcium|magnesium) salt(?:\s*\((\d+)\s*:\s*(\d+)\))?$)"
  parsed <- stringr::str_match(tolower(report$name), pattern)
  ion <- parsed[, 4]
  ions <- c(
    sodium = "[Na+]",
    potassium = "[K+]",
    lithium = "[Li+]",
    ammonium = "[NH4+]",
    calcium = "[Ca++]",
    magnesium = "[Mg++]"
  )
  prefix <- match(parsed[, 3], c("mono", "di", "tri", "tetra"))
  acids <- dplyr::coalesce(as.numeric(parsed[, 5]), 1)
  cations <- dplyr::coalesce(as.numeric(parsed[, 6]), prefix, 1)
  # Require the preferred name to corroborate both the ion and acid stem.
  acid <- sub(r"(^(.+ acid), ([a-z]+)-$)", r"(\2\1)", parsed[, 2])
  anion <- sub("ous acid$", "ite", sub("ic acid$", "ate", acid))
  preferred <- sub("^(mono|di|tri|tetra)", "", tolower(report$preferred))
  matched <- preferred == paste(ion, anion)
  evidence <- rep("unconfirmed", nrow(report))
  usable <- !is.na(report$smiles) & !grepl("[*| ]", report$smiles) & !is.na(report$local_casrn)
  evidence[!is.na(ion) & !usable] <- "structure_unavailable"
  idx <- which(!is.na(ion) & usable)
  parts <- strsplit(report$smiles[idx], ".", fixed = TRUE)
  evidence[idx] <- vapply(
    seq_along(idx),
    function(k) {
      i <- idx[k]
      is_ion <- parts[[k]] == ions[ion[i]]
      if (!any(is_ion)) {
        return("ion_mismatch")
      }
      rest <- parts[[k]][!is_ion]
      if (length(rest) != acids[i] || sum(is_ion) != cations[i] || (!is.na(prefix[i]) && prefix[i] != cations[i])) {
        return("ratio_mismatch")
      }
      if (!isTRUE(matched[i]) || length(unique(rest)) != 1L || !grepl("-", rest[1], fixed = TRUE)) {
        return("unconfirmed")
      }
      "ion_ratio_match"
    },
    character(1)
  )
  evidence
}
