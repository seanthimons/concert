# Only look in the dedicated download directory. scytale publishes a completed
# release by renaming its staging directory, so partial downloads are invisible.
cichem_path <- function() {
  path <- getOption("concert.cichem_path")
  if (identical(path, FALSE)) {
    return(NULL)
  }
  if (is.null(path)) {
    root <- file.path(tools::R_user_dir("concert", "cache"), "cichem")
    paths <- Sys.glob(file.path(root, "cipher-*-v*-*", "*cichem_views*.duckdb"))
    if (!length(paths)) {
      return(NULL)
    }
    versions <- as.numeric(sub("^cipher-[0-9]+-v([0-9]+)-.*$", "\\1", basename(dirname(paths))))
    path <- paths[which.max(versions)]
  }
  if (length(path) == 1L && file.exists(path) && !dir.exists(path)) path else NULL
}

# One scan of the snapshot for both name and CAS columns. Never put local
# evidence in the CompTox response cache or assign it a CompTox rank.
cichem_matches <- function(dedup, path = cichem_path()) {
  if (is.null(path)) {
    return(NULL)
  }
  cas <- as_cas(dedup$unique_cas)
  queries <- union(dedup$unique_names, cas[!is.na(cas)])
  queries <- queries[nzchar(trimws(queries))]
  if (!length(queries)) {
    return(NULL)
  }

  cache <- chemical_cache_path("cichem", cichem_version(path))
  saved <- read_chemical_cache(cache, queries)
  pending <- setdiff(queries, saved$queried)
  hits <- saved$rows
  message(sprintf("[lookup cache] CICHEM: %d cached, %d to search", length(saved$queried), length(pending)))
  if (length(pending)) {
    fresh <- tryCatch(cipher_lookup(pending, path = path), error = function(e) {
      record_search_failure("cichem", length(pending), conditionMessage(e))
      message("[CICHEM] Local lookup failed, continuing with CompTox: ", conditionMessage(e))
      NULL
    })
    if (!is.null(fresh)) {
      # Store every candidate before ambiguity and conflict checks. Query
      # positions belong to this call only. Successful misses have no rows.
      fresh <- fresh[c("query", "cichem_id", "matched_by", "preferred_name", "dtxsids")]
      names(fresh)[1] <- ".query"
      checkpoint_chemicals(cache, pending, fresh)
      hits <- bind_lookup_rows(hits, fresh)
    }
  }
  if (!NROW(hits)) {
    return(NULL)
  }

  # Test ambiguity before dropping records without an active DTXSID.
  ambiguous <- duplicated(hits$.query) | duplicated(hits$.query, fromLast = TRUE)
  hits <- hits[!ambiguous & lengths(hits$dtxsids) == 1L, , drop = FALSE]
  if (!nrow(hits)) {
    return(NULL)
  }
  hits <- hits[order(match(hits$.query, queries)), , drop = FALSE]
  ids <- as.character(unlist(hits$dtxsids, use.names = FALSE))
  keep <- grepl("^DTXSID[0-9]+$", ids)
  if (!any(keep)) {
    return(NULL)
  }
  hits <- hits[keep, , drop = FALSE]
  matched <- tibble::tibble(
    searchValue = hits$.query,
    dtxsid = ids[keep],
    preferredName = hits$preferred_name,
    searchName = paste0(hits$cichem_id, " (", hits$matched_by, ")"),
    rank = NA_integer_
  )
  checked <- check_cichem_conflicts(matched)
  matched <- checked$matched
  # Route identifier-type mismatches through the same name retry as
  # non-local queries. The cached POST still contains the rejected hit.
  name_hits <- matched[matched$searchValue %in% setdiff(dedup$unique_names, checked$skeleton), ]
  # A synonym shaped like a CAS number cannot validate a CAS column.
  by_cas <- matched[grepl("(^|, )casrn(, |$)", hits$matched_by), ]
  pos <- match(cas, by_cas$searchValue)
  by_cas <- by_cas[pos[!is.na(pos)], ]
  by_cas$searchValue <- dedup$unique_cas[!is.na(pos)]
  by_cas$source_tier <- dplyr::if_else(is.na(by_cas$dtxsid), "exact_tied", "cas")
  message(sprintf("[CICHEM] Local matches for %d names and %d CAS numbers", nrow(name_hits), nrow(by_cas)))
  list(names = name_hits, cas = by_cas, tie_shadow = checked$tie_shadow)
}

