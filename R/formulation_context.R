# Private, opt-in, one source pair may occur in many formulations. Attach this
# only after the existing comparison and reuse diagnostics have been computed.
formulation_evidence <- function(report, raw, input) {
  context <- getOption("concert.formulation_context")
  required <- c("source_pair_id", "formulation_id", "ingredient_common_name")
  if (!is.data.frame(context) || !all(required %in% names(context)) || !nrow(report)) {
    return(report)
  }
  pair <- as.character(identity_col(raw, "source_pair_id"))
  key <- pair[input[report$position]]
  # Never pool unrelated source rows or ambiguous candidate comparisons.
  ambiguous <- pair[duplicated(pair)]
  key[is_blank_text(key) | key %in% ambiguous] <- NA_character_
  context <- context[context$source_pair_id %in% stats::na.omit(key), , drop = FALSE]
  if (!nrow(context)) {
    return(report)
  }
  context <- tibble::tibble(
    pair = as.character(context$source_pair_id),
    formulation = as.character(context$formulation_id),
    common = trimws(as.character(context$ingredient_common_name)),
    product = as.character(identity_col(context, "trade_name")),
    purpose = as.character(identity_col(context, "purpose"))
  )
  context <- dplyr::distinct(context)
  context$supported <- alkane_formulations(context, report, key)
  labels <- function(x) {
    x <- unique(x[!is_blank_text(x)])
    # Preview only. Series checks above always compare the complete values.
    if (length(x)) stringr::str_trunc(paste(sort(x), collapse = "; "), 512, ellipsis = "...") else NA_character_
  }
  summary <- dplyr::summarise(
    context,
    formulation_count = dplyr::n_distinct(formulation[!is_blank_text(formulation)]),
    series_count = dplyr::n_distinct(formulation[supported]),
    complete = all(supported),
    common_name = labels(common),
    trade_name = labels(product),
    reported_purpose = labels(purpose),
    .by = pair
  )
  j <- match(key, summary$pair)
  report <- dplyr::bind_cols(report, summary[j, setdiff(names(summary), c("pair", "complete"))])
  # FracFocus fills IngredientCommonName from CAS history. It describes
  # the claimed range but cannot independently confirm the supplied CAS.
  report$common_name_provenance <- ifelse(!is_blank_text(report$common_name), "cas_linked", NA_character_)
  report$common_name_votes <- rep(0L, nrow(report))
  report$chain_candidate <- ifelse(summary$complete[j] %in% TRUE & !report$protected, report$cas_id, NA_character_)
  report
}

# Require the entire named n-alkane range, a matching supplied CAS and an
# unbranched saturated structure at every position, within one formulation.
alkane_formulations <- function(context, report, key) {
  token <- stringr::str_match(trimws(report$original_name), r"((?i)^C-([1-9][0-9]?)$)")[, 2]
  index <- match(context$pair, key)
  context$n <- as.integer(token[index])
  eligible <- !is.na(context$n) & !is_blank_text(context$formulation)
  context <- context[eligible, ]
  if (!nrow(context)) {
    return(eligible)
  }
  i <- match(context$pair, key)
  n <- context$n
  context$verified <- report$cas_verified_cas[i] &
    report$cas_smiles[i] == strrep("C", n) &
    report$cas_formula[i] == paste0("C", n, "H", 2 * n + 2) &
    !context$pair %in% key[duplicated(key)] &
    is_blank_text(report$tied[i])
  range <- stringr::str_match(context$common, r"((?i)^C-?(\d{1,2})\s*-\s*C?(\d{1,2})\s+n-alkanes(?:,? mixed)?$)")
  context$range <- ifelse(is_blank_text(context$common), NA_character_, paste(range[, 2], range[, 3]))
  consistent <- function(x) dplyr::n_distinct(x[!is_blank_text(x)]) <= 1L
  groups <- dplyr::summarise(
    context,
    supported = all(verified) &
      consistent(product) &
      consistent(purpose) &
      dplyr::n() >= 2L &
      !anyDuplicated(n) &
      dplyr::n() == max(n) - min(n) + 1L &
      any(!is.na(range)) &
      all(is.na(range) | range == paste(min(n), max(n))),
    .by = formulation
  )
  eligible[eligible] <- context$formulation %in% groups$formulation[groups$supported %in% TRUE]
  eligible
}
