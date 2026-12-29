# Only supplied CAS fields can trigger this review. Never treat a CAS extracted
# from the name as an independent source. Count distinct IDs, not duplicate rows.
cas_only_shadow_report <- function(state) {
  rs <- state$resolution_state
  id <- state$accepted_identity_state$accepted_dtxsid
  held <- which(identity_col(rs, "verification_reason") %in% "cas_family_conflict")
  id[held] <- rs$consensus_dtxsid[held]
  report <- cas_only_evidence(rs, state$tag_map, id)
  if (is.null(report)) {
    return(NULL)
  }
  raw <- state$clean_data
  input <- if ("original_row_id" %in% names(raw)) {
    match(report$original_row_id, raw$original_row_id)
  } else {
    report$original_row_id
  }
  descriptor <- report$position %in% held & !report$action %in% c("would_hold", "protected", "retry_lookup")
  report$family_check[descriptor] <- "descriptor_conflict"
  report$action[descriptor] <- "would_hold"
  # A repeated spelling is not a vote. Only mark peers with affirmative
  # support for the reported family and a contradictory alternative.
  consistent <- report$family_check == "element_present" |
    (report$expected_element %in%
      "Si" &
      grepl("silica|quartz|cristobalite|tridymite|silicon dioxide", tolower(report$preferred)))
  report$peer_conflict <- report$action == "would_hold" &
    report$distinct_ids > 1L &
    report$normalized_name %in% report$normalized_name[consistent]
  for (col in unique(report$cas_column)) {
    i <- which(report$cas_column == col)
    report$original_cas[i] <- as.character(identity_col(raw, col)[input[i]])
  }
  rank_cas_context(report, raw, input)
}

cas_only_evidence <- function(rs, tags, id) {
  tags <- unlist(tags)
  names_in <- intersect(names(tags)[tags == "Name"], names(rs))
  fields <- find_dtxsid_cols(rs)
  sources <- vapply(fields, tagged_lookup_source, character(1), column_tags = tags)
  cas_fields <- fields[sources %in% names(tags)[tags == "CASRN"] & !startsWith(sources, "cas_extract_")]
  if (!length(names_in) || !length(cas_fields)) {
    return(NULL)
  }

  original <- rs$original_row_id %||% seq_len(nrow(rs))
  cas <- preferred <- source <- rep(NA_character_, nrow(rs))
  for (field in cas_fields) {
    hit <- which(!is.na(id) & rs[[field]] == id)
    col <- sources[[field]]
    source[hit] <- col
    cas[hit] <- as.character(rs[[col]][hit])
    preferred[hit] <- identity_col(rs, source_field_column(field, "preferredName"))[hit]
  }

  report <- dplyr::bind_rows(lapply(names_in, function(col) {
    name <- as.character(rs[[col]])
    i <- which(!is.na(source) & !is.na(name) & nzchar(trimws(name)))
    tibble::tibble(
      position = i,
      original_row_id = original[i],
      column = rep(col, length(i)),
      name = name[i],
      normalized_name = tolower(stringr::str_squish(name)),
      cas_column = source[i],
      original_cas = cas[i],
      casrn = cas[i],
      dtxsid = id[i],
      preferred = preferred[i]
    )
  }))
  counts <- report |>
    dplyr::summarise(distinct_ids = dplyr::n_distinct(dtxsid), .by = normalized_name)
  report$distinct_ids <- counts$distinct_ids[match(report$normalized_name, counts$normalized_name)]
  report <- report[which(rs$consensus_status[report$position] == "single"), ]
  report <- check_cas_family(report)
  protected <- identity_col(rs, ".pinned", FALSE) %in%
    TRUE |
    identity_col(rs, ".manual_entry", FALSE) %in% TRUE |
    !is.na(identity_col(rs, "row_flag")) |
    identity_col(rs, ".resolution_method") %in% c("manual", "user-pick", "bulk-accept") |
    identity_decision_current_rows(rs)
  report$action <- dplyr::case_when(
    protected[report$position] ~ "protected",
    identity_col(rs, "verification_status")[report$position] %in% "lookup_failed" ~ "retry_lookup",
    report$family_check == "missing_element" &
      grepl(
        r"([/;+&]|(?<![0-9]),(?!\s*[0-9])|\b(?:and|with|solution|mixture|blend)\b)",
        report$normalized_name,
        perl = TRUE
      ) ~ "review_composition",
    report$family_check %in% c("missing_element", "incompatible_family") ~ "would_hold",
    report$distinct_ids > 1L ~ "review_variants",
    TRUE ~ "unassessed"
  )
  report
}