search_cas_columns <- function(values, local) {
  remaining <- setdiff(values, local$searchValue)
  if (!length(remaining)) {
    return(local)
  }
  result <- validate_and_lookup_cas(remaining)
  dplyr::bind_rows(
    local,
    tibble::tibble(
      searchValue = result$original_cas,
      dtxsid = result$dtxsid,
      preferredName = result$preferredName,
      searchName = dplyr::if_else(!is.na(result$dtxsid), "CAS-RN", NA_character_),
      rank = result$rank,
      source_tier = dplyr::case_when(
        !is.na(result$dtxsid) ~ "cas",
        result$is_valid ~ "cas_no_match",
        TRUE ~ "cas_invalid"
      )
    )
  )
}

# Avoid hashing several gigabytes on each review pass. scytale writes the
# verified digest next to its download. Standalone files use file metadata.
cichem_version <- function(path = cichem_path()) {
  if (is.null(path)) {
    return(NULL)
  }
  receipt <- file.path(dirname(path), "checksums.txt")
  sha <- if (!file.exists(receipt)) {
    NA_character_
  } else {
    tryCatch(readLines(receipt, n = 2L, warn = FALSE)[2L], error = function(e) NA_character_)
  }
  if (is.na(sha) || !grepl("^[0-9a-f]{64}$", sha)) {
    sha <- digest::digest(list(normalizePath(path), file.size(path), file.mtime(path)))
  }
  paste(utils::packageVersion("scytale"), basename(path), sha, sep = "|")
}

# Cross-check local hits even when no previous CompTox search populated the cache.
check_cichem_conflicts <- function(matched) {
  queries <- matched$searchValue
  bulk <- tryCatch(
    ctx_cached_names(queries, "cichem_conflict"),
    error = function(e) {
      saved <- lookup_store("search_equal_bulk", queries)
      record_search_failure("cichem_conflict", length(setdiff(queries, saved$queried)), conditionMessage(e))
      saved$rows
    }
  )
  if (!NROW(bulk) || !"dtxsid" %in% names(bulk)) {
    return(list(matched = matched))
  }
  prior <- equal_rows(bulk, bulk$searchValue)
  prior <- prior[prior$searchValue %in% queries & !is.na(prior$dtxsid), ]
  checks <- unique(prior$searchValue[which(prior$rank > 9)])
  audit <- NULL
  if (length(checks)) {
    shadow <- shadow_name_ties()
    if (shadow || isTRUE(getOption("concert.local_name_ties"))) {
      cached <- lookup_store("search_equal_by_query", checks)$queried
      candidates <- if (shadow) checks else setdiff(checks, cached)
      local <- local_cichem_ties(candidates, bulk, matched)
      if (!shadow) checks <- setdiff(checks, local$verified)
    }
    if (length(checks)) {
      hits <- individual_name_hits(checks)
      top <- top_name_hits(hits)
      if (shadow) {
        audit <- tie_shadow_report(checks, matched, prior, local, cached, hits, top)
      }
      prior <- dplyr::bind_rows(prior, top)
    }
  }
  skeleton <- if ("searchName" %in% names(bulk)) {
    bulk$searchValue[bulk$searchName %in% "InChIKey Skeleton"]
  }
  list(matched = apply_cichem_conflicts(matched, prior), tie_shadow = audit, skeleton = skeleton)
}

apply_cichem_conflicts <- function(matched, prior) {
  pos <- match(prior$searchValue, matched$searchValue)
  other <- which(prior$dtxsid != matched$dtxsid[pos])
  if (!length(other)) {
    return(matched)
  }
  conflicts <- tibble::tibble(
    pos = pos[other],
    dtxsid = prior$dtxsid[other],
    name = dplyr::coalesce(prior$preferredName[other], prior$dtxsid[other])
  ) |>
    dplyr::distinct(pos, dtxsid, .keep_all = TRUE) |>
    dplyr::summarise(ids = paste(dtxsid, collapse = "; "), names = paste(name, collapse = "; "), .by = pos)
  i <- conflicts$pos
  matched$tied_dtxsids <- NA_character_
  matched$tied_dtxsids[i] <- paste(matched$dtxsid[i], conflicts$ids, sep = "; ")
  matched$preferredName[i] <- paste(matched$preferredName[i], conflicts$names, sep = "; ")
  matched$dtxsid[i] <- NA_character_
  matched
}

