# These are diagnostic comparisons, never inputs to scoring or acceptance.
candidate_source_joins <- function(state) {
  if (!identical(getOption("concert.candidate_evidence"), "shadow")) {
    return(NULL)
  }
  tags <- unlist(state$tag_map)
  cols <- names(tags)[tags %in% "Name"]
  lapply(state$clean_data[cols], function(x) candidate_joined_name(as.character(x)))
}

candidate_evidence_report <- function(state, joined_names) {
  rs <- state$resolution_state
  tags <- unlist(state$tag_map)
  fields <- find_dtxsid_cols(rs)
  sources <- vapply(fields, tagged_lookup_source, character(1), column_tags = tags)
  names_in <- intersect(names(tags)[tags == "Name"], names(rs))
  sources[fields == "dtxsid"] <- names_in[1]
  supplied <- fields[sources %in% names(tags)[tags == "CASRN"] & !startsWith(sources, "cas_extract_")]
  if (!length(names_in)) {
    return(tibble::tibble(position = integer()))
  }
  raw <- state$clean_data
  original <- rs$original_row_id %||% seq_len(nrow(rs))
  input <- if ("original_row_id" %in% names(raw)) match(original, raw$original_row_id) else original
  comparisons <- dplyr::bind_rows(lapply(names_in, function(col) {
    field <- fields[match(col, sources)]
    value <- as.character(rs[[col]])
    joined <- joined_names[[col]][input]
    lookup <- function(prefix) identity_col(rs, source_field_column(field, prefix))
    tied <- lookup("tied_dtxsids")
    hits <- dplyr::coalesce(tied, lookup("dtxsid"))
    dplyr::bind_rows(lapply(if (length(supplied)) supplied else NA_character_, function(cas) {
      cas_id <- identity_col(rs, if (is.na(cas)) "" else cas)
      source <- if (is.na(cas)) "" else sources[[cas]]
      i <- which(!is.na(joined) | (!is_blank_text(value) & (!is_blank_text(hits) | !is_blank_text(cas_id))))
      tibble::tibble(
        position = i,
        original_row_id = original[i],
        original_name = as.character(raw[[col]][input[i]]),
        joined_name = joined[i],
        column = rep(col, length(i)),
        name = value[i],
        name_id = hits[i],
        tied = tied[i],
        original_cas = as.character(identity_col(raw, source)[input[i]]),
        cas_column = rep(unname(sources[cas]), length(i)),
        casrn = as.character(identity_col(rs, source))[i],
        cas_id = cas_id[i],
        cas_preferred = as.character(identity_col(
          rs,
          if (is.na(cas)) "" else source_field_column(cas, "preferredName")
        )[i]),
        accepted_dtxsid = state$accepted_identity_state$accepted_dtxsid[i]
      )
    }))
  }))
  report <- tidyr::separate_longer_delim(comparisons, name_id, delim = "; ")
  conflict <- !is_blank_text(report$tied) |
    (!is.na(report$cas_id) & !is.na(report$name_id) & report$name_id != report$cas_id)
  report$source_label <- candidate_isotope_label(report$original_name)
  ids <- unique(c(report$name_id, report$cas_id))
  local <- tryCatch(scope_original_forms(ids[!is.na(ids)], report$name[conflict]), error = function(e) NULL)
  evidence <- local$forms
  report$registry_available <- rep(!is.null(evidence), nrow(report))
  for (side in c("name", "cas")) {
    id <- report[[paste0(side, "_id")]]
    j <- match(id, evidence$dtxsid)
    value <- function(k) as.character(evidence[[k]])[j]
    verified <- !is.na(id) & !is_blank_text(report$casrn) & (value("casrn") == report$casrn) %in% TRUE
    alias <- paste(id, toupper(report$name)) %in% local$aliases
    structure <- !is_blank_text(value("smiles")) & !grepl("*", value("smiles"), fixed = TRUE)
    formula <- !is_blank_text(value("formula"))
    labeled <- registry_isotope_label(value("smiles"), value("formula"), report$source_label)
    report[[paste0(side, "_isotope")]] <- dplyr::case_when(
      labeled & !report$source_label ~ "unexpected_label",
      !labeled & structure & report$source_label ~ "missing_label",
      report$source_label & !labeled & !is.na(id) ~ "unverified_label",
      labeled ~ "both_labeled"
    )
    # Count a preferred name, synonym and exact name hit together. Completeness
    # breaks ties but cannot on its own outweigh a matched identifier.
    matched <- alias | (id == report$name_id) %in% TRUE
    report[[paste0(side, "_missing_elements")]] <- candidate_missing_elements(
      report$original_name,
      value("formula"),
      value("smiles")
    )
    report[[paste0(side, "_verified_cas")]] <- verified
    report[[paste0(side, "_registry_cas")]] <- value("casrn")
    report[[paste0(side, "_alias")]] <- alias
    report[[paste0(side, "_structure")]] <- structure
    report[[paste0(side, "_formula")]] <- value("formula")
    report[[paste0(side, "_inchikey")]] <- value("inchikey")
    report[[paste0(side, "_smiles")]] <- value("smiles")
    report[[paste0(side, "_score")]] <- 2L * verified + 2L * matched + structure + formula
  }
  flags <- c("unexpected_label", "missing_label", "unverified_label")
  report$isotope_review <- report$name_isotope %in% flags | report$cas_isotope %in% flags
  report$element_review <- !is.na(report$name_missing_elements) | !is.na(report$cas_missing_elements)
  report <- candidate_form_review(report)
  report <- report[
    conflict |
      report$isotope_review |
      report$element_review |
      !is.na(report$cas_form_review) |
      !is.na(report$joined_name),
  ]
  report$relationship <- candidate_relationship(report)
  report$review_first <- dplyr::case_when(
    report$isotope_review |
      report$element_review |
      !is.na(report$cas_form_review) |
      !is.na(report$joined_name) ~ NA_character_,
    report$cas_score > report$name_score & report$cas_verified_cas & report$cas_alias ~ report$cas_id,
    report$name_score > report$cas_score & report$name_verified_cas ~ report$name_id
  )
  report <- candidate_review_groups(report, state)
  formulation_evidence(report, raw, input)
}

