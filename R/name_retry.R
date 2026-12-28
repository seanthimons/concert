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