# Only replace an uncached synonym GET when all three sources independently
# identify just one substance. Never cache a local inference as a GET answer.
local_cichem_ties <- function(checks, bulk, matched) {
  duplicate <- duplicated(bulk$searchValue) | duplicated(bulk$searchValue, fromLast = TRUE)
  synonym <- bulk[["searchName"]] %in%
    c("Expert Validated Synonym", "Synonym from Valid Source", "Synonym", "Systematic Name")
  agreed <- bulk$dtxsid == matched$dtxsid[match(bulk$searchValue, matched$searchValue)]
  queries <- bulk$searchValue[which(!duplicate & synonym & agreed & bulk$searchValue %in% checks)]
  if (!length(queries)) {
    return(NULL)
  }

  hits <- tryCatch(dsstox_name_hits(queries), error = function(e) NULL)
  if (!NROW(hits)) {
    return(NULL)
  }
  ids <- unique(hits[c("searchValue", "dtxsid")])
  single <- !duplicated(ids$searchValue) & !duplicated(ids$searchValue, fromLast = TRUE)
  same <- ids$dtxsid == matched$dtxsid[match(ids$searchValue, matched$searchValue)]
  verified <- ids$searchValue[which(single & same & ids$searchValue %in% queries)]
  message(sprintf("[CICHEM] Local DSSTox confirmed %d of %d eligible tie checks", length(verified), length(queries)))
  list(verified = verified, ids = ids)
}

shadow_name_ties <- function() identical(getOption("concert.local_name_ties"), "shadow")

# Compare distinct IDs across all returned ranks, but count only top-ranked
# alternatives as conflicts. An absent GET is never evidence of agreement.
tie_shadow_report <- function(
  checks = character(),
  matched = NULL,
  post = NULL,
  local = NULL,
  cached = NULL,
  hits = NULL,
  top = NULL
) {
  ids <- function(rows) {
    if (!NROW(rows)) {
      return(rep(NA_character_, length(checks)))
    }
    join_query_results(split(rows$dtxsid, rows$searchValue)[checks])
  }
  extra <- if (NROW(hits)) dplyr::anti_join(hits, post, by = c("searchValue", "dtxsid"))
  confirmed <- checks %in% top$searchValue
  alternatives <- which(top$dtxsid != matched$dtxsid[match(top$searchValue, matched$searchValue)])
  tibble::tibble(
    query = checks,
    cichem_dtxsid = as.character(matched$dtxsid[match(checks, matched$searchValue)]),
    post_rows = tabulate(match(post$searchValue, checks), nbins = length(checks)),
    post_dtxsids = ids(post),
    dsstox_dtxsids = ids(local$ids),
    get_rows = tabulate(match(hits$searchValue, checks), nbins = length(checks)),
    get_dtxsids = ids(hits),
    get_top_dtxsids = ids(top),
    extra_dtxsids = ids(extra),
    get_cached = checks %in% cached,
    eligible = checks %in% local$verified & !grepl("/", checks, fixed = TRUE),
    would_skip = eligible & !get_cached,
    get_verified = confirmed,
    missed_conflict = dplyr::if_else(eligible & confirmed, checks %in% top$searchValue[alternatives], NA)
  )
}

local_tie_version <- function() {
  if (!shadow_name_ties() && !isTRUE(getOption("concert.local_name_ties", FALSE))) {
    return(NULL)
  }
  mode <- if (shadow_name_ties()) "shadow-ties-v1" else "local-ties-v1"
  digest::digest(c(list(mode), local_structure_version()))
}

local_structure_version <- function() {
  path <- getOption("ComptoxR.dsstox_path", file.path(tools::R_user_dir("ComptoxR", "data"), "dsstox.duckdb"))
  list(normalizePath(path, mustWork = FALSE), file.size(path), file.mtime(path))
}