# A CAS for a derivative or additive cannot identify a hydrocarbon stream.
# Use positive evidence of another family, not low name similarity or a vote.
cas_family_mismatch <- function(report, discrete) {
  name <- report$normalized_name
  label <- tolower(report$preferred)
  hydrocarbon <- grepl(
    r"(^(?:(?:n-)?olefins?|petroleum(?:,? oxidized| crude oil)?|(?:solvent )?naph?tha\b[^/;+&]*)$)",
    name,
    perl = TRUE
  )
  derivative <- grepl(
    r"(sulfon|sulphon|sulfate|chloride|cellulose|acetate|benzoate|methanone|alcohol|methanol|amine\b)",
    label,
    perl = TRUE
  )
  resin <- grepl(r"(\b(?:resins?|copolymer)$)", name, perl = TRUE)
  halide <- grepl("chlorides?$", name) & grepl("bromo|iodo|fluoro|bromide|iodide", label) & !grepl("chlor", label)
  (resin & discrete & !grepl("poly|resin|copolymer|bakelite", label)) |
    (hydrocarbon & derivative & !grepl(r"(petroleum|naph?tha|distillate)", label, perl = TRUE)) |
    halide
}

# Rank only the affected groups. Source context never enters decision keys.
high_priority_cas_rows <- function(state, rows) {
  if (!length(rows)) {
    return(integer())
  }
  raw <- state$clean_data
  rs <- state$resolution_state
  original <- (rs$original_row_id %||% seq_len(nrow(rs)))[rows]
  input <- if ("original_row_id" %in% names(raw)) match(original, raw$original_row_id) else original
  tags <- unlist(state$tag_map)
  high <- rep(FALSE, length(rows))
  for (col in intersect(names(tags)[tags == "Name"], names(rs))) {
    name <- tolower(stringr::str_squish(as.character(rs[[col]][rows])))
    report <- tibble::tibble(normalized_name = name, action = "would_hold")
    ranked <- rank_cas_context(report, raw, input)
    high <- high | ranked$priority == "high"
  }
  rows[high]
}

# Product metadata can raise review priority, never establish identity. Match
# an optional side table by an unambiguous source key, never by row order.
rank_cas_context <- function(report, raw, input) {
  context <- getOption("concert.cas_context")
  report$source_pair_id <- as.character(identity_col(raw, "source_pair_id")[input])
  if (is.data.frame(context) && "source_pair_id" %in% names(context)) {
    key <- as.character(context$source_pair_id)
    key[is_blank_text(key) | duplicated(key) | duplicated(key, fromLast = TRUE)] <- NA_character_
    input <- match(report$source_pair_id, key, incomparables = NA_character_)
    raw <- context
  }
  report$trade_name <- as.character(identity_col(raw, "trade_name")[input])
  report$purpose <- as.character(identity_col(raw, "purpose")[input])
  products <- tolower(paste(dplyr::coalesce(report$trade_name, ""), dplyr::coalesce(report$purpose, "")))
  related <- (!is_blank_text(report$normalized_name) &
    stringr::str_detect(products, stringr::fixed(report$normalized_name))) |
    (grepl(r"(\b(?:silica|quartz|silicon|silicate)\b)", report$normalized_name, perl = TRUE) &
      grepl(r"(\b(?:silica|quartz|sand|proppant)\b)", products, perl = TRUE))
  report$context_supports_name <- related
  report$priority <- dplyr::case_when(
    report$action == "would_hold" & related ~ "high",
    report$action == "would_hold" ~ "medium",
    TRUE ~ "low"
  )
  report
}