# Compare against source text. Cleaned carbon ranges and trade descriptors
# can resemble isotope expansions, and the D- stereoprefix is not deuterium.
candidate_isotope_label <- function(name) {
  lookup <- .build_comptox_isotope_rows(ComptoxR::pt)
  # Validate mass and element as a pair so e.g. zinc 2-ethylhexoate
  # does not create zinc-2 evidence from a locant.
  mass <- stringr::str_match(tolower(name), r"(\b([a-z]+)[ -]?([0-9]{1,3}m?)\b)")
  explicit <- paste(mass[, 2], mass[, 3]) %in% paste(tolower(lookup$element_name), lookup$mass)
  pattern <- r"((?i:\bheavy water\b|\bd2o\b|\bdeuter(?:ated|ium|io)|\btriti(?:ated|um))|\[[0-9]{1,3}[A-Z][a-z]?\]|\b(?:13C|14C|15N|18O)\b|(?:-d[0-9]+\b|^d[0-9]+-))"
  explicit | known_isotope_shortcode_mask(name, lookup) | grepl(pattern, name, perl = TRUE)
}

# Group numbers are run-local and cannot be used as live decision keys. Require
# the existing pre-edit evidence match, then also match both candidate records.
candidate_review_groups <- function(report, state) {
  rs <- state$resolution_state
  i <- report$position
  protected <- identity_col(rs, ".pinned", FALSE) %in%
    TRUE |
    identity_col(rs, ".manual_entry", FALSE) %in% TRUE |
    !is.na(identity_col(rs, "row_flag")) |
    identity_col(rs, ".resolution_method") %in% c("manual", "user-pick", "bulk-accept") |
    !is.na(identity_col(rs, "identity_decision_record"))
  report$protected <- protected[i]
  report$verification <- identity_col(rs, "verification_status")[i]
  report$blockers <- state$accepted_identity_state$identity_blockers[i]
  key <- report[setdiff(names(report), c("position", "original_row_id"))]
  key$evidence <- review_group_ids(state, i)
  report$comparison_group <- as.integer(vctrs::vec_group_id(key))
  report$group_rows <- tabulate(report$comparison_group)[report$comparison_group]
  # Only suggest how far a future manual decision might reach. One source
  # with competing fields, a form conflict or a retry remains individual.
  report$propose_reuse <- report$group_rows > 1L &
    !report$protected &
    is.na(report$accepted_dtxsid) &
    !is.na(report$review_first) &
    !duplicated(i) &
    !duplicated(i, fromLast = TRUE) &
    is_blank_text(report$tied) &
    report$verification %in% "conflicting_identity" &
    report$relationship %in% c("same_structure", "same_full_key", "insufficient_structure")
  report
}

