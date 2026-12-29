# Preserve all raw cache entries. These are alternate spellings of one name,
# never additional votes. Reuse an earlier query or use the normal exact path.
alternate_exact <- function(query, hits, searched) {
  extra <- setdiff(unique(query), searched)
  local <- NULL
  if (length(extra)) {
    local <- cichem_matches(list(unique_names = extra, unique_cas = character()))
    missing <- setdiff(extra, local$names$searchValue)
    remote <- if (length(missing)) search_exact(missing)
    hits <- dplyr::bind_rows(hits, local$names, remote)
  }
  list(hits = hits[match(query, hits$searchValue), ], tie_shadow = local$tie_shadow)
}

# A chemical name can look like an InChIKey skeleton. Only retry that
# response type. The caller still owns the original spelling and lookup key.
retry_name_skeletons <- function(hits, dedup) {
  keys <- dedup$dedup_key_map
  names <- keys$dedup_key[keys$tag_type %in% c("Name", "Synonym") & !keys$row_idx %in% dedup$skipped_rows]
  retry <- which(hits$searchName %in% "InChIKey Skeleton" & hits$searchValue %in% names)
  if (!length(retry)) {
    return(list(hits = hits))
  }
  original <- hits[retry, ]
  query <- chartr("ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz", original$searchValue)
  attempt <- alternate_exact(query, hits, dedup$unique_names)
  replacement <- attempt$hits
  describe <- function(value, rows) {
    paste(value, rows$searchName, rows$dtxsid, rows$preferredName, sep = " | ")
  }
  audit <- paste(describe(original$searchValue, original), describe(query, replacement), sep = " -> ")
  rejected <- replacement$searchName %in% "InChIKey Skeleton"
  replacement$dtxsid[rejected] <- NA_character_
  replacement$preferredName[rejected] <- NA_character_
  replacement$searchValue <- original$searchValue
  list(
    hits = dplyr::bind_rows(hits[-retry, ], replacement),
    queries = stats::setNames(query, original$searchValue),
    audit = stats::setNames(audit, original$searchValue),
    tie_shadow = attempt$tie_shadow
  )
}

# Only consider a complete terminal composition or refining descriptor.
composition_suffix <- r"(\s*[\[(]([^()\[\]]+)[)\]]\s*$)"
has_composition <- function(x) {
  suffix <- stringr::str_match(x, composition_suffix)[, 2]
  grepl(COMPOSITION_PATTERN, suffix, perl = TRUE)
}

strip_composition <- function(x) {
  sub("[,; ]+$", "", sub(composition_suffix, "", x, perl = TRUE))
}

refining_variant <- function(x) {
  variant <- sub(r"((?i)\((petroleum),\s*([^()]+)\)$)", r"((\1), \2)", x, perl = TRUE)
  variant[variant == x] <- NA_character_
  variant
}

# A verified local miss allows an alternate punctuation search within the
# same snapshot. Never drop qualifiers just because the service failed.
qualified_exact <- function(dedup, local) {
  pending <- setdiff(dedup$unique_names, local$searchValue)
  qualified <- pending[has_composition(pending)]
  variant <- refining_variant(qualified)
  names(variant) <- qualified
  variant <- variant[!is.na(variant)]
  # Preserve ambiguous registry matches instead of replacing them with a
  # sole bulk hit. No active local candidate is different from a miss.
  if (length(qualified) && !is.null(cichem_path())) {
    evidence <- ambiguity_local_hits(c(qualified, variant))
    first <- match(qualified, evidence$query)
    next_query <- variant[qualified]
    second <- match(next_query, evidence$query)
    use_variant <- evidence$status[first] == "miss" & evidence$status[second] %in% "hit"
    pending <- setdiff(pending, qualified[use_variant])
    first[use_variant] <- second[use_variant]
    tied <- evidence$n[first] > 1L
    if (any(tied)) {
      selected <- first[tied]
      ties <- tibble::tibble(
        searchValue = qualified[tied],
        dtxsid = NA_character_,
        rank = NA_integer_,
        searchName = "CICHEM",
        preferredName = evidence$labels[selected],
        tied_dtxsids = evidence$ids[selected]
      )
      local <- dplyr::bind_rows(local, ties)
      pending <- setdiff(pending, ties$searchValue)
    }
  }
  hits <- search_exact(pending)
  if (NROW(local)) {
    hits <- dplyr::bind_rows(local, hits)
  }
  found <- !is.na(hits$dtxsid) | !is.na(hits[["tied_dtxsids"]] %||% NA_character_)
  retry <- getOption("concert.lookup_session")$retry
  valid <- !names(variant) %in% c(hits$searchValue[found], retry$exact_name)
  variant <- variant[valid]
  if (!length(variant)) {
    return(list(hits = hits))
  }
  alt <- alternate_exact(unname(variant), hits, dedup$unique_names)
  alt$hits$searchValue <- names(variant)
  list(
    hits = dplyr::bind_rows(hits[!hits$searchValue %in% names(variant), ], alt$hits),
    queries = variant,
    tie_shadow = alt$tie_shadow
  )
}