# A missing required element contradicts the proposed identity. Its presence
# cannot distinguish forms or confirm the identity. Do not infer absence from
# a partial structure, an unverified CAS, or a polymer/repeating formula.
check_cas_family <- function(report) {
  elements <- c(
    clay = "Si",
    silica = "Si",
    methanol = "O",
    phenol = "O",
    acrylate = "O",
    dichloride = "Cl",
    chlorides = "Cl",
    quartz = "Si",
    silicon = "Si",
    silicate = "Si",
    sodium = "Na",
    calcium = "Ca",
    potassium = "K",
    zinc = "Zn",
    magnesium = "Mg",
    lithium = "Li",
    aluminium = "Al",
    aluminum = "Al",
    copper = "Cu",
    titanium = "Ti",
    zirconium = "Zr",
    barium = "Ba",
    sulfate = "S",
    sulphate = "S",
    sulfonate = "S",
    phosphate = "P",
    phosphonate = "P",
    chloride = "Cl"
  )
  # Only split unambiguous suffixes, leaving other names intact.
  terms <- sub(r"(([a-z])(dichloride|acrylate)\b)", r"(\1 \2)", report$normalized_name, perl = TRUE)
  # In “clay stabilizer” clay describes the application, not the substance.
  terms <- sub(r"(\bclay\b(?=\s+\w))", "", terms, perl = TRUE)
  tokens <- stringr::str_extract_all(
    terms,
    paste0("\\b(?:", paste(names(elements), collapse = "|"), ")\\b")
  )
  i <- rep(seq_len(nrow(report)), lengths(tokens))
  resin <- which(grepl(r"(\b(?:resins?|copolymer)$)", report$normalized_name, perl = TRUE))
  wanted <- unique(report$dtxsid[c(i, resin)])
  forms <- tryCatch(scope_original_forms(wanted), error = function(e) NULL)
  j <- match(report$dtxsid, forms$dtxsid)
  report$formula <- as.character(forms$formula)[j]
  report$family_check <- rep("unknown", nrow(report))
  report$missing_elements <- report$expected_element <- rep(NA_character_, nrow(report))
  local_cas <- as.character(forms$casrn)[j]
  smiles <- as.character(forms$smiles)[j]
  complete <- grepl("^(?:[A-Z][a-z]?[0-9]*)+$", report$formula, perl = TRUE)
  usable <- !is.na(local_cas) & local_cas == report$casrn & complete & !grepl("[*| ]", smiles)
  # A discrete-looking sum formula may combine the components of a resin.
  discrete <- usable & !grepl(".", smiles, fixed = TRUE) & !grepl("--", report$preferred, fixed = TRUE)
  incompatible <- cas_family_mismatch(report, discrete)
  report$family_check[incompatible] <- "incompatible_family"
  if (!length(i)) {
    return(report)
  }
  required <- unname(elements[unlist(tokens, use.names = FALSE)])
  pattern <- paste0(required, "(?![a-z])")
  checks <- tibble::tibble(
    row = i,
    symbol = required,
    absent = !stringr::str_detect(report$formula[i], pattern),
    inconsistent = absent & stringr::str_detect(smiles[i], pattern) %in% TRUE
  ) |>
    dplyr::summarise(
      expected = paste(unique(symbol), collapse = "; "),
      missing = paste(unique(symbol[absent %in% TRUE]), collapse = "; "),
      conflict = any(inconsistent %in% TRUE),
      .by = row
    )
  k <- checks$row
  report$expected_element[k] <- checks$expected
  report$family_check[k] <- dplyr::case_when(
    incompatible[k] ~ "incompatible_family",
    !usable[k] | checks$conflict ~ "unavailable",
    nzchar(checks$missing) ~ "missing_element",
    TRUE ~ "element_present"
  )
  missing <- report$family_check[k] == "missing_element"
  report$missing_elements[k[missing]] <- checks$missing[missing]
  report
}