# Require positive evidence. Equal formula or a shared key prefix cannot
# establish an isomer class, nor can a parent distinguish two salt forms.
candidate_relationship <- function(report) {
  a <- report$name_smiles
  b <- report$cas_smiles
  ak <- report$name_inchikey
  bk <- report$cas_inchikey
  keys <- grepl("^[A-Z]{14}-[A-Z]{10}-[A-Z]$", ak) & grepl("^[A-Z]{14}-[A-Z]{10}-[A-Z]$", bk)
  pair <- report$name_structure & report$cas_structure
  count_component <- function(x, component) {
    stringr::str_count(x, paste0("(^|\\.)(?:", component, ")(?=\\.|$)"))
  }
  salts <- r"(\[(?:Na\+|K\+|Li\+|NH4\+|Cl-|Br-|Ca\+\+|Mg\+\+)\])"
  water <- count_component(a, "O") != count_component(b, "O")
  ions <- stringr::str_extract(a, salts)
  other <- stringr::str_extract(b, salts)
  salt <- count_component(a, salts) != count_component(b, salts) | ions != other
  stereo <- function(x) gsub(r"([@/\\])", "", gsub(r"(\[C@@?H?\])", "C", x))
  dplyr::case_when(
    is.na(report$name_id) ~ "no_name_candidate",
    is.na(report$cas_id) ~ "no_cas_candidate",
    report$name_id == report$cas_id ~ "same_record",
    # These describe observed fragments only, not equivalence of the rest.
    pair & water & !grepl("^O$", a) & !grepl("^O$", b) ~ "hydration_difference",
    pair & salt ~ "counterion_difference",
    pair & keys & a == b & ak != bk ~ "inconsistent_structure",
    pair & a == b ~ "same_structure",
    keys & ak == bk ~ "same_full_key",
    keys & substr(ak, 1, 14) != substr(bk, 1, 14) ~ "different_connectivity",
    pair & stereo(a) == stereo(b) ~ "stereo_difference",
    keys ~ "same_first_block",
    TRUE ~ "insufficient_structure"
  )
}

# Only explicit source terms and complete, single-component registry forms.
# Avoid interpreting Na as nitrogen, Cl as carbon, or an incomplete formula as proof.
candidate_missing_elements <- function(name, formula, smiles) {
  usable <- grepl(paste0("^(?:(?:", formula_elements, ")[0-9]*)+$"), formula, perl = TRUE) &
    !is_blank_text(smiles) &
    !grepl("[.*| ]", smiles)
  missing <- function(term, symbol) {
    usable &
      grepl(term, name, perl = TRUE, ignore.case = TRUE) &
      !grepl(paste0(symbol, "(?![a-z])"), formula, perl = TRUE) &
      !grepl(paste0(symbol, "(?![a-z])|", tolower(symbol)), smiles, perl = TRUE)
  }
  carbon <- missing(r"(\balkyl\b)", "C")
  nitrogen <- missing(r"(\b(?:amino|triamine)\b)", "N")
  dplyr::case_when(carbon & nitrogen ~ "C; N", carbon ~ "C", nitrogen ~ "N")
}

candidate_form_review <- function(report) {
  name <- tolower(trimws(report$original_name))
  preferred <- tolower(report$cas_preferred)
  acid <- report$cas_verified_cas & is_neutral_acid(report$cas_smiles, preferred)
  salt <- acid & grepl(" salts?$", name)
  report$cas_form_review <- dplyr::case_when(
    salt & grepl(COUNTERION_PATTERN, name, perl = TRUE) ~ "specified_salt",
    salt ~ "unspecified_salt",
    acid & grepl(r"(\bphosphonic acid\b)", name) & preferred == "phosphoric acid" ~ "family_mismatch"
  )
  # A locant may precede or follow its chain. Require the same letters
  # and ordered locants before offering even a provisional parent link.
  stem <- function(x) {
    x <- sub(" acid$", "", sub(" salts?$", "", x))
    paste(gsub("[^a-z]", "", x), trimws(gsub("[^0-9]+", " ", x)))
  }
  report$cas_parent_candidate <- dplyr::if_else(
    salt & stem(name) == stem(preferred),
    report$cas_id,
    NA_character_
  )
  report
}

# Inspect the source cell before cleanup can hide a word boundary. A capital
# inside a formula or a chemical prefix on its own is insufficient evidence.
candidate_joined_name <- function(x) {
  # Require a repeated unit or a second recognizable ingredient start.
  # The case transition alone also occurs in AlcoholEthoxylate and hydrates.
  end <- r"((?:[Aa]cid|[a-z]ol|ate|ide|amine|one|[Ww]ater|[Gg]lycerin))"
  start <- r"((?:Water|Glycerin|Glycerol|Ethanol|Methanol|Isopropanol|Sodium|Potassium|Calcium|Alkylbenzene|Petroleum)\b)"
  dplyr::case_when(
    grepl(r"(^([A-Za-z].{3,118}\S)\1)", x, perl = TRUE) |
      grepl(r"(([A-Z][a-z]{4,30})\1)", x, perl = TRUE) ~ "repeated",
    grepl(paste0(end, start), x, perl = TRUE) ~ "joined"
  )
}
