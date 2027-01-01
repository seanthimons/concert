# Curation Pipeline: Deduplication + Tiered CompTox Search + Consensus Classification
#
# Self-contained module migrated from R/prototype_pipeline.R.
# R/prototype_pipeline.R is kept as historical reference only - not sourced at runtime.
# This file depends on R/consensus.R being sourced first (for classify_consensus, find_dtxsid_cols, init_resolution_state).

# ============================================================================
# deduplicate_tagged_columns
# ============================================================================

source_prefix_pattern <- "(?i)^\\s*(?:NFIDB|part\\s+[A-Z])\\s*:\\s*"

# These are whole disclosure fields, not stop words or substring filters.
# Keep Na (sodium) distinct from the literal missing name NA.
is_disclosure_name <- function(x) {
  body <- trimws(sub(source_prefix_pattern, "", x, perl = TRUE))
  placeholder <- paste0(
    "^(?:listed below(?: the green line)?|(?:MSDS and )?non-MSDS ingredients? (?:are )?listed below(?: the green line)?",
    "|(?:no |non[- ]?)hazardous(?: ingredients?| components?)?|other components below reportable levels",
    "|(?:proprietary|confidential|trade secret)(?: (?:chemical|ingredient|component))?",
    "|not (?:disclosed|available|applicable|listed|reported|provided|supplied)|unavailable|unknown|undisclosed",
    "|tradesecret|propietary|confidential business information|miscelanious|miscellaneous|inerts|base fluid",
    "|other ingredients?|no reportable ingredients?|unspecified|part [a-z]|n/a)\\.?$"
  )
  body %in%
    c("", "NA") |
    grepl(placeholder, body, ignore.case = TRUE, perl = TRUE) |
    grepl(paste0("^", product_code_pattern, "$"), body, perl = TRUE) |
    (grepl(source_prefix_pattern, x, perl = TRUE) & grepl("^[A-Z]{2,5}[- ][A-Z-]*[0-9]+(?:-[0-9]+)*$", body))
}

searchable_name <- function(x) {
  x[is_disclosure_name(x)] <- NA_character_
  x
}

#' Deduplicate tagged column values before API calls
#'
#' @param df Data frame with chemical data
#' @param tag_map Named list mapping column names to tag types ("Name", "CASRN",
#'   "Other", or "Synonym"). A Synonym cell is split on `;` and each part is
#'   searched; the dedup key map then has one row per part.
#' @param skip_flags Optional character vector of cleaning_flag values. Rows whose
#'   cleaning_flag contains any of these values are excluded from the search pool
#'   (their dedup_key_map entries are kept but marked as skipped).
#' @param skip_rows Optional integer vector of explicit row indices to exclude from
#'   the search pool. When supplied, this takes precedence over skip_flags.
#' @return List with unique_names, unique_cas, dedup_key_map, and skipped_rows (integer vector)
deduplicate_tagged_columns <- function(df, tag_map, skip_flags = NULL, skip_rows = NULL) {
  tag_map <- tag_map[unlist(tag_map) %in% c("Name", "CASRN", "Other", "Synonym")]
  name_cols <- names(tag_map)[tag_map == "Name"]
  cas_cols <- names(tag_map)[tag_map == "CASRN"]
  other_cols <- names(tag_map)[tag_map == "Other"]
  synonym_cols <- names(tag_map)[tag_map == "Synonym"]

  # Identify rows to skip from API search.
  skipped_rows <- integer(0)
  if (!is.null(skip_rows)) {
    skipped_rows <- sort(unique(as.integer(skip_rows)))
    skipped_rows <- skipped_rows[!is.na(skipped_rows) & skipped_rows >= 1L & skipped_rows <= nrow(df)]
    if (length(skipped_rows) > 0) {
      message(sprintf(
        "[dedup] Skipping %d rows from search pool (explicit row filter)",
        length(skipped_rows)
      ))
    }
  } else if (!is.null(skip_flags) && "cleaning_flag" %in% names(df)) {
    skip_pattern <- paste0("\\b(", paste(skip_flags, collapse = "|"), ")\\b")
    skipped_rows <- which(!is.na(df$cleaning_flag) & grepl(skip_pattern, df$cleaning_flag))
    if (length(skipped_rows) > 0) {
      message(sprintf(
        "[dedup] Skipping %d rows from search pool (flags: %s)",
        length(skipped_rows),
        paste(skip_flags, collapse = ", ")
      ))
    }
  }

  # Build dedup key map using vectorized operations (O(n) instead of O(n^2))
  n_rows <- nrow(df)
  col_names <- names(tag_map)

  # One entry per row and column; a Synonym cell contributes one entry per part.
  synonym_parts <- stats::setNames(lapply(synonym_cols, function(col) split_synonym_list(df[[col]])), synonym_cols)
  key_parts <- lapply(col_names, function(col_name) {
    if (col_name %in% synonym_cols) {
      parts <- synonym_parts[[col_name]]
      lens <- lengths(parts)
      # An empty cell keeps a single NA entry so every row stays represented.
      parts[lens == 0L] <- list(NA_character_)
      lens <- pmax(lens, 1L)
      row_idx <- rep(seq_len(n_rows), lens)
      keys <- as.character(unlist(parts, use.names = FALSE))
    } else {
      row_idx <- seq_len(n_rows)
      keys <- as.character(df[[col_name]])
    }
    tibble::tibble(
      row_idx = row_idx,
      column_name = col_name,
      tag_type = tag_map[[col_name]],
      dedup_key = keys
    )
  })
  dedup_key_map <- if (length(key_parts) > 0L) {
    dplyr::bind_rows(key_parts)
  } else {
    tibble::tibble(row_idx = integer(), column_name = character(), tag_type = character(), dedup_key = character())
  }

  # Extract unique non-NA values by type, excluding skipped rows
  unique_names <- character(0)
  unique_cas <- character(0)

  searchable_cols <- c(name_cols, other_cols)
  has_searchable <- length(searchable_cols) > 0 || length(synonym_cols) > 0
  if (has_searchable) {
    search_df <- if (length(skipped_rows) > 0) df[-skipped_rows, , drop = FALSE] else df
    all_names <- unlist(lapply(searchable_cols, function(col) search_df[[col]]))
    keep <- if (length(skipped_rows) > 0) -skipped_rows else seq_len(n_rows)
    searched_parts <- unlist(lapply(synonym_cols, function(col) synonym_parts[[col]][keep]), use.names = FALSE)
    all_names <- searchable_name(c(all_names, searched_parts))
    unique_names <- unique(all_names[!is.na(all_names) & all_names != ""])
  }

  if (length(cas_cols) > 0) {
    search_df <- if (length(skipped_rows) > 0) df[-skipped_rows, , drop = FALSE] else df
    all_cas <- unlist(lapply(cas_cols, function(col) search_df[[col]]))
    unique_cas <- unique(all_cas[!is.na(all_cas) & all_cas != ""])
  }

  list(
    unique_names = unique_names,
    unique_cas = unique_cas,
    dedup_key_map = dedup_key_map,
    skipped_rows = skipped_rows
  )
}

#' Identify isotope rows that are already pre-resolved to DTXSID
#'
#' Isotope normalization can canonicalize WQX radiochemical names without a
#' CompTox DTXSID. An isotope ID can replace a search for the matching name
#' alone. CAS numbers and other tagged cells remain independent. Unresolved
#' isotope names remain eligible for WQX matching.
#'
#' @param clean_data Cleaned data frame containing cleaning_flag and isotope_dtxsid
#' @return Integer row indices for pre-resolved isotope rows
#' @keywords internal
get_pre_resolved_isotope_rows <- function(clean_data) {
  if (!"cleaning_flag" %in% names(clean_data) || !"isotope_dtxsid" %in% names(clean_data)) {
    return(integer(0))
  }

  which(
    !is.na(clean_data$cleaning_flag) &
      grepl("\\bisotope_match\\b", clean_data$cleaning_flag) &
      !is.na(clean_data$isotope_dtxsid) &
      nzchar(clean_data$isotope_dtxsid)
  )
}

# The cleaning hint belongs to a name, never to a whole row. Mask only that
# cell during search so CAS, synonyms and other evidence still get checked.
curation_search_keys <- function(clean_data, column_tags) {
  blocked <- get_blocked_cleaning_rows(clean_data)
  rows <- setdiff(get_pre_resolved_isotope_rows(clean_data), blocked)
  name_cols <- names(column_tags)[column_tags == "Name"]
  if (!length(rows) || !length(name_cols)) {
    return(deduplicate_tagged_columns(clean_data, column_tags, skip_rows = blocked))
  }

  # Cleaning records a single ID per row. With multiple names, verify the
  # canonical name/ID pair and search normally if attribution is ambiguous.
  if (length(name_cols) == 1L) {
    matched <- lapply(clean_data[name_cols], function(x) !is_blank_text(x[rows]))
  } else {
    lookup <- load_isotope_lookup(resolve_curation_reference_cache_dir())$lookup
    canonical <- lookup$canonical[match(clean_data$isotope_dtxsid[rows], lookup$dtxsid)]
    matched <- lapply(clean_data[name_cols], function(x) (x[rows] == canonical) %in% TRUE)
  }
  unique_match <- Reduce(`+`, matched) == 1L
  column <- rep(NA_character_, length(rows))
  for (col in name_cols) {
    take <- unique_match & matched[[col]]
    clean_data[[col]][rows[take]] <- NA_character_
    column[take] <- col
  }
  rows <- rows[unique_match]
  column <- column[unique_match]
  result <- deduplicate_tagged_columns(clean_data, column_tags, skip_rows = blocked)
  keys <- result$dedup_key_map
  loc <- match(keys$row_idx, rows)
  result$dedup_key_map$isotope <- !is.na(loc) & keys$column_name == column[loc]
  result$pre_resolved <- tibble::tibble(
    row_idx = rows,
    column_name = column,
    dtxsid = clean_data$isotope_dtxsid[rows],
    source_tier = "isotope_match"
  )
  result
}

# A pre-resolved name has no search key but still contributes evidence.
active_lookup_keys <- function(keys) {
  (!is.na(keys$dedup_key) & nzchar(keys$dedup_key)) | (keys[["isotope"]] %||% FALSE)
}

get_blocked_cleaning_rows <- function(clean_data) {
  if (!"cleaning_flag" %in% names(clean_data)) {
    return(integer(0))
  }

  flags <- as.character(clean_data$cleaning_flag)
  blocked <- vapply(
    flags,
    function(flag) {
      if (is.na(flag) || !nzchar(flag)) {
        return(FALSE)
      }

      tokens <- trimws(strsplit(flag, ";", fixed = TRUE)[[1]])
      any(startsWith(tokens, "BLOCK:"))
    },
    logical(1)
  )

  which(blocked)
}

#' Resolve reference cache directory for curation-time dictionary lookups
#'
#' @return Character path to bundled/source reference cache
#' @keywords internal
resolve_curation_reference_cache_dir <- function() {
  resolve_reference_cache_dir(system.file("extdata", "reference_cache", package = "concert"))
}

# ============================================================================
# search_exact
# ============================================================================

#' Exact match search via CompToxR bulk API
#'
#' @param unique_names Character vector of unique chemical names
#' @return Tibble with searchValue, dtxsid, preferredName, searchName, rank
search_exact <- function(unique_names) {
  empty_result <- tibble::tibble(
    searchValue = character(0),
    dtxsid = character(0),
    preferredName = character(0),
    searchName = character(0),
    rank = integer(0)
  )

  if (length(unique_names) == 0) {
    return(empty_result)
  }

  message(sprintf("Exact search: %d unique names...", length(unique_names)))

  raw <- ctx_cached_names(unique_names, "exact_name")

  if (is.null(raw) || nrow(raw) == 0) {
    return(empty_result)
  }

  # Standardize column names - ComptoxR may use different casing
  col_map <- list(
    searchValue = grep("^search.?value$", names(raw), ignore.case = TRUE, value = TRUE),
    dtxsid = grep("^dtxsid$", names(raw), ignore.case = TRUE, value = TRUE),
    preferredName = grep("^preferred.?name$", names(raw), ignore.case = TRUE, value = TRUE),
    searchName = grep("^search.?name$", names(raw), ignore.case = TRUE, value = TRUE),
    rank = grep("^rank$", names(raw), ignore.case = TRUE, value = TRUE)
  )

  result <- tibble::tibble(
    searchValue = if (length(col_map$searchValue) > 0) raw[[col_map$searchValue[1]]] else NA_character_,
    dtxsid = if (length(col_map$dtxsid) > 0) raw[[col_map$dtxsid[1]]] else NA_character_,
    preferredName = if (length(col_map$preferredName) > 0) raw[[col_map$preferredName[1]]] else NA_character_,
    searchName = if (length(col_map$searchName) > 0) as.character(raw[[col_map$searchName[1]]]) else NA_character_,
    rank = if (length(col_map$rank) > 0) as.integer(raw[[col_map$rank[1]]]) else NA_integer_
  )

  # #NOTE: Takes lowest rank (top result) per searchValue - tweakable
  result <- result |>
    dplyr::group_by(searchValue) |>
    dplyr::slice_min(rank, n = 1, with_ties = FALSE) |>
    dplyr::ungroup()

  # The bulk endpoint returns one of several equally ranked hits, picked by what
  # else is in the batch (PFOA -> acid or anion). Approved names (rank 9) are
  # unique, so only synonym-level hits are re-checked; tied names get no DTXSID
  # and carry their candidates to consensus.
  ties <- find_name_ties(result$searchValue[!is.na(result$rank) & result$rank > 9])
  tie_idx <- match(result$searchValue, ties$searchValue)
  tied <- !is.na(tie_idx)
  result$tied_dtxsids <- ties$tied_dtxsids[tie_idx]
  result$dtxsid[tied] <- NA_character_
  result$preferredName[tied] <- ties$tied_names[tie_idx[tied]]
  if (any(tied)) {
    message(sprintf("Exact search: %d names tie between equally ranked DTXSIDs", sum(tied)))
  }

  result
}

# The single-name GET, for cached_lookup(). The whole query vector goes to ComptoxR in one call,
# which sends the requests in parallel (up to 16 at a time from ComptoxR 4.0.8) and drops the ones
# that fail, naming them in its "failed" attribute. The endpoint answers HTTP 400 ("Found 0
# results") for a name with no exact match; that is a miss, not a failure. Queries whose request
# really failed are returned in the "failed" attribute, so one bad name costs only itself.
# Rows carry the API's echo of the matched synonym as searchValue ("AMMONIA" comes back as
# "Ammonia"), so each row is keyed back to the asked name, ignoring case. Only the columns read by
# the callers are kept, in fixed types.
# ponytail: any HTTP 400 counts as a miss; ComptoxR does not pass the response body on.
# ponytail: the echo can also differ by a space for a hyphen ("Morphine 6-glucuronide" comes back as
# "Morphine-6-glucuronide"). Names that collide that way are asked one at a time; a name whose rows
# all echo differently is asked again on its own. Rows lost or misfiled through any other rewrite are
# the ceiling: key on the asked name once ComptoxR returns it on array responses (ComptoxR#401).
search_equal_each <- function(queries, get_fn = ComptoxR::ct_chemical_search_equal) {
  # Names differing only in case get the same answer, so each is asked once.
  asked <- queries[!duplicated(tolower(queries))]
  loose <- gsub("[-[:space:]]", "", tolower(asked))
  alone <- asked[loose %in% loose[duplicated(loose)]]
  together <- queries[!tolower(queries) %in% tolower(alone)]
  asked <- setdiff(asked, alone)
  hit <- if (length(asked)) {
    tryCatch(
      withCallingHandlers(get_fn(asked), warning = muffle_equal_miss),
      error = function(e) {
        if (inherits(e, "httr2_failure") || isTRUE(e$status %in% c(429, 500, 502, 503, 504))) {
          service_response("search_equal_by_query", TRUE)
          warning("API request to CTX failed: ", conditionMessage(e), call. = FALSE)
          return(structure(tibble::tibble(), failed = stats::setNames(rep("unavailable", length(queries)), queries)))
        }
        message("Exact search: asking one name at a time after: ", conditionMessage(e))
        NULL
      }
    )
  }
  # Avoid expanding a service outage into one request per name.
  if (is.null(hit)) {
    return(search_equal_singly(queries, get_fn))
  }
  dropped <- attr(hit, "failed") %||% character()
  if (length(asked) && !length(dropped)) {
    service_response("search_equal_by_query", FALSE)
  }
  rows <- equal_rows(hit, if ("searchValue" %in% names(hit)) as.character(hit$searchValue) else NA_character_)
  keys <- tibble::tibble(.key = tolower(together), .asked = together)
  rows <- dplyr::inner_join(
    dplyr::mutate(rows, .key = tolower(searchValue)),
    keys,
    by = ".key",
    relationship = "many-to-many"
  )
  rows$searchValue <- rows$.asked
  rows <- rows[c("searchValue", "dtxsid", "rank", "preferredName")]
  # Neither answered nor dropped: an empty answer, or rows whose echo matched no asked name.
  unmatched <- together[!tolower(together) %in% tolower(c(names(dropped), rows$searchValue))]
  again <- search_equal_singly(c(queries[tolower(queries) %in% tolower(alone)], unmatched), get_fn)
  out <- dplyr::bind_rows(rows, again)
  out <- out[order(match(out$searchValue, queries)), , drop = FALSE]
  failed <- names(dropped)[!startsWith(unname(dropped), "HTTP 400 ")]
  attr(out, "failed") <- unique(c(together[tolower(together) %in% tolower(failed)], attr(again, "failed")))
  out
}

# A dropped request answered HTTP 400 is a miss, not a failure: silence its warning.
muffle_equal_miss <- function(w) {
  if (is_dropped_chunk_warning(w) && grepl("failed: HTTP 400 ", conditionMessage(w), fixed = TRUE)) {
    invokeRestart("muffleWarning")
  }
}

# Callers' columns of a search-equal response, in fixed types: an all-NA column such as smiles
# arrives logical in one response and character in the next.
equal_rows <- function(hit, search_value) {
  if (!NROW(hit)) {
    return(tibble::tibble(
      searchValue = character(),
      dtxsid = character(),
      rank = integer(),
      preferredName = character()
    ))
  }
  col <- function(name, as) if (name %in% names(hit)) as(hit[[name]]) else as(rep(NA, NROW(hit)))
  tibble::tibble(
    searchValue = search_value,
    dtxsid = col("dtxsid", as.character),
    rank = col("rank", as.integer),
    preferredName = col("preferredName", as.character)
  )
}

# One GET per query, each keyed to the asked name; every error costs only its own name.
search_equal_singly <- function(queries, get_fn) {
  failed <- character()
  rows <- lapply(queries, function(query) {
    hit <- withCallingHandlers(
      tryCatch(get_fn(query), error = function(e) {
        warning(sprintf("Request for %s failed: %s", query, conditionMessage(e)), call. = FALSE)
        NULL
      }),
      warning = function(w) {
        if (!is_dropped_chunk_warning(w)) {
          return()
        }
        muffle_equal_miss(w)
        failed <<- c(failed, query)
      }
    )
    if (NROW(hit)) equal_rows(hit, query)
  })
  out <- dplyr::bind_rows(rows)
  attr(out, "failed") <- unique(failed)
  out
}

# Keep all GET ranks for shadow comparisons before selecting the best hits.
individual_name_hits <- function(names, get_fn = ComptoxR::ct_chemical_search_equal) {
  empty <- equal_rows(NULL, character())
  names <- unique(names[!is.na(names)])
  if (length(names) == 0) {
    return(empty)
  }
  # ponytail: the GET endpoint answers 404 for any name holding "/", encoded or not; these keep the bulk pick.
  slashed <- grepl("/", names, fixed = TRUE)
  if (any(slashed)) {
    message(sprintf("Exact search: %d names contain \"/\" and cannot be checked for ties", sum(slashed)))
    names <- names[!slashed]
  }
  message(sprintf("Exact search: checking %d synonym-level hits for ties...", length(names)))
  get_each <- function(queries) search_equal_each(queries, get_fn)
  lookup <- function() cached_lookup("search_equal_by_query", names, get_each, "name_ties")
  hits <- tryCatch(suppressWarnings(lookup()), error = function(e) {
    message("Exact search: tie check failed, keeping bulk picks: ", conditionMessage(e))
    record_search_failure("name_ties", length(names), conditionMessage(e))
    NULL
  })
  if (is.null(hits) || nrow(hits) == 0) {
    return(empty)
  }
  hits
}

top_name_hits <- function(hits) {
  hits <- dplyr::filter(hits, !is.na(dtxsid), !is.na(rank))
  if (!nrow(hits)) {
    return(hits)
  }
  hits |>
    dplyr::group_by(searchValue) |>
    dplyr::filter(rank == min(rank)) |>
    dplyr::distinct(searchValue, dtxsid, .keep_all = TRUE) |>
    dplyr::arrange(dtxsid, .by_group = TRUE) |>
    dplyr::ungroup()
}

find_name_ties <- function(names, get_fn = ComptoxR::ct_chemical_search_equal) {
  top_name_hits(individual_name_hits(names, get_fn)) |>
    dplyr::group_by(searchValue) |>
    dplyr::filter(dplyr::n() > 1) |>
    dplyr::summarise(
      tied_dtxsids = paste(dtxsid, collapse = "; "),
      tied_names = paste(preferredName, collapse = "; ")
    )
}

# ============================================================================
# search_starts_with (with session cache - Codex optimization)
# ============================================================================

# Session-level cache for starts-with results (survives across calls within session)
.starts_with_cache <- new.env(parent = emptyenv())

# Per-query store of raw search responses, so a run that adds rows only
# searches the values no earlier run searched (#151). stage_curate() loads it
# from cache_dir. The user cache can also supply answers without a run directory.
.lookup_cache <- new.env(parent = emptyenv())
.lookup_cache$enabled <- FALSE
.lookup_cache$lookups <- list()

# ComptoxR drops a failed chunk of a batched request with only a warning:
# "API request to ... failed" (bulk POST) or "Request for ... failed" (single GET).
is_dropped_chunk_warning <- function(w) grepl("^(API request to|Request for) .* failed", conditionMessage(w))

# bind_rows() for lookup responses. A column that is all NA in one response arrives logical and
# will not combine with the typed column of another response or of the stored rows, so such
# columns are left untyped until bound.
bind_lookup_rows <- function(...) {
  untyped <- function(df) {
    if (is.data.frame(df)) {
      for (col in names(df)) {
        if (is.logical(df[[col]]) && all(is.na(df[[col]]))) df[[col]] <- vctrs::unspecified(nrow(df))
      }
    }
    df
  }
  dplyr::bind_rows(lapply(list(...), untyped))
}

lookup_store <- function(lookup, values, path = chemical_cache_path(lookup), require_echo = FALSE) {
  store <- if (isTRUE(.lookup_cache$enabled)) .lookup_cache$lookups[[lookup]]
  store <- store %||% list(rows = NULL, queried = character())
  # A later run may have replaced lookups.rds. The matching journal owns
  # the evidence already used by this search, including confirmed misses.
  journal <- getOption("concert.curation_checkpoint")
  if (!is.null(journal) && !is.null(path) && length(store$queried)) {
    saved <- values[checkpoint_batch_ids(journal$streams[[basename(path)]], values) > 0L]
    if (length(saved)) {
      store$queried <- setdiff(store$queried, saved)
      if (NROW(store$rows)) store$rows <- store$rows[!store$rows$.query %in% saved, , drop = FALSE]
    }
  }
  shared <- read_chemical_cache(path, setdiff(values, store$queried), capture = !require_echo)
  if (length(shared$queried)) {
    store$queried <- c(store$queried, shared$queried)
    if (NROW(shared$rows)) store$rows <- bind_lookup_rows(store$rows, shared$rows)
  }
  store
}

#' Search values through the per-query cache
#'
#' Fetches only the values not already stored and returns the stored rows for
#' all `values`, in `values` order, so a fresh and an incremental run assemble
#' the same response. Errors propagate and are never stored. Values a dropped
#' chunk left unanswered are asked once more; a value is stored as a miss only
#' when no chunk of its last request was dropped.
#' @noRd
cached_lookup <- function(lookup, values, fetch, failure_label = lookup, require_echo = FALSE) {
  failure <- NULL
  fetch_logged <- function(v) {
    failure <<- NULL
    raw <- withCallingHandlers(
      fetch(v),
      warning = function(w) if (is_dropped_chunk_warning(w)) failure <<- failure %||% conditionMessage(w)
    )
    if (require_echo && length(setdiff(v, answered(raw, v)))) {
      failure <<- failure %||% "missing or invalid exact search answer"
    }
    raw
  }
  # Values the response answered; NULL when its shape gives no way to tell.
  answered <- function(raw, v) {
    if (!is.data.frame(raw)) {
      return(NULL)
    }
    # An empty response (all misses, or every chunk dropped) has no columns.
    if (!NROW(raw)) {
      return(character())
    }
    sv <- grep("^search.?value$", names(raw), ignore.case = TRUE, value = TRUE)[1]
    if (is.na(sv)) NULL else intersect(v, raw[[sv]])
  }
  # ponytail: one immediate retry, no backoff; add a delay if the API needs time to recover.
  fetch_retry <- function(v) {
    if (length(v) && lookup_paused(lookup)) {
      failure <<- if (offline_search()) "offline" else "temporarily unavailable"
      queue_retry(failure_label, v)
      if (!failure_label %in% c("desalt", "wqx_cas")) {
        record_search_failure(failure_label, length(v), failure)
      }
      return(structure(tibble::tibble(), failed = v))
    }
    raw <- fetch_logged(v)
    if (is.null(failure)) {
      return(raw)
    }
    first_failure <- failure
    got <- answered(raw, v)
    # A fetch that names its failed values (the "failed" attribute) is retried for those alone.
    named <- attr(raw, "failed")
    deferred <- isTRUE(attr(raw, "defer_retry"))
    if (!is.null(got) && !deferred) {
      failure <<- NULL
      unanswered <- named %||% setdiff(v, got)
      again <- if (length(unanswered)) {
        tryCatch(fetch_logged(unanswered), error = function(e) {
          failure <<- conditionMessage(e)
          NULL
        })
      }
      if (NROW(again)) {
        # A retry that cannot be merged (column types differ) leaves the first response standing.
        raw <- tryCatch(bind_lookup_rows(raw, again), error = function(e) {
          failure <<- conditionMessage(e)
          again <<- NULL
          raw
        })
      }
      # Binding drops attributes. The retry asked every failed value, so its list is the final one.
      if (!is.null(named)) {
        attr(raw, "failed") <- if (is.null(again)) named else attr(again, "failed")
      }
      got <- answered(raw, v)
    }
    if (!is.null(failure)) {
      failure <<- first_failure
      # ponytail: counts misses from the surviving chunks too; bulk results carry no per-chunk failure list.
      n_failed <- if (is.null(attr(raw, "failed"))) length(v) - length(got) else length(attr(raw, "failed"))
      message(sprintf(
        "[lookup] %s: lookup failed for %d of %d queries %s: %s",
        failure_label,
        n_failed,
        length(v),
        if (deferred) "with retry deferred" else "after one retry",
        failure
      ))
      queue_retry(failure_label, attr(raw, "failed") %||% setdiff(v, got))
      # Salt failures are already counted by parent_lookup_status.
      if (!failure_label %in% c("desalt", "wqx_cas")) record_search_failure(failure_label, n_failed, failure)
    }
    raw
  }
  path <- chemical_cache_path(lookup)
  local <- isTRUE(.lookup_cache$enabled)
  if ((!local && is.null(path)) || !length(values)) {
    return(fetch_retry(values))
  }
  store <- lookup_store(lookup, values, path, require_echo)
  if (require_echo) {
    # Earlier exact searches could store unacknowledged queries as misses.
    store$queried <- intersect(store$queried, store$rows$.query)
  }
  if (!is.null(path) && !is.null(getOption("concert.curation_checkpoint"))) {
    checkpoint_answers(basename(path), intersect(values, store$queried), store$rows)
  }
  todo <- setdiff(values, store$queried)
  incomplete <- FALSE
  # Exact-name POSTs are already bounded and checkpointed in the decoder.
  # The CAS and single-query wrappers otherwise return only after *all*
  # internal requests finish, losing earlier successes on process exit.
  batches <- if (require_echo && length(todo)) list(todo) else checkpoint_groups(todo)
  blocks <- vector("list", length(batches))
  confirmed <- vector("list", length(batches))
  for (i in seq_along(batches)) {
    batch <- batches[[i]]
    raw <- fetch_retry(batch)
    returned <- answered(raw, batch)
    if (is.null(returned)) {
      return(raw)
    }
    if (NROW(raw)) {
      raw$.query <- raw[[grep("^search.?value$", names(raw), ignore.case = TRUE, value = TRUE)[1]]]
      blocks[[i]] <- raw
    }
    # An acknowledged miss is evidence. A missing reply after a dropped
    # request remains retryable, even when the next batch succeeds.
    known <- if (is.null(attr(raw, "failed"))) returned else setdiff(batch, attr(raw, "failed"))
    answered_values <- if (is.null(failure)) batch else known
    incomplete <- incomplete || !is.null(failure)
    confirmed[[i]] <- answered_values
    checkpoint_chemicals(path, answered_values, if (NROW(raw)) raw)
  }
  if (any(lengths(blocks) > 0L)) {
    store$rows <- do.call(bind_lookup_rows, c(list(store$rows), blocks))
  }
  store$queried <- c(store$queried, unlist(confirmed, use.names = FALSE))
  if (local) {
    .lookup_cache$lookups[[lookup]] <- store
  }
  message(sprintf("[lookup cache] %s: %d cached, %d requested", lookup, length(values) - length(todo), length(todo)))
  rows <- store$rows
  if (is.null(rows)) {
    rows <- tibble::tibble(.query = character())
  }
  rows <- rows[rows$.query %in% values, , drop = FALSE]
  rows <- rows[order(match(rows$.query, values)), , drop = FALSE]
  rows$.query <- NULL
  if (incomplete) {
    attr(rows, "failed") <- setdiff(values, store$queried)
  }
  rows
}

#' Clear the starts-with cache
#'
#' @export
clear_starts_with_cache <- function() {
  rm(list = ls(.starts_with_cache), envir = .starts_with_cache)
  invisible(NULL)
}

#' Starts-with fallback search for names that failed exact match
#'
#' Uses a session-level cache to avoid redundant API calls for repeated terms.
#' Cache keys are lowercased search terms; cache persists within R session.
#'
#' @param missed_names Character vector of names that failed exact match
#' @return Tibble with same columns as search_exact, may have multiple rows per input
search_starts_with <- function(missed_names) {
  empty_result <- tibble::tibble(
    searchValue = character(0),
    dtxsid = character(0),
    preferredName = character(0),
    searchName = character(0),
    rank = integer(0)
  )

  if (length(missed_names) == 0) {
    return(empty_result)
  }

  # Deduplicate input (same term may appear multiple times)
  unique_names <- unique(missed_names)

  # Check cache for already-fetched terms
  cache_keys <- tolower(unique_names)
  checkpoint <- getOption("concert.curation_checkpoint")
  cache <- if (is.null(checkpoint)) .starts_with_cache else new.env(parent = emptyenv())
  if (!is.null(checkpoint)) {
    saved <- checkpoint_read("starts_with", cache_keys)
    by_key <- split(seq_len(NROW(saved$rows)), factor(saved$rows$.query, levels = saved$queried))
    payload <- saved$rows
    if (NROW(payload)) {
      payload$.query <- NULL
    }
    for (i in seq_along(saved$queried)) {
      rows <- if (length(by_key[[i]])) payload[by_key[[i]], , drop = FALSE] else empty_result[, -1]
      assign(saved$queried[[i]], rows, envir = cache)
    }
  }
  cached_mask <- vapply(cache_keys, exists, logical(1), envir = cache)

  uncached_names <- unique_names[!cached_mask]
  cached_names <- unique_names[cached_mask]

  # Retrieve cached results - rebuild searchValue from current query casing.
  # Cache stores payload-only (no searchValue) to avoid stale casing in setdiff().
  cached_results <- if (length(cached_names) > 0) {
    mapply(
      function(name, k) {
        cached_payload <- get(k, envir = cache)
        if (nrow(cached_payload) > 0) {
          cached_payload |> dplyr::mutate(searchValue = name, .before = 1)
        } else {
          # True miss - return empty with correct schema
          empty_result
        }
      },
      cached_names,
      tolower(cached_names),
      SIMPLIFY = FALSE,
      USE.NAMES = FALSE
    )
  } else {
    list()
  }

  # Fetch uncached names
  if (length(uncached_names) > 0) {
    message(sprintf(
      "Falling back on %d misses with starts-with search (%d cached)...",
      length(uncached_names),
      length(cached_names)
    ))

    fresh <- vector("list", length(uncached_names))
    for (i in seq_along(uncached_names)) {
      name <- uncached_names[[i]]
      cache_key <- tolower(name)
      tryCatch(
        {
          require_online()
          raw <- ComptoxR::ct_chemical_search_start_with(name)
          if (!is.null(raw) && nrow(raw) > 0) {
            col_map <- list(
              dtxsid = grep("^dtxsid$", names(raw), ignore.case = TRUE, value = TRUE),
              preferredName = grep("^preferred.?name$", names(raw), ignore.case = TRUE, value = TRUE),
              searchName = grep("^search.?name$", names(raw), ignore.case = TRUE, value = TRUE),
              rank = grep("^rank$", names(raw), ignore.case = TRUE, value = TRUE)
            )

            result_chunk <- tibble::tibble(
              searchValue = name,
              dtxsid = if (length(col_map$dtxsid) > 0) raw[[col_map$dtxsid[1]]] else NA_character_,
              preferredName = if (length(col_map$preferredName) > 0) raw[[col_map$preferredName[1]]] else NA_character_,
              searchName = if (length(col_map$searchName) > 0) raw[[col_map$searchName[1]]] else NA_character_,
              rank = if (length(col_map$rank) > 0) as.integer(raw[[col_map$rank[1]]]) else NA_integer_
            )
            # Cache payload only (no searchValue) - avoids stale casing on retrieval
            payload <- result_chunk[, c("dtxsid", "preferredName", "searchName", "rank")]
            assign(cache_key, payload, envir = cache)
            fresh[[i]] <- result_chunk
          } else {
            # Confirmed empty response (true miss) - cache a zero-row payload tibble
            empty_payload <- tibble::tibble(
              dtxsid = character(0),
              preferredName = character(0),
              searchName = character(0),
              rank = integer(0)
            )
            assign(cache_key, empty_payload, envir = cache)
          }
          if (!is.null(checkpoint)) {
            payload <- get(cache_key, envir = cache)
            if (NROW(payload)) {
              payload$.query <- cache_key
            }
            checkpoint_answers("starts_with", cache_key, payload)
          }
        },
        error = function(e) {
          message(sprintf("  Warning: starts-with failed for '%s': %s", name, e$message))
          queue_retry("starts_with", name)
          record_search_failure("starts_with", 1L, e$message)
          # Do NOT cache - allow retry on later runs
        }
      )
    }
    cached_results <- c(cached_results, purrr::compact(fresh))
  } else if (length(cached_names) > 0) {
    message(sprintf("All %d starts-with lookups served from cache", length(cached_names)))
  }

  if (length(cached_results) == 0) {
    return(empty_result)
  }

  dplyr::bind_rows(cached_results)
}

# ============================================================================
# validate_and_lookup_cas
# ============================================================================

#' Validate CAS numbers and lookup DTXSID for valid ones
#'
#' @param unique_cas Character vector of CAS-like strings
#' @param preserve_candidates Keep all lookup hits and explicit lookup outcomes
#'   for provisional review evidence instead of choosing the best-ranked hit.
#' @param failure_label Lookup name recorded when the API call fails (only
#'   when `preserve_candidates` is FALSE; otherwise the status column says so).
#' @return Tibble with original_cas, validated_cas, is_valid, dtxsid, preferredName
validate_and_lookup_cas <- function(unique_cas, preserve_candidates = FALSE, failure_label = "cas") {
  empty_result <- tibble::tibble(
    original_cas = character(0),
    validated_cas = character(0),
    is_valid = logical(0),
    dtxsid = character(0),
    preferredName = character(0),
    rank = integer(0)
  )

  if (length(unique_cas) == 0) {
    return(empty_result)
  }

  message(sprintf("Validating %d unique CAS numbers...", length(unique_cas)))

  # Normalize with as_cas
  validated <- as_cas(unique_cas)
  valid_flags <- is_cas(validated)

  # Handle NA input: as_cas(NA) returns NA, is_cas(NA) should return NA
  # For our purposes, NA input means not valid
  valid_flags[is.na(unique_cas)] <- NA

  result <- tibble::tibble(
    original_cas = unique_cas,
    validated_cas = validated,
    is_valid = valid_flags,
    dtxsid = NA_character_,
    preferredName = NA_character_,
    rank = NA_integer_
  )

  if (preserve_candidates) {
    result$lookup_status <- ifelse(result$is_valid %in% TRUE, "not_found", "invalid")
  }

  # Lookup DTXSID for valid CAS numbers
  valid_cas_values <- result$validated_cas[!is.na(result$validated_cas) & result$is_valid]

  if (length(valid_cas_values) > 0) {
    tryCatch(
      {
        message(sprintf("Looking up DTXSID for %d valid CAS numbers...", length(valid_cas_values)))
        cas_lookup <- cached_lookup(
          "search_equal_bulk",
          valid_cas_values,
          ComptoxR::ct_chemical_search_equal_bulk,
          if (preserve_candidates) "wqx_cas" else failure_label
        )
        if (preserve_candidates && !is.null(attr(cas_lookup, "failed"))) {
          result$lookup_status[result$validated_cas %in% attr(cas_lookup, "failed")] <- "unavailable"
        }
        if (
          preserve_candidates &&
            (!is.data.frame(cas_lookup) ||
              !any(grepl("^search.?value$", names(cas_lookup), ignore.case = TRUE)) ||
              !any(grepl("^dtxsid$", names(cas_lookup), ignore.case = TRUE)))
        ) {
          result$lookup_status[result$is_valid %in% TRUE] <- "unavailable"
        }

        if (!is.null(cas_lookup) && nrow(cas_lookup) > 0) {
          # Extract relevant columns
          sv_col <- grep("^search.?value$", names(cas_lookup), ignore.case = TRUE, value = TRUE)
          dtx_col <- grep("^dtxsid$", names(cas_lookup), ignore.case = TRUE, value = TRUE)
          pn_col <- grep("^preferred.?name$", names(cas_lookup), ignore.case = TRUE, value = TRUE)

          if (length(sv_col) > 0 && length(dtx_col) > 0) {
            rk_col <- grep("^rank$", names(cas_lookup), ignore.case = TRUE, value = TRUE)

            lookup_map <- tibble::tibble(
              validated_cas = cas_lookup[[sv_col[1]]],
              looked_up_dtxsid = cas_lookup[[dtx_col[1]]],
              looked_up_name = if (length(pn_col) > 0) cas_lookup[[pn_col[1]]] else NA_character_,
              looked_up_rank = if (length(rk_col) > 0) as.integer(cas_lookup[[rk_col[1]]]) else NA_integer_
            )

            # Primary lookup retains one best hit; WQX evidence retains every hit.
            lookup_map <- lookup_map |> dplyr::arrange(looked_up_rank)
            if (!preserve_candidates) {
              lookup_map <- dplyr::distinct(lookup_map, validated_cas, .keep_all = TRUE)
            }

            result <- result |>
              dplyr::left_join(lookup_map, by = "validated_cas") |>
              dplyr::mutate(
                dtxsid = dplyr::coalesce(looked_up_dtxsid, dtxsid),
                preferredName = dplyr::coalesce(looked_up_name, preferredName),
                rank = looked_up_rank
              ) |>
              dplyr::select(-looked_up_dtxsid, -looked_up_name, -looked_up_rank)
            if (preserve_candidates) result$lookup_status[!is.na(result$dtxsid)] <- "candidate"
          } else if (preserve_candidates) {
            result$lookup_status[result$is_valid %in% TRUE] <- "unavailable"
          } else {
            record_search_failure(failure_label, length(valid_cas_values), "malformed CAS lookup response")
          }
        }
      },
      error = function(e) {
        if (preserve_candidates) {
          queue_retry("wqx_cas", valid_cas_values)
        }
        if (preserve_candidates) {
          result$lookup_status[result$is_valid %in% TRUE] <<- "unavailable"
        } else {
          queue_retry(failure_label, valid_cas_values)
          record_search_failure(failure_label, length(valid_cas_values), e$message)
        }
        message(sprintf("  Warning: CAS DTXSID lookup failed: %s", e$message))
      }
    )
  }

  result
}

# ============================================================================
# run_tiered_search
# ============================================================================

# A second query never changes the cleaned name or strips nested nomenclature.
descriptor_suffix <- r"((?i)\s+(?:substrate|coating|carrier)$)"

is_descriptor_query <- function(x) {
  grepl(descriptor_suffix, x, perl = TRUE) & !grepl(source_prefix_pattern, x, perl = TRUE)
}

qualifier_lookup_name <- function(x) {
  suffix <- stringr::str_extract(x, r"((?:\([^()\[\]]*\)|\[[^()\[\]]*\])\s*$)")
  base <- stringr::str_remove(x, paste0("(?:,\\s*|\\s+)", TECHNICAL_QUALIFIER_PATTERN, "\\s*$"))
  enclosed <- stringr::str_detect(suffix, ISOMER_OR_GRADE_PATTERN) %in% TRUE
  base[enclosed] <- substr(x[enclosed], 1L, nchar(x[enclosed]) - nchar(suffix[enclosed]))
  composition <- has_composition(x)
  base[composition] <- strip_composition(x[composition])
  descriptor <- grepl(descriptor_suffix, x, perl = TRUE)
  base[descriptor] <- sub(descriptor_suffix, "", x[descriptor], perl = TRUE)
  # A source label takes priority over a terminal qualifier. Make just
  # one fallback from the original query, retaining the chemical suffix.
  prefixed <- grepl(source_prefix_pattern, x, perl = TRUE)
  base[prefixed] <- sub(source_prefix_pattern, "", x[prefixed], perl = TRUE)
  base[prefixed & !grepl("[[:alpha:]]", base)] <- NA_character_
  base[base == x] <- NA_character_
  base <- trimws(base)
  base[!nzchar(base)] <- NA_character_
  base
}

search_name_candidates <- function(dedup, local = NULL) {
  exact <- qualified_exact(dedup, local)
  retried <- retry_name_skeletons(exact$hits, dedup)
  hits <- retried$hits
  tied <- !is.na(hits[["tied_dtxsids"]] %||% rep(NA_character_, nrow(hits)))
  hits$source_tier <- dplyr::if_else(tied, "exact_tied", "exact")
  missed <- setdiff(dedup$unique_names, c(hits$searchValue[!is.na(hits$dtxsid) | tied], names(retried$queries)))
  failed <- getOption("concert.lookup_session")$retry$exact_name
  blocked <- c(failed[has_composition(failed)], names(exact$queries)[exact$queries %in% failed])
  missed <- setdiff(missed, blocked)
  retried$queries <- c(retried$queries, exact$queries)
  retried$tie_shadow <- dplyr::bind_rows(retried$tie_shadow, exact$tie_shadow)
  keys <- dedup$dedup_key_map
  eligible <- keys$tag_type == "Name" & !keys$row_idx %in% dedup$skipped_rows
  qualified <- intersect(missed, keys$dedup_key[eligible])
  # Preserve existing grade and prefix evidence on degraded service. Only
  # the additional product-role comparison requires a completed miss.
  qualified <- qualified[!is_descriptor_query(qualified) | !qualified %in% failed]
  query <- searchable_name(qualifier_lookup_name(qualified))
  qualified <- qualified[!is.na(query)]
  query <- query[!is.na(query)]
  if (!length(query)) {
    retried$hits <- hits
    retried$missed <- missed
    return(retried)
  }
  extra <- alternate_exact(query, hits, dedup$unique_names)
  candidates <- extra$hits
  found <- !candidates$searchName %in% "InChIKey Skeleton" &
    (!is.na(candidates$dtxsid) | !is.na(candidates[["tied_dtxsids"]] %||% NA))
  # Removing a product role can identify a family, not a particular form.
  # Preserve this as comparison evidence, never a second consensus vote.
  descriptor <- which(is_descriptor_query(qualified))
  if (length(descriptor)) {
    role <- stringr::str_extract(qualified[descriptor], descriptor_suffix)
    details <- paste(
      qualified[descriptor],
      "descriptor",
      trimws(role),
      query[descriptor],
      candidates$dtxsid[descriptor],
      candidates$preferredName[descriptor],
      sep = " | "
    )
    retried$audit <- c(retried$audit, stats::setNames(details, qualified[descriptor]))
    supported <- descriptor[found[descriptor] & !is.na(candidates$dtxsid[descriptor])]
    retried$descriptor <- stats::setNames(candidates$dtxsid[supported], qualified[supported])
    found[descriptor] <- FALSE
  }
  if (any(found)) {
    fallback <- candidates[found, ]
    fallback$searchName <- query[found]
    fallback$searchValue <- qualified[found]
    fallback$source_tier <- "qualifier_fallback"
    hits <- dplyr::bind_rows(hits[!hits$searchValue %in% qualified[found], ], fallback)
    shared <- keys$dedup_key[keys$tag_type %in% c("Other", "Synonym")]
    missed <- setdiff(missed, setdiff(qualified[found], shared))
  }
  list(
    hits = hits,
    missed = missed,
    tie_shadow = dplyr::bind_rows(extra$tie_shadow, retried$tie_shadow),
    queries = c(stats::setNames(query, qualified), retried$queries),
    audit = retried$audit,
    descriptor = retried$descriptor
  )
}

#' Run tiered search: exact -> CAS -> starts-with (3-char min)
#'
#' @param dedup_result Output of deduplicate_tagged_columns
#' @return Tibble of all lookup results with source_tier column
run_tiered_search <- function(dedup_result) {
  all_results <- list()

  # Resolve unambiguous exact matches locally before querying CompTox.
  local <- cichem_matches(dedup_result)
  if (length(dedup_result$unique_names) > 0) {
    candidates <- search_name_candidates(dedup_result, local$names)
    missed_names <- candidates$missed
    if (nrow(candidates$hits) > 0) {
      all_results[[length(all_results) + 1]] <- candidates$hits
    }

    # Tier 2: CAS validation on exact misses
    if (length(missed_names) > 0) {
      cas_from_names <- validate_and_lookup_cas(missed_names)

      if (nrow(cas_from_names) > 0) {
        cas_name_common <- tibble::tibble(
          searchValue = cas_from_names$original_cas,
          dtxsid = cas_from_names$dtxsid,
          preferredName = cas_from_names$preferredName,
          searchName = dplyr::if_else(!is.na(cas_from_names$dtxsid), "CAS-RN", NA_character_),
          rank = cas_from_names$rank,
          source_tier = dplyr::case_when(
            !is.na(cas_from_names$dtxsid) ~ "cas",
            cas_from_names$is_valid ~ "cas_no_match",
            TRUE ~ "cas_invalid"
          )
        )
        all_results[[length(all_results) + 1]] <- cas_name_common
      }

      cas_matched <- cas_from_names$original_cas[!is.na(cas_from_names$dtxsid)]
      still_missed <- setdiff(missed_names, cas_matched)

      # Tier 3: Starts-with on remaining misses (3-char minimum)
      if (length(still_missed) > 0) {
        sw_candidates <- still_missed[nchar(still_missed) >= 3]

        if (length(sw_candidates) > 0) {
          sw_results <- search_starts_with(sw_candidates)
          if (nrow(sw_results) > 0) {
            sw_results$source_tier <- "starts_with"
            all_results[[length(all_results) + 1]] <- sw_results
          }

          # Find remaining misses after starts-with
          sw_matched <- sw_results$searchValue[!is.na(sw_results$dtxsid)]
          final_missed <- setdiff(still_missed, sw_matched)
        } else {
          final_missed <- still_missed
        }

        # Add all-tier misses for names
        if (length(final_missed) > 0) {
          miss_rows <- tibble::tibble(
            searchValue = final_missed,
            dtxsid = NA_character_,
            preferredName = NA_character_,
            searchName = NA_character_,
            rank = NA_integer_,
            source_tier = "miss"
          )
          all_results[[length(all_results) + 1]] <- miss_rows
        }
      }
    }
  }

  # Tier 4: CAS validation for CASRN-tagged columns (separate path)
  if (length(dedup_result$unique_cas) > 0) {
    all_results[[length(all_results) + 1]] <- search_cas_columns(dedup_result$unique_cas, local$cas)
  }

  if (length(all_results) == 0) {
    return(tibble::tibble(
      searchValue = character(0),
      dtxsid = character(0),
      preferredName = character(0),
      searchName = character(0),
      rank = integer(0),
      source_tier = character(0)
    ))
  }

  combined <- dplyr::bind_rows(all_results)

  # Summary message
  n_exact <- sum(combined$source_tier == "exact", na.rm = TRUE)
  n_sw <- sum(combined$source_tier == "starts_with", na.rm = TRUE)
  n_cas <- sum(combined$source_tier == "cas", na.rm = TRUE)
  n_miss <- sum(combined$source_tier == "miss", na.rm = TRUE)
  message(sprintf(
    "Results: %d exact, %d starts-with, %d CAS, %d misses",
    n_exact,
    n_sw,
    n_cas,
    n_miss
  ))

  combined
}

# ============================================================================
# pick_synonym_hit
# ============================================================================

# Choose the evidence a row's synonym parts give. `hits` are the deduplicated
# lookup rows for the row's parts. Loose evidence never decides: fuzzy WQX hits
# are ignored, starts-with hits only count when nothing firmer hit, and WQX
# vocabulary hits only count when no part resolved to a DTXSID.
#   - one distinct DTXSID among exact/CAS parts: the best-ranked such hit;
#   - several, or parts that tie between DTXSIDs: a tie, which classify_consensus
#     resolves against the other sources (an unresolved tie goes to review);
#   - otherwise starts-with, then WQX exact/alias hits when they agree;
#   - otherwise nothing.
# Returns list(pos = row of `hits` or NA, tied = "a; b" or NA, tier = "miss" or NA). A tie also
# returns `names`, the tied DTXSIDs' names joined in the same order (see synonym_tie_names()).
pick_synonym_hit <- function(hits) {
  none <- list(pos = NA_integer_, tied = NA_character_, tier = if (nrow(hits) > 0L) "miss" else NA_character_)
  if (nrow(hits) == 0L) {
    return(none)
  }
  tier <- as.character(hits$source_tier)
  tied_col <- as.character(hits[["tied_dtxsids"]] %||% rep(NA_character_, nrow(hits)))
  best <- function(rows) rows[order(is.na(hits$rank[rows]), hits$rank[rows])][1]

  definite <- which(!is.na(hits$dtxsid) & tier %in% c("exact", "cas"))
  tie_sets <- lapply(tied_col[is.na(hits$dtxsid) & !is.na(tied_col)], strsplit, split = "; ", fixed = TRUE)
  tie_sets <- lapply(tie_sets, `[[`, 1L)
  if (length(definite) > 0L || length(tie_sets) > 0L) {
    candidates <- unique(hits$dtxsid[definite])
    if (length(candidates) > 0L) {
      # A tie that includes a definite hit supports it; a disjoint tie competes.
      for (ties in tie_sets) {
        if (!any(ties %in% candidates)) candidates <- union(candidates, ties)
      }
    } else {
      candidates <- Reduce(intersect, tie_sets)
      if (length(candidates) == 0L) candidates <- unique(unlist(tie_sets))
    }
    if (length(candidates) == 1L && length(definite) > 0L) {
      pos <- best(definite[hits$dtxsid[definite] == candidates])
      return(list(pos = pos, tied = NA_character_, tier = NA_character_))
    }
    return(list(
      pos = NA_integer_,
      tied = paste(candidates, collapse = "; "),
      tier = "exact_tied",
      names = synonym_tie_names(hits, candidates)
    ))
  }

  loose <- which(!is.na(hits$dtxsid) & tier == "starts_with")
  if (length(loose) > 0L && length(unique(hits$dtxsid[loose])) == 1L) {
    return(list(pos = best(loose), tied = NA_character_, tier = NA_character_))
  }

  vocab <- which(tier %in% c("wqx_exact", "wqx_alias"))
  if (length(vocab) > 0L && length(unique(tolower(hits$preferredName[vocab]))) == 1L) {
    return(list(pos = vocab[1], tied = NA_character_, tier = NA_character_))
  }
  none
}

# Names for a synonym tie's DTXSIDs, joined in the same order as the DTXSIDs, like search_exact's
# tied names, so a tie that consensus settles keeps the settled DTXSID's name (#203). Names come
# from the definite hits and from each tied hit's own joined names. NA unless every DTXSID has one.
synonym_tie_names <- function(hits, ids) {
  known <- character()
  tied_col <- as.character(hits[["tied_dtxsids"]] %||% rep(NA_character_, nrow(hits)))
  for (r in seq_len(nrow(hits))) {
    name <- as.character(hits$preferredName[r])
    if (is.na(name)) {
      next
    }
    if (!is.na(hits$dtxsid[r])) {
      known[hits$dtxsid[r]] <- name
    } else if (!is.na(tied_col[r])) {
      tied_ids <- strsplit(tied_col[r], "; ", fixed = TRUE)[[1]]
      tied_names <- strsplit(name, "; ", fixed = TRUE)[[1]]
      if (length(tied_names) == length(tied_ids)) known[tied_ids] <- tied_names
    }
  }
  found <- unname(known[ids])
  if (anyNA(found)) NA_character_ else paste(found, collapse = "; ")
}

# ============================================================================
# map_results_to_rows
# ============================================================================

lookup_suffixes <- function(tag_cols, input_names) {
  base_cols <- tag_cols[!startsWith(as.character(tag_cols), "cas_extract_")]
  # Reserve the entire owned WQX namespace even when this run has no WQX
  # matches. Otherwise raw input fields could share the generated ID suffix
  # and be mistaken for attributed vocabulary evidence by downstream readers.
  reserved_fields <- c("dtxsid", "name_lookup_audit", wqx_candidate_fields())

  vapply(
    tag_cols,
    function(col) {
      suffix <- if (identical(base_cols, col) || length(tag_cols) == 1L) "" else paste0("_", col)
      if (any(paste0(reserved_fields, suffix) %in% input_names)) {
        suffix <- paste0("_lookup_", col)
        while (any(paste0(reserved_fields, suffix) %in% input_names)) {
          suffix <- paste0(suffix, "_lookup")
        }
      }
      suffix
    },
    character(1)
  )
}

#' Map lookup results back to all original rows
#'
#' @param df Original data frame
#' @param dedup_key_map Dedup key map from deduplicate_tagged_columns
#' @param lookup_results Lookup results from run_tiered_search
#' @param pre_resolved Optional tibble with row_idx, column_name, dtxsid,
#'   preferredName and source_tier for pre-resolved name cells. Only the
#'   matching name cell receives this evidence.
#' @return Original df with lookup columns joined back
map_results_to_rows <- function(df, dedup_key_map, lookup_results, pre_resolved = NULL) {
  input_rows <- nrow(df)
  wqx_fields <- intersect(wqx_candidate_fields(), names(lookup_results))
  # A name and a synonym can share a key. Only Name cells use the stripped query.
  fallback <- lookup_results$source_tier %in% "qualifier_fallback"
  fallback_hits <- lookup_results[fallback, , drop = FALSE]
  lookup_results <- lookup_results[!fallback, , drop = FALSE]

  # Build a fast lookup table: searchValue -> best result
  # Prefer resolved rows (non-NA dtxsid or preferredName) over unresolved, then lowest rank
  lookup_deduped <- lookup_results |>
    dplyr::arrange(
      is.na(dtxsid) & is.na(preferredName),
      rank
    ) |>
    dplyr::distinct(searchValue, .keep_all = TRUE)

  # Named list for O(1) lookup by searchValue
  lookup_idx <- stats::setNames(seq_len(nrow(lookup_deduped)), lookup_deduped$searchValue)
  name_idx <- lookup_idx
  if (nrow(fallback_hits)) {
    blocked <- get_blocked_cleaning_rows(df)
    name_idx[fallback_hits$searchValue] <- nrow(lookup_deduped) + seq_len(nrow(fallback_hits))
    lookup_deduped <- dplyr::bind_rows(lookup_deduped, fallback_hits)
  }

  message(sprintf(
    "[map_results_to_rows] Input: %d rows, %d lookup results (%d unique searchValues)",
    input_rows,
    nrow(lookup_results),
    nrow(lookup_deduped)
  ))

  dedup_key_map <- dedup_key_map[active_lookup_keys(dedup_key_map), , drop = FALSE]

  tag_cols <- unique(dedup_key_map$column_name)
  if (NROW(pre_resolved) > 0L && !"column_name" %in% names(pre_resolved)) {
    # Legacy callers supplied row indices only.
    name_cols <- unique(dedup_key_map$column_name[dedup_key_map$tag_type == "Name"])
    if (length(name_cols) == 1L) pre_resolved$column_name <- name_cols
  }
  base_cols <- tag_cols[!startsWith(as.character(tag_cols), "cas_extract_")]
  suffixes <- lookup_suffixes(tag_cols, names(df))
  synonym_queries <- list()
  registry <- character(input_rows)
  df$lookup_evidence_columns <- registry

  for (col in tag_cols) {
    col_keys <- dedup_key_map |>
      dplyr::filter(column_name == col)
    suffix <- suffixes[[col]]
    # Base tags always count. An extracted CAS counts only where the input supplied one.
    rows <- if (col %in% base_cols) seq_len(input_rows) else unique(col_keys$row_idx)
    lookup_col <- paste0("dtxsid", suffix)
    registry[rows] <- ifelse(nzchar(registry[rows]), paste(registry[rows], lookup_col, sep = ";"), lookup_col)

    # Pre-allocate result vectors matching df row count
    dtxsid_vec <- rep(NA_character_, input_rows)
    pref_vec <- rep(NA_character_, input_rows)
    search_vec <- rep(NA_character_, input_rows)
    rank_vec <- rep(NA_integer_, input_rows)
    tier_vec <- rep(NA_character_, input_rows)
    wqx_conf_vec <- rep(NA_real_, input_rows)
    tied_vec <- rep(NA_character_, input_rows)
    synonym <- nrow(col_keys) > 0L && "tag_type" %in% names(col_keys) && all(col_keys$tag_type == "Synonym")
    if (synonym) {
      selected_query <- rep(NA_character_, input_rows)
    }
    wqx_vectors <- lapply(wqx_fields, function(field) {
      if (is.numeric(lookup_deduped[[field]])) rep(NA_real_, input_rows) else rep(NA_character_, input_rows)
    })
    names(wqx_vectors) <- wqx_fields

    assign_hit <- function(ridx, match_pos) {
      if (synonym) {
        selected_query[ridx] <<- lookup_deduped$searchValue[match_pos]
      }
      dtxsid_vec[ridx] <<- lookup_deduped$dtxsid[match_pos]
      pref_vec[ridx] <<- lookup_deduped$preferredName[match_pos]
      search_vec[ridx] <<- lookup_deduped$searchName[match_pos]
      rank_vec[ridx] <<- lookup_deduped$rank[match_pos]
      tier_vec[ridx] <<- lookup_deduped$source_tier[match_pos]
      for (field in wqx_fields) {
        wqx_vectors[[field]][ridx] <<- lookup_deduped[[field]][match_pos]
      }
      if ("wqx_confidence" %in% names(lookup_deduped)) {
        wqx_conf_vec[ridx] <<- lookup_deduped$wqx_confidence[match_pos]
      }
      if ("tied_dtxsids" %in% names(lookup_deduped)) {
        tied_vec[ridx] <<- lookup_deduped$tied_dtxsids[match_pos]
      }
    }

    if (synonym) {
      # Several parts per row: pick one piece of evidence, never overwrite in turn.
      pairs <- dplyr::distinct(tibble::tibble(row = col_keys$row_idx, pos = unname(lookup_idx[col_keys$dedup_key])))
      pairs <- pairs[!is.na(pairs$pos), , drop = FALSE]
      pairs$dtxsid <- lookup_deduped$dtxsid[pairs$pos]
      pairs$definite <- !is.na(pairs$dtxsid) & lookup_deduped$source_tier[pairs$pos] %in% c("exact", "cas")
      pairs$rank <- lookup_deduped$rank[pairs$pos]

      # Fast path, vectorized: every part resolved to the same exact/CAS DTXSID.
      agreed <- pairs |>
        dplyr::group_by(row) |>
        dplyr::summarise(agreed = all(definite) && dplyr::n_distinct(dtxsid) == 1L, .groups = "drop")
      fast_rows <- agreed$row[agreed$agreed]
      fast <- pairs[pairs$row %in% fast_rows, , drop = FALSE]
      fast <- fast[order(fast$row, is.na(fast$rank), fast$rank), , drop = FALSE]
      fast <- fast[!duplicated(fast$row), , drop = FALSE]
      if (nrow(fast) > 0L) {
        assign_hit(fast$row, fast$pos)
      }

      slow <- pairs[!pairs$row %in% fast_rows, , drop = FALSE]
      by_row <- split(slow$pos, slow$row)
      for (k in seq_along(by_row)) {
        ridx <- as.integer(names(by_row)[k])
        row_pos <- by_row[[k]]
        pick <- pick_synonym_hit(lookup_deduped[row_pos, , drop = FALSE])
        if (!is.na(pick$pos)) {
          assign_hit(ridx, row_pos[pick$pos])
        } else if (!is.na(pick$tied)) {
          tier_vec[ridx] <- pick$tier
          tied_vec[ridx] <- pick$tied
          pref_vec[ridx] <- pick$names
        } else if (!is.na(pick$tier)) {
          tier_vec[ridx] <- pick$tier
        }
      }
    } else {
      # Fill in results by direct index lookup
      pos <- lookup_idx[col_keys$dedup_key]
      if (nrow(fallback_hits) && all(col_keys[["tag_type"]] == "Name")) {
        eligible <- !col_keys$row_idx %in% blocked
        pos[eligible] <- name_idx[col_keys$dedup_key[eligible]]
      }
      # Preserve key order so the last matched key still wins for repeated rows.
      matched <- which(!is.na(pos))
      if (length(matched)) {
        assign_hit(col_keys$row_idx[matched], pos[matched])
      }
      if ("fallback_query" %in% names(col_keys)) {
        attempted <- which(!is.na(col_keys$fallback_query) & is.na(search_vec[col_keys$row_idx]))
        search_vec[col_keys$row_idx[attempted]] <- col_keys$fallback_query[attempted]
      }
    }

    if ("lookup_audit" %in% names(col_keys) && !all(is.na(col_keys$lookup_audit))) {
      audit <- rep(NA_character_, input_rows)
      details <- col_keys |>
        dplyr::filter(!is.na(lookup_audit)) |>
        dplyr::summarise(detail = paste(lookup_audit, collapse = "; "), .by = row_idx)
      audit[details$row_idx] <- details$detail
      df[[paste0("name_lookup_audit", suffix)]] <- audit
    }
    if (NROW(pre_resolved) > 0L && col %in% pre_resolved[["column_name"]]) {
      picks <- pre_resolved[pre_resolved$column_name == col, , drop = FALSE]
      idx <- picks$row_idx
      dtxsid_vec[idx] <- picks$dtxsid
      pref_vec[idx] <- picks$preferredName
      search_vec[idx] <- NA_character_
      rank_vec[idx] <- 0L
      tier_vec[idx] <- picks$source_tier
    }

    if (synonym) {
      synonym_queries[[col]] <- selected_query
    }
    for (field in wqx_fields) {
      df[[paste0(field, suffix)]] <- wqx_vectors[[field]]
    }

    # Assign columns to df (no joins - row count cannot change)
    df[[lookup_col]] <- dtxsid_vec
    df[[paste0("preferredName", suffix)]] <- pref_vec
    df[[paste0("searchName", suffix)]] <- search_vec
    df[[paste0("rank", suffix)]] <- rank_vec
    df[[paste0("source_tier", suffix)]] <- tier_vec
    df[[paste0("wqx_confidence", suffix)]] <- wqx_conf_vec
    df[[paste0("tied_dtxsids", suffix)]] <- tied_vec
  }

  df$lookup_evidence_columns <- registry
  if (length(synonym_queries)) {
    attr(df, "synonym_queries") <- synonym_queries
  }

  message(sprintf("[map_results_to_rows] Output: %d rows (no joins used)", nrow(df)))
  df
}

# ============================================================================
# Search failures
# ============================================================================

# Lookups below swallow API failures so one bad call does not end a long run.
# ponytail: a package-level collector, reset by each run_curation_pipeline()
# call; pass a collector through the call chain if pipelines ever run
# concurrently in one process.
.search_failures <- new.env(parent = emptyenv())
.search_failures$rows <- list()

record_search_failure <- function(lookup, n_queries, message) {
  .search_failures$rows[[length(.search_failures$rows) + 1L]] <-
    tibble::tibble(lookup = lookup, n_queries = as.integer(n_queries), message = message)
}

# DSSTox names for pre-resolved isotope DTXSIDs. These rows skip the name search that would
# otherwise supply the name (#203). A failed lookup leaves the names NA; the DTXSIDs still stand.
isotope_preferred_names <- function(ids, lookup_fn) {
  wanted <- unique(ids[!is.na(ids)])
  preferred <- function(details, keys) {
    if (!is.data.frame(details) || !all(c("dtxsid", "preferredName") %in% names(details))) {
      return(rep(NA_character_, length(keys)))
    }
    values <- searchable_name(as.character(details$preferredName))
    valid <- !is.na(values) & nzchar(trimws(values))
    values[valid][match(keys, as.character(details$dtxsid[valid]))]
  }

  # Read only complete names. An isotope name alone cannot populate a full
  # enrichment record or establish that synonyms have already been fetched.
  result <- preferred(.lookup_cache$enrichment, wanted)
  missing <- which(is.na(result))
  if (length(missing)) {
    shared <- read_chemical_cache(chemical_cache_path("enrichment"), wanted[missing])$rows
    result[missing] <- preferred(shared, wanted[missing])
  }
  missing <- which(is.na(result))
  if (length(missing)) {
    details <- tryCatch(
      {
        require_online()
        lookup_fn(wanted[missing])
      },
      error = function(e) e
    )
    result[missing] <- preferred(details, wanted[missing])
    if (anyNA(result)) {
      reason <- if (inherits(details, "error")) {
        conditionMessage(details)
      } else {
        "Missing dtxsid or preferredName in the response"
      }
      message("[pipeline] Isotope name lookup failed, leaving names blank: ", reason)
      queue_retry("isotope_names", wanted[is.na(result)])
      record_search_failure("isotope_names", sum(is.na(result)), reason)
    }
  }
  result[match(ids, wanted)]
}

collected_search_failures <- function() {
  rows <- dplyr::bind_rows(.search_failures$rows)
  if (!nrow(rows)) {
    return(tibble::tibble(lookup = character(), n_queries = integer(), message = character()))
  }
  rows |>
    dplyr::group_by(lookup) |>
    dplyr::summarise(n_queries = sum(n_queries), message = dplyr::first(message), .groups = "drop")
}

#' Count degraded lookups in a curation pipeline result
#'
#' Combines the failures `run_curation_pipeline()` swallowed (counted in
#' queries) with the per-row failure statuses of the WQX CAS, PubChem, desalt,
#' resolver and source-identifier lookups (counted in rows).
#'
#' @param pipeline_result A list returned by [run_curation_pipeline()].
#' @return A tibble with columns lookup, n and unit; zero rows when nothing failed.
#' @export
search_failure_summary <- function(pipeline_result) {
  rs <- pipeline_result$results
  # Status cells can hold several "; "-joined statuses, one per query.
  failed_rows <- function(cols, statuses) {
    cols <- intersect(cols, names(rs))
    if (!length(cols)) {
      return(0L)
    }
    sum(Reduce(
      `|`,
      lapply(cols, function(col) {
        vapply(strsplit(as.character(rs[[col]]), "; ", fixed = TRUE), function(x) any(x %in% statuses), logical(1))
      })
    ))
  }
  searched <- pipeline_result$search_failures
  status <- tibble::tibble(
    lookup = c("wqx_cas", "pubchem", "desalt", "resolver", "source_identifier"),
    n = c(
      failed_rows(wqx_review_columns(rs, "wqx_cas_lookup_status"), "unavailable"),
      failed_rows("pubchem_lookup_status", c("error", "synonyms_error", "pending")),
      failed_rows("parent_lookup_status", "error"),
      failed_rows("resolver_lookup_status", c("error", "unverified")),
      sum(pipeline_result$source_identifier_evidence$validation_status %in% "unavailable")
    ),
    unit = "rows"
  )
  dplyr::bind_rows(
    if (NROW(searched)) tibble::tibble(lookup = searched$lookup, n = searched$n_queries, unit = "queries"),
    status[status$n > 0, ]
  )
}

# NULL when nothing failed, else one line naming each failed lookup and count.
search_failure_message <- function(summary, hint) {
  if (!NROW(summary)) {
    return(NULL)
  }
  paste0(
    "Degraded curation search: ",
    paste(sprintf("%s %d %s", summary$lookup, as.integer(summary$n), summary$unit), collapse = ", "),
    " failed. ",
    hint
  )
}

# ============================================================================
# run_curation_pipeline
# ============================================================================

#' Orchestrate the full curation pipeline: dedup -> search -> map -> consensus -> resolution
#'
#' When a local CICHEM database is available, scytale looks up names and
#' validated CAS numbers first. Only a single matching chemical with one active
#' DTXSID can supply a local hit. Ambiguous and missing matches go to CompTox.
#' CONCERT cross-checks local hits against CompTox and retains conflicting
#' identities as tied candidates, even on the first search.
#' Set `options(concert.cichem_path = FALSE)` to disable local search, or set
#' it to an extracted CICHEM DuckDB file to select a specific snapshot.
#'
#' A conflict between an exact Name hit and a CAS hit requires manual review.
#' Whole-field disclosures such as `Listed Below` stay in the review data
#' without generating a name query. Independent CAS and DTXSID evidence
#' remains available.
#'
#' A missed Name with a source prefix (`NFIDB:` or a component label such
#' as `Part A:`) gets a second exact lookup without the prefix. Otherwise,
#' a trailing isomer or technical qualifier can be omitted for that lookup.
#' The original name stays intact and the fallback query is recorded in
#' the source's `searchName` field. A `qualifier_fallback` hit needs a
#' matching CAS hit or an explicit reviewer pick.
#'
#' Exact queries, resolver responses and PubChem evidence are shared across
#' projects for the current OS user. See [curate_headless()] for cache controls.
#' Set `options(concert.chemical_cache = FALSE)` to opt out.
#'
#' **Shadow mode**
#' Set `options(concert.local_name_ties = "shadow")` to evaluate the local
#' DSSTox shortcut while keeping normal individual CompTox checks and cache
#' reuse. The default (`FALSE`) runs those checks without the comparison.
#' `TRUE` enables the shortcut. These settings do not add a consensus vote.
#'
#' In `tie_shadow`, `eligible` predicts which names qualify on a cold run.
#' `would_skip` excludes names with a cached GET answer. Counts refer to
#' result rows for each name. `extra_dtxsids` lists IDs returned only by GET,
#' including lower-ranked hits. `missed_conflict` flags an eligible name with
#' a best-ranked GET alternative, even when replaying saved evidence. It is
#' `NA` for ineligible names or when no ranked GET result was available
#' (`get_verified = FALSE`). A matching result measures agreement with the
#' full search and does not establish the correct chemical identity.
#'
#' Each normalized CAS number and DTXSID pair counts once per row in
#' consensus and QC, even when supplied, extracted or found through a name.
#' A class or form that disagrees with the lookup evidence requires a scoped
#' identity decision before a candidate can become an accepted identity.
#' All mapped lookup fields remain available for audit. A separate name
#' match still corroborates a CAS hit and conflicting DTXSIDs still disagree.
#'
#' @param clean_data The cleaned data frame (data_store$clean)
#' @param column_tags Named list (col_name -> "Name"|"CASRN"|"Other"|"Synonym").
#'   A "Synonym" column holds `;`-separated extra names for the row's own
#'   chemical (see [format_synonyms()]). Each part is looked up and the column
#'   contributes one evidence source for its row; it never adds rows. Like any
#'   other tagged column it counts as a consensus source, so rows whose synonym
#'   cell is empty or unresolved reach at most `agree_caveat`.
#' @param progress_callback Optional function(stage, message) for reporting progress to Shiny
#' @param dedup_only If TRUE, return after dedup stage with just counts (for preview)
#' @param wqx_threshold Numeric WQX fuzzy matching threshold.
#' @param starts_with Logical. If TRUE, enables CompTox starts-with fallback
#'   search for names unresolved by exact, CAS, and WQX matching.
#' @param pubchem Logical. If TRUE, add exact-name PubChem candidates for
#'   unresolved rows without assigning DTXSIDs.
#' @param desalt Logical. If TRUE, suggest parent names and DTXSIDs for
#'   unresolved salt names without assigning them. Independent of `pubchem`.
#' @param original_data Optional input rows used for the original name lookup.
#' @param ignored_identifier_cols Deliberately unused identifier metadata columns.
#' @param source_lookup_fn Injectable authoritative DTXSID details lookup, used for source DTXSID
#'   columns and for the names of isotope rows resolved during cleaning.
#' @param wqx_cas_lookup_fn Injectable CAS lookup for canonical WQX dictionary
#'   evidence. Receives deduplicated valid CAS values and returns original_cas
#'   (or validated_cas), dtxsid, preferredName, and optional lookup_status. All
#'   hits remain review candidates; no candidate is selected or accepted.
#'   Statuses distinguish candidate, not_found, unavailable, missing, invalid,
#'   and ambiguous dictionary evidence. Independent of `pubchem`. Mapped
#'   `wqx_match_distance` is lossless 17-digit decimal text for portable evidence
#'   fingerprints; the matcher's `match_distance` remains numeric.
#' @return List with results, dedup_summary, search_summary, consensus_summary,
#'   synonym_diagnostics (columns that look comma-delimited), and
#'   search_failures (lookups whose API call failed; see [search_failure_summary()]).
#'   In shadow mode a full run also returns `tie_shadow`, one row per distinct
#'   CICHEM name selected for an individual CompTox tie check.
#' @export
run_curation_pipeline <- function(
  clean_data,
  column_tags,
  progress_callback = NULL,
  dedup_only = FALSE,
  wqx_threshold = 0.85,
  starts_with = FALSE,
  pubchem = FALSE,
  original_data = NULL,
  desalt = FALSE,
  ignored_identifier_cols = character(),
  source_lookup_fn = source_identifier_lookup,
  wqx_cas_lookup_fn = validate_and_lookup_cas
) {
  last <- proc.time()[["elapsed"]]
  elapsed <- function(stage) {
    now <- proc.time()[["elapsed"]]
    message(sprintf("[timing] %s %.2fs", stage, now - last))
    last <<- now
  }
  validate_source_identifier_config(clean_data, column_tags, ignored_identifier_cols)
  .search_failures$rows <- list()
  if (is.null(getOption("concert.lookup_session"))) {
    old <- options(concert.lookup_session = lookup_session(FALSE, FALSE))
    on.exit(options(old), add = TRUE)
  }
  source_tags <- column_tags
  identifier_diagnostics <- unused_source_identifier_diagnostics(clean_data, column_tags, ignored_identifier_cols)
  if (nrow(identifier_diagnostics)) {
    warning(
      "Unused source identifier columns: ",
      paste(identifier_diagnostics$column, collapse = ", "),
      ". Assign DTXSID role or configure ignored_identifier_cols.",
      call. = FALSE
    )
  }
  synonym_diagnostics <- synonym_delimiter_diagnostics(clean_data, column_tags)
  warn_synonym_delimiter(synonym_diagnostics)
  column_tags <- column_tags[unlist(column_tags) %in% c("Name", "CASRN", "Other", "Synonym")]
  dedup_result <- curation_search_keys(clean_data, column_tags)
  track_checkpoint_rows(dedup_result, clean_data, source_tags)
  search_skip_rows <- dedup_result$skipped_rows
  pre_resolved <- dedup_result$pre_resolved

  n_other <- sum(column_tags %in% c("Other", "Synonym"))
  dedup_msg <- sprintf(
    "Deduplicated: %d unique names (including %d Other/Synonym columns), %d unique CAS",
    length(dedup_result$unique_names),
    n_other,
    length(dedup_result$unique_cas)
  )

  if (!is.null(progress_callback)) {
    progress_callback("dedup", dedup_msg)
  }

  # Return early if dedup_only
  if (dedup_only) {
    return(list(
      dedup_summary = list(
        n_names = length(dedup_result$unique_names),
        n_cas = length(dedup_result$unique_cas)
      )
    ))
  }

  # Look up names for pre-resolved cells only after the count-only preview.
  if (NROW(pre_resolved) > 0L) {
    pre_resolved$preferredName <- isotope_preferred_names(pre_resolved$dtxsid, source_lookup_fn)
  }

  elapsed("prepare")
  # Stage 2: Tiered search (inline orchestration for progress callbacks)
  all_results <- list()
  n_exact <- 0
  n_starts_with <- 0
  n_cas_from_names <- 0
  n_cas_from_columns <- 0
  n_miss <- 0
  n_wqx <- 0L

  # Resolve unambiguous exact matches locally before querying CompTox.
  path <- cichem_path()
  local <- cichem_matches(dedup_result, path)
  if (!is.null(path)) {
    elapsed("CICHEM")
  }
  if (length(dedup_result$unique_names) > 0) {
    candidates <- search_name_candidates(dedup_result, local$names)
    # Keep attempts, including unanswered requests, on the original Name
    # key. These are alternative queries for one source, never extra votes.
    if (length(candidates$queries)) {
      keys <- dedup_result$dedup_key_map
      eligible <- keys$tag_type == "Name" & !keys$row_idx %in% search_skip_rows
      keys$fallback_query <- NA_character_
      keys$fallback_query[eligible] <- candidates$queries[keys$dedup_key[eligible]]
      if (length(candidates$descriptor)) {
        keys$descriptor_id <- NA_character_
        keys$descriptor_id[eligible] <- candidates$descriptor[keys$dedup_key[eligible]]
      }
      if (length(candidates$audit)) {
        retry <- eligible |
          (keys$tag_type == "Synonym" &
            !keys$row_idx %in% search_skip_rows &
            !grepl(descriptor_suffix, keys$dedup_key, perl = TRUE))
        keys$lookup_audit <- NA_character_
        keys$lookup_audit[retry] <- candidates$audit[keys$dedup_key[retry]]
        keys$fallback_query[retry] <- candidates$queries[keys$dedup_key[retry]]
      }
      dedup_result$dedup_key_map <- keys
    }
    if (NROW(candidates$tie_shadow)) {
      local$tie_shadow <- dplyr::bind_rows(local$tie_shadow, candidates$tie_shadow)
    }
    elapsed("exact names and ties")
    missed_names <- candidates$missed
    if (nrow(candidates$hits) > 0) {
      all_results[[length(all_results) + 1]] <- candidates$hits
      n_exact <- sum(candidates$hits$source_tier == "exact" & !is.na(candidates$hits$dtxsid))
    }

    if (!is.null(progress_callback)) {
      progress_callback(
        "exact",
        sprintf(
          "Exact match: %d/%d found, %d falling back...",
          n_exact,
          length(dedup_result$unique_names),
          length(missed_names)
        )
      )
    }

    # Tier 2: CAS validation on exact misses (NEW POSITION)
    if (length(missed_names) > 0) {
      cas_from_names <- validate_and_lookup_cas(missed_names, failure_label = "cas_from_names")

      if (nrow(cas_from_names) > 0) {
        n_cas_from_names <- sum(!is.na(cas_from_names$dtxsid))

        cas_name_common <- tibble::tibble(
          searchValue = cas_from_names$original_cas,
          dtxsid = cas_from_names$dtxsid,
          preferredName = cas_from_names$preferredName,
          searchName = dplyr::if_else(!is.na(cas_from_names$dtxsid), "CAS-RN", NA_character_),
          rank = cas_from_names$rank,
          source_tier = dplyr::case_when(
            !is.na(cas_from_names$dtxsid) ~ "cas",
            cas_from_names$is_valid ~ "cas_no_match",
            TRUE ~ "cas_invalid"
          )
        )
        all_results[[length(all_results) + 1]] <- cas_name_common
      }

      elapsed("CAS from names")
      cas_matched <- cas_from_names$original_cas[!is.na(cas_from_names$dtxsid)]
      still_missed <- setdiff(missed_names, cas_matched)

      if (!is.null(progress_callback)) {
        progress_callback("cas_names", sprintf("CAS fallback on names: %d resolved...", length(cas_matched)))
      }

      # Tier 3: WQX - no character minimum (local dictionary, no API cost)
      if (length(still_missed) > 0) {
        cache_dir <- resolve_curation_reference_cache_dir()
        wqx_dict <- load_wqx_dictionary(cache_dir)
        wqx_raw <- match_wqx(still_missed, wqx_dict, threshold = wqx_threshold, verbose = FALSE)
        elapsed("WQX dictionary and matching")
        # A name that still holds several ';'-separated parts is a synonym bundle,
        # not one substance, so a fuzzy hit on the whole string is meaningless (#139).
        possible <- which(wqx_raw$match_tier == "fuzzy" & grepl(";", wqx_raw$input_name, fixed = TRUE))
        bundles <- possible[is_synonym_bundle(wqx_raw$input_name[possible])]
        wqx_raw$match_tier[bundles] <- "none"

        wqx_resolved <- wqx_raw[wqx_raw$match_tier != "none", ]
        n_wqx <- nrow(wqx_resolved)

        if (n_wqx > 0) {
          wqx_rows <- tibble::tibble(
            searchValue = wqx_resolved$input_name,
            dtxsid = NA_character_,
            preferredName = wqx_resolved$wqx_name,
            searchName = NA_character_,
            rank = NA_integer_,
            source_tier = paste0("wqx_", wqx_resolved$match_tier),
            wqx_confidence = ifelse(
              wqx_resolved$match_tier == "fuzzy",
              1 - wqx_resolved$match_distance,
              NA_real_
            )
          )
          wqx_rows <- dplyr::bind_cols(wqx_rows, wqx_dictionary_candidates(wqx_resolved, wqx_cas_lookup_fn))
          all_results[[length(all_results) + 1]] <- wqx_rows
        }

        elapsed("WQX candidate evidence")
        wqx_matched_names <- wqx_resolved$input_name
        final_missed <- setdiff(still_missed, wqx_matched_names)

        if (!is.null(progress_callback)) {
          progress_callback("wqx", sprintf("WQX match: %d more found...", n_wqx))
        }

        # Tier 4: Starts-with - only when enabled AND names remain
        if (starts_with && length(final_missed) > 0) {
          sw_candidates <- final_missed[nchar(final_missed) >= 3]
          if (length(sw_candidates) > 0) {
            sw_results <- search_starts_with(sw_candidates)
            if (nrow(sw_results) > 0) {
              sw_results$source_tier <- "starts_with"
              all_results[[length(all_results) + 1]] <- sw_results
              n_starts_with <- sum(!is.na(sw_results$dtxsid))
            }
            if (!is.null(progress_callback)) {
              progress_callback("starts_with", sprintf("Starts-with: %d more found...", n_starts_with))
            }
            sw_matched <- sw_results$searchValue[!is.na(sw_results$dtxsid)]
            final_missed <- setdiff(final_missed, sw_matched)
          }
        }

        n_miss <- length(final_missed)

        if (length(final_missed) > 0) {
          miss_rows <- tibble::tibble(
            searchValue = final_missed,
            dtxsid = NA_character_,
            preferredName = NA_character_,
            searchName = NA_character_,
            rank = NA_integer_,
            source_tier = "miss"
          )
          all_results[[length(all_results) + 1]] <- miss_rows
        }
      }
    }
  }

  # Tier 4: CAS validation for CASRN-tagged columns (separate path)
  if (length(dedup_result$unique_cas) > 0) {
    cas_results <- search_cas_columns(dedup_result$unique_cas, local$cas)
    n_cas_from_columns <- sum(!is.na(cas_results$dtxsid))
    all_results[[length(all_results) + 1]] <- cas_results

    if (!is.null(progress_callback)) {
      progress_callback(
        "cas_columns",
        sprintf(
          "CAS columns: %d valid, %d invalid...",
          n_cas_from_columns,
          length(dedup_result$unique_cas) - n_cas_from_columns
        )
      )
    }
  }

  elapsed("remaining names and CAS columns")
  # Combine all search results
  if (length(all_results) == 0) {
    combined_results <- tibble::tibble(
      searchValue = character(0),
      dtxsid = character(0),
      preferredName = character(0),
      searchName = character(0),
      rank = integer(0),
      source_tier = character(0)
    )
  } else {
    combined_results <- dplyr::bind_rows(all_results)
  }

  # Stage 3: Map results to rows
  message(sprintf(
    "[pipeline] clean_data: %d rows, combined_results: %d rows",
    nrow(clean_data),
    nrow(combined_results)
  ))
  mapped_df <- map_results_to_rows(
    clean_data,
    dedup_result$dedup_key_map,
    combined_results,
    pre_resolved = pre_resolved
  )

  # Assert row count preserved
  if (nrow(mapped_df) != nrow(clean_data)) {
    warning(sprintf(
      "[pipeline] CRITICAL: row count changed after mapping: %d -> %d. Truncating to original.",
      nrow(clean_data),
      nrow(mapped_df)
    ))
    mapped_df <- mapped_df[seq_len(nrow(clean_data)), , drop = FALSE]
  }

  # Stage 4: Consensus classification
  dtxsid_cols <- find_dtxsid_cols(mapped_df)
  synonym_queries <- attr(mapped_df, "synonym_queries")
  attr(mapped_df, "synonym_queries") <- NULL
  inputs <- list(
    cleaning_result = list(cleaned_data = clean_data),
    merged_chemical_tags = column_tags,
    clean_data = original_data %||% clean_data,
    synonym_queries = synonym_queries
  )
  classified_df <- classify_lookup_consensus(mapped_df, dtxsid_cols, inputs)

  # Compute consensus summary
  n_agree <- sum(classified_df$consensus_status == "agree", na.rm = TRUE)
  n_disagree <- sum(classified_df$consensus_status == "disagree", na.rm = TRUE)
  n_agree_caveat <- sum(classified_df$consensus_status == "agree_caveat", na.rm = TRUE)
  n_single <- sum(classified_df$consensus_status == "single", na.rm = TRUE)
  n_error <- sum(classified_df$consensus_status == "error", na.rm = TRUE)

  if (!is.null(progress_callback)) {
    progress_callback(
      "consensus",
      sprintf(
        "Consensus: %d agree, %d disagree, %d partial...",
        n_agree,
        n_disagree,
        n_agree_caveat
      )
    )
  }

  # Stage 5: Initialize resolution state
  resolved_df <- mark_identity_scope(init_resolution_state(classified_df), column_tags, dtxsid_cols)
  conflicts <- cas_conflict_reasons(
    resolved_df,
    dtxsid_cols,
    column_tags,
    which(resolved_df$consensus_status == "disagree")
  )
  held <- !is.na(conflicts)
  resolved_df$.resolution_reason[held] <- conflicts[held]
  keys <- dedup_result$dedup_key_map
  used <- unique(keys$column_name[active_lookup_keys(keys)])
  suffixes <- lookup_suffixes(used, names(clean_data))
  resolved_df <- assess_identity_quality(
    resolved_df,
    column_tags,
    suffixes,
    synonym_queries
  )
  resolved_df <- primary_verification(resolved_df, dedup_result, suffixes)
  if (!is.null(progress_callback)) {
    progress_callback("identifiers", "Checking source identifiers...")
  }
  source_result <- attach_source_identifier_evidence(resolved_df, source_tags, source_lookup_fn, original_data)
  resolved_df <- source_result$data
  elapsed("mapping and consensus")
  if (isTRUE(desalt)) {
    name_cols <- names(column_tags)[column_tags == "Name"]
    if (!is.null(progress_callback)) {
      progress_callback("parents", "Checking parent structures...")
    }
    resolved_df <- add_salt_parent_candidates(resolved_df, name_cols, original_data)
  }
  elapsed("salt parents")
  # Always on: only unresolved rows are queried and failures are recorded, not raised.
  if (!is.null(progress_callback)) {
    progress_callback("resolver", "Checking unresolved names...")
  }
  resolved_df <- add_resolver_candidates(
    resolved_df,
    names(column_tags)[column_tags == "Name"],
    original_data,
    cas_cols = names(column_tags)[column_tags == "CASRN"]
  )

  elapsed("resolver")
  if (isTRUE(pubchem)) {
    if (!is.null(progress_callback)) {
      progress_callback("pubchem", "Checking PubChem candidates...")
    }
    resolved_df <- pubchem_pass(resolved_df, column_tags, original_data, desalt)
  }
  # Return full pipeline result
  result <- list(
    results = resolved_df,
    source_identifier_evidence = source_result$evidence,
    identifier_diagnostics = identifier_diagnostics,
    synonym_diagnostics = synonym_diagnostics,
    search_failures = collected_search_failures(),
    dedup_summary = list(
      n_names = length(dedup_result$unique_names),
      n_cas = length(dedup_result$unique_cas)
    ),
    search_summary = list(
      n_exact = n_exact,
      n_starts_with = n_starts_with,
      n_cas_valid = n_cas_from_columns + n_cas_from_names,
      n_wqx = n_wqx,
      n_miss = n_miss
    ),
    consensus_summary = list(
      n_agree = n_agree,
      n_disagree = n_disagree,
      n_agree_caveat = n_agree_caveat,
      n_single = n_single,
      n_error = n_error
    )
  )
  if (shadow_name_ties()) {
    result$tie_shadow <- local$tie_shadow %||% tie_shadow_report()
  }
  if (length(synonym_queries)) {
    attr(result, "synonym_queries") <- synonym_queries
  }
  result
}

# ============================================================================
# enrich_candidates
# ============================================================================

structure_fields <- c("smiles", "qsarReadySmiles", "msReadySmiles")

empty_candidate_detail_cache <- function() {
  tibble::tibble(
    dtxsid = character(0),
    preferredName = character(0),
    casrn = character(0),
    molecular_formula = character(0),
    molecular_weight = numeric(0),
    rank = integer(0),
    smiles = character(),
    qsarReadySmiles = character(),
    msReadySmiles = character(),
    isMarkush = logical(0)
  )
}

normalize_markush_value <- function(x) {
  if (is.logical(x)) {
    return(x)
  }

  x_chr <- tolower(trimws(as.character(x)))
  result <- rep(NA, length(x_chr))
  result[!is.na(x_chr) & x_chr %in% c("true", "t", "1", "yes", "y")] <- TRUE
  result[!is.na(x_chr) & x_chr %in% c("false", "f", "0", "no", "n")] <- FALSE
  result
}

normalize_candidate_detail_cache <- function(cache) {
  if (is.null(cache)) {
    return(NULL)
  }

  if (!"dtxsid" %in% names(cache)) {
    cache$dtxsid <- rep(NA_character_, nrow(cache))
  }
  if (!"preferredName" %in% names(cache)) {
    cache$preferredName <- rep(NA_character_, nrow(cache))
  }
  if (!"casrn" %in% names(cache)) {
    cache$casrn <- rep(NA_character_, nrow(cache))
  }
  if (!"molecular_formula" %in% names(cache)) {
    cache$molecular_formula <- rep(NA_character_, nrow(cache))
  }
  if (!"molecular_weight" %in% names(cache)) {
    cache$molecular_weight <- rep(NA_real_, nrow(cache))
  }
  if (!"rank" %in% names(cache)) {
    cache$rank <- rep(NA_integer_, nrow(cache))
  }
  if (!"isMarkush" %in% names(cache)) {
    cache$isMarkush <- rep(NA, nrow(cache))
  }

  cache$dtxsid <- as.character(cache$dtxsid)
  cache$preferredName <- as.character(cache$preferredName)
  cache$casrn <- as.character(cache$casrn)
  cache$molecular_formula <- as.character(cache$molecular_formula)
  cache$molecular_weight <- suppressWarnings(as.numeric(cache$molecular_weight))
  cache$rank <- suppressWarnings(as.integer(cache$rank))
  for (field in structure_fields) {
    cache[[field]] <- as.character(cache[[field]] %||% rep(NA_character_, nrow(cache)))
  }
  cache$isMarkush <- normalize_markush_value(cache$isMarkush)
  cache
}

#' Fetch CompTox chemical details for DTXSIDs and return structured cache
#'
#' Calls CompTox chemical detail search to retrieve CASRN, molecular formula,
#' and molecular weight for each unique DTXSID.
#' Supports incremental caching: pass existing_cache to skip already-fetched DTXSIDs.
#' Uses the `chemicaldetailstandard` server-side projection by default to avoid
#' the 73-column `chemicaldetailall` response while retaining `isMarkush` for
#' review metadata.
#'
#' @param dtxsids Character vector of DTXSIDs to enrich
#' @param existing_cache Optional tibble from a previous enrich_candidates() call.
#'   DTXSIDs already present in the cache will not be re-fetched.
#' @param projection CompTox server-side projection to request. Defaults to
#'   `chemicaldetailstandard`, the narrowest tested projection that includes
#'   identifiers, preferred name, formula, mass, and `isMarkush`.
#' @return Named list with:
#'   - cache: normalized chemical details including `isMarkush`, `smiles`,
#'     `qsarReadySmiles` and `msReadySmiles` when supplied by CompTox
#'   - failed_dtxsids: character vector of DTXSIDs that could not be fetched
#' @export
enrich_candidates <- function(dtxsids, existing_cache = NULL, projection = "chemicaldetailstandard") {
  empty_cache <- empty_candidate_detail_cache()
  existing_cache <- normalize_candidate_detail_cache(existing_cache)

  # Handle empty input
  if (length(dtxsids) == 0) {
    return(list(cache = existing_cache %||% empty_cache, failed_dtxsids = character(0)))
  }

  unique_dtxsids <- unique(dtxsids[!is.na(dtxsids) & dtxsids != ""])

  if (length(unique_dtxsids) == 0) {
    return(list(cache = existing_cache %||% empty_cache, failed_dtxsids = character(0)))
  }

  # Incremental caching: filter out already-cached DTXSIDs
  dtxsids_to_fetch <- unique_dtxsids
  if (!is.null(existing_cache) && nrow(existing_cache) > 0) {
    already_cached <- existing_cache$dtxsid
    dtxsids_to_fetch <- setdiff(unique_dtxsids, already_cached)
  }

  # If all DTXSIDs are already cached, return immediately

  if (length(dtxsids_to_fetch) == 0) {
    message("[enrich] All DTXSIDs already cached - skipping API call")
    return(list(cache = existing_cache, failed_dtxsids = character(0)))
  }

  message(sprintf("[enrich] Fetching details for %d unique DTXSIDs...", length(dtxsids_to_fetch)))

  response <- enrichment_response(
    dtxsids_to_fetch,
    function(ids) ComptoxR::ct_chemical_detail_search_by_dtxsid_bulk(ids, projection = projection),
    paste0("detail-", projection)
  )
  raw <- response$rows
  if (inherits(raw, "error")) {
    combined <- existing_cache %||% empty_cache
    return(list(cache = combined, failed_dtxsids = dtxsids_to_fetch))
  }

  if (is.null(raw) || (is.data.frame(raw) && nrow(raw) == 0)) {
    message("[enrich] API returned no results")
    # All queried DTXSIDs are effectively missing
    missing_rows <- tibble::tibble(
      dtxsid = dtxsids_to_fetch,
      preferredName = NA_character_,
      casrn = NA_character_,
      molecular_formula = NA_character_,
      molecular_weight = NA_real_,
      rank = NA_integer_,
      isMarkush = NA
    )
    combined <- dplyr::bind_rows(existing_cache, empty_cache, missing_rows)
    return(list(cache = combined, failed_dtxsids = response$failed))
  }

  message(sprintf("[enrich] Got %d rows, %d columns: %s", nrow(raw), ncol(raw), paste(names(raw), collapse = ", ")))

  # Extract and rename columns from API response (camelCase)
  dtxsid_col <- grep("^dtxsid$", names(raw), ignore.case = TRUE, value = TRUE)
  preferred_col <- grep("^preferred.?name$", names(raw), ignore.case = TRUE, value = TRUE)
  casrn_col <- grep("^casrn$", names(raw), ignore.case = TRUE, value = TRUE)
  formula_col <- grep("^mol.?formula$", names(raw), ignore.case = TRUE, value = TRUE)
  mw_col <- grep("^molecular.?weight$", names(raw), ignore.case = TRUE, value = TRUE)
  if (length(mw_col) == 0) {
    mw_col <- grep("^monoisotopic.?mass$", names(raw), ignore.case = TRUE, value = TRUE)
  }
  rank_col <- grep("^rank$", names(raw), ignore.case = TRUE, value = TRUE)
  markush_col <- grep("^is.?markush$", names(raw), ignore.case = TRUE, value = TRUE)

  new_cache <- tibble::tibble(
    dtxsid = if (length(dtxsid_col) > 0) raw[[dtxsid_col[1]]] else NA_character_,
    preferredName = if (length(preferred_col) > 0) raw[[preferred_col[1]]] else NA_character_,
    casrn = if (length(casrn_col) > 0) raw[[casrn_col[1]]] else NA_character_,
    molecular_formula = if (length(formula_col) > 0) raw[[formula_col[1]]] else NA_character_,
    molecular_weight = if (length(mw_col) > 0) as.numeric(raw[[mw_col[1]]]) else NA_real_,
    rank = if (length(rank_col) > 0) as.integer(raw[[rank_col[1]]]) else NA_integer_,
    isMarkush = if (length(markush_col) > 0) normalize_markush_value(raw[[markush_col[1]]]) else NA
  )

  for (field in structure_fields) {
    new_cache[[field]] <- as.character(raw[[field]] %||% rep(NA_character_, nrow(raw)))
  }

  # Handle partial response: add NA rows for DTXSIDs not in API result
  returned_dtxsids <- new_cache$dtxsid[!is.na(new_cache$dtxsid)]
  missing_dtxsids <- setdiff(dtxsids_to_fetch, returned_dtxsids)
  if (length(missing_dtxsids) > 0) {
    missing_rows <- tibble::tibble(
      dtxsid = missing_dtxsids,
      preferredName = NA_character_,
      casrn = NA_character_,
      molecular_formula = NA_character_,
      molecular_weight = NA_real_,
      rank = NA_integer_,
      isMarkush = NA
    )
    new_cache <- dplyr::bind_rows(new_cache, missing_rows)
  }

  # Combine with existing cache
  combined <- dplyr::bind_rows(existing_cache, new_cache)

  message(sprintf("[enrich] Cache now has %d entries", nrow(combined)))

  list(
    cache = combined,
    failed_dtxsids = response$failed
  )
}

empty_related_parent_candidates <- function() {
  tibble::tibble(
    parent_dtxsid = character(0),
    relationship = character(0),
    support_n = integer(0),
    source_dtxsids = list(),
    preferredName = character(0),
    casrn = character(0),
    molecular_formula = character(0),
    molecular_weight = numeric(0),
    rank = integer(0),
    isMarkush = logical(0)
  )
}

standardize_related_response <- function(raw) {
  if (is.list(raw) && !is.data.frame(raw)) {
    raw <- dplyr::bind_rows(lapply(seq_along(raw), function(i) {
      item <- raw[[i]]
      if (is.null(item) || !is.data.frame(item) || nrow(item) == 0) {
        return(NULL)
      }
      if (!any(grepl("^query$|^source.?dtxsid$|^input$", names(item), ignore.case = TRUE))) {
        query_name <- names(raw)[i]
        item$query <- if (!is.null(query_name) && !is.na(query_name) && nzchar(query_name)) {
          query_name
        } else {
          NA_character_
        }
      }
      item
    }))
  }

  if (is.null(raw) || !is.data.frame(raw) || nrow(raw) == 0) {
    return(tibble::tibble(
      source_dtxsid = character(0),
      parent_dtxsid = character(0),
      relationship = character(0)
    ))
  }

  query_col <- grep("^query$|^source.?dtxsid$|^input$", names(raw), ignore.case = TRUE, value = TRUE)
  related_col <- grep("^child$|^dtxsid$|^related.?dtxsid$", names(raw), ignore.case = TRUE, value = TRUE)
  relationship_col <- grep("^relationship$", names(raw), ignore.case = TRUE, value = TRUE)

  if (length(query_col) == 0 || length(related_col) == 0 || length(relationship_col) == 0) {
    return(tibble::tibble(
      source_dtxsid = character(0),
      parent_dtxsid = character(0),
      relationship = character(0)
    ))
  }

  tibble::tibble(
    source_dtxsid = as.character(raw[[query_col[1]]]),
    parent_dtxsid = as.character(raw[[related_col[1]]]),
    relationship = as.character(raw[[relationship_col[1]]])
  )
}

rank_related_parent_candidates <- function(candidates) {
  if (is.null(candidates) || nrow(candidates) == 0) {
    return(empty_related_parent_candidates())
  }

  markush_rank <- ifelse(is.na(candidates$isMarkush), FALSE, candidates$isMarkush)
  rank_rank <- ifelse(is.na(candidates$rank), Inf, as.numeric(candidates$rank))
  candidates[order(!markush_rank, -candidates$support_n, rank_rank, candidates$parent_dtxsid), , drop = FALSE]
}

find_related_parent_candidates <- function(df, row_idx, dtxsid_cols, relationship = "predecessor: component") {
  empty_result <- empty_related_parent_candidates()

  row_idx <- suppressWarnings(as.integer(row_idx)[1])
  if (
    is.null(df) ||
      is.na(row_idx) ||
      row_idx < 1L ||
      row_idx > nrow(df) ||
      is.null(dtxsid_cols) ||
      length(dtxsid_cols) == 0
  ) {
    return(empty_result)
  }

  dtxsid_cols <- intersect(dtxsid_cols, names(df))
  if (length(dtxsid_cols) == 0) {
    return(empty_result)
  }

  candidate_dtxsids <- unique(vapply(
    dtxsid_cols,
    function(col) {
      value <- df[[col]][row_idx]
      if (length(value) != 1 || is.na(value)) {
        return(NA_character_)
      }
      trimws(as.character(value))
    },
    character(1)
  ))
  candidate_dtxsids <- candidate_dtxsids[!is.na(candidate_dtxsids) & nzchar(candidate_dtxsids)]

  if (length(candidate_dtxsids) < 2) {
    return(empty_result)
  }

  raw_related <- tryCatch(
    {
      require_online()
      suppressMessages(ComptoxR::ct_related(candidate_dtxsids))
    },
    error = function(e) {
      queue_retry("related", candidate_dtxsids)
      message(sprintf("[related] Related-substance lookup failed: %s", conditionMessage(e)))
      NULL
    }
  )

  related <- standardize_related_response(raw_related)
  if (nrow(related) == 0) {
    return(empty_result)
  }

  related <- related[
    related$relationship == relationship &
      !is.na(related$source_dtxsid) &
      related$source_dtxsid %in% candidate_dtxsids &
      !is.na(related$parent_dtxsid) &
      nzchar(related$parent_dtxsid),
    ,
    drop = FALSE
  ]
  if (nrow(related) == 0) {
    return(empty_result)
  }

  grouped <- split(related, related$parent_dtxsid)
  supported <- lapply(grouped, function(group) {
    source_dtxsids <- sort(unique(group$source_dtxsid[!is.na(group$source_dtxsid) & nzchar(group$source_dtxsid)]))
    if (length(source_dtxsids) < 2) {
      return(NULL)
    }

    tibble::tibble(
      parent_dtxsid = group$parent_dtxsid[1],
      relationship = relationship,
      support_n = length(source_dtxsids),
      source_dtxsids = list(source_dtxsids)
    )
  })
  supported <- Filter(Negate(is.null), supported)
  if (length(supported) == 0) {
    return(empty_result)
  }

  parent_candidates <- dplyr::bind_rows(supported)
  detail_result <- enrich_candidates(parent_candidates$parent_dtxsid)
  detail_cache <- normalize_candidate_detail_cache(detail_result$cache)

  if (is.null(detail_cache) || nrow(detail_cache) == 0) {
    detail_cache <- empty_candidate_detail_cache()
  }
  names(detail_cache)[names(detail_cache) == "dtxsid"] <- "parent_dtxsid"

  parent_candidates <- dplyr::left_join(
    parent_candidates,
    detail_cache[,
      c(
        "parent_dtxsid",
        "preferredName",
        "casrn",
        "molecular_formula",
        "molecular_weight",
        "rank",
        "isMarkush"
      ),
      drop = FALSE
    ],
    by = "parent_dtxsid"
  )

  missing_cols <- setdiff(names(empty_result), names(parent_candidates))
  for (col in missing_cols) {
    parent_candidates[[col]] <- empty_result[[col]][NA_integer_]
  }
  parent_candidates <- parent_candidates[, names(empty_result), drop = FALSE]
  rank_related_parent_candidates(parent_candidates)
}

# ============================================================================
# flatten_synonym_tiers
# ============================================================================

#' Flatten all synonym tiers from a single API response row into a pipe-joined string
#' @param row A single-row list/tibble from ct_chemical_synonym_search_by_dtxsid_bulk output
#' @return Character string of pipe-joined unique synonyms, or NA_character_ if none
#' @noRd
flatten_synonym_tiers <- function(row) {
  tier_cols <- c("valid", "good", "other", "deleted", "beilstein", "alternate", "pcCode")
  syns <- unlist(lapply(tier_cols, function(col) {
    vals <- row[[col]]
    # ComptoxR collapses each tier into one "; "-joined string
    if (!is.null(vals)) unlist(strsplit(as.character(unlist(vals)), "; ", fixed = TRUE)) else character(0)
  }))
  syns <- unique(syns[!is.na(syns) & nchar(syns) > 0])
  if (length(syns) == 0) NA_character_ else paste(syns, collapse = "|")
}

# ============================================================================
# enrich_synonyms
# ============================================================================

#' Fetch and cache CompTox synonym data for a set of DTXSIDs
#'
#' Extends the enrichment cache with a `synonyms` column containing pipe-joined
#' synonym strings from all CompTox synonym tiers. Follows the same incremental
#' caching pattern as \code{enrich_candidates()}: only fetches DTXSIDs not
#' already present in the cache with a \code{synonyms} column.
#'
#' @param dtxsids Character vector of DTXSIDs to enrich with synonyms
#' @param existing_cache Optional tibble from a previous enrichment call.
#'   If it already has a \code{synonyms} column, DTXSIDs already cached will
#'   not be re-fetched. If the \code{synonyms} column is absent, all DTXSIDs
#'   are treated as needing fetch.
#' @return Named list with:
#'   - cache: tibble with all original columns plus a \code{synonyms} column
#'     (pipe-joined string per DTXSID; NA_character_ if API returned no synonyms)
#'   - failed_dtxsids: character vector of DTXSIDs that could not be fetched
#' @export
enrich_synonyms <- function(dtxsids, existing_cache = NULL) {
  empty_cache <- tibble::tibble(
    dtxsid = character(0),
    synonyms = character(0)
  )

  # Handle empty input
  if (length(dtxsids) == 0) {
    if (!is.null(existing_cache)) {
      if (!"synonyms" %in% names(existing_cache)) {
        existing_cache$synonyms <- NA_character_
      }
      return(list(cache = existing_cache, failed_dtxsids = character(0)))
    }
    return(list(cache = empty_cache, failed_dtxsids = character(0)))
  }

  unique_dtxsids <- unique(dtxsids[!is.na(dtxsids) & dtxsids != ""])

  if (length(unique_dtxsids) == 0) {
    if (!is.null(existing_cache)) {
      if (!"synonyms" %in% names(existing_cache)) {
        existing_cache$synonyms <- NA_character_
      }
      return(list(cache = existing_cache, failed_dtxsids = character(0)))
    }
    return(list(cache = empty_cache, failed_dtxsids = character(0)))
  }

  # Incremental caching: skip DTXSIDs already cached with synonyms column
  dtxsids_to_fetch <- unique_dtxsids
  has_synonyms_col <- !is.null(existing_cache) &&
    nrow(existing_cache) > 0 &&
    "synonyms" %in% names(existing_cache)

  if (has_synonyms_col) {
    already_cached <- existing_cache$dtxsid
    dtxsids_to_fetch <- setdiff(unique_dtxsids, already_cached)
  }

  if (length(dtxsids_to_fetch) == 0) {
    message("[synonyms] All DTXSIDs already cached -- skipping API call")
    return(list(cache = existing_cache, failed_dtxsids = character(0)))
  }

  message(sprintf("[synonyms] Fetching synonyms for %d DTXSIDs...", length(dtxsids_to_fetch)))

  response <- enrichment_response(
    dtxsids_to_fetch,
    ComptoxR::ct_chemical_synonym_search_by_dtxsid_bulk,
    "synonyms"
  )
  raw <- response$rows
  if (inherits(raw, "error")) {
    combined <- existing_cache %||% empty_cache
    if (!"synonyms" %in% names(combined)) {
      combined$synonyms <- NA_character_
    }
    return(list(cache = combined, failed_dtxsids = dtxsids_to_fetch))
  }

  # Build synonym cache from API response
  if (is.null(raw) || (is.data.frame(raw) && nrow(raw) == 0)) {
    message("[synonyms] API returned no results")
    new_syn_cache <- tibble::tibble(
      dtxsid = dtxsids_to_fetch,
      synonyms = NA_character_
    )
  } else {
    message(sprintf("[synonyms] Got %d rows from synonym API", nrow(raw)))
    returned_dtxsids <- if ("dtxsid" %in% names(raw)) raw$dtxsid else character(0)

    # Flatten each row's tiers into a pipe-joined string
    syn_strings <- vapply(
      seq_len(nrow(raw)),
      function(i) {
        flatten_synonym_tiers(raw[i, , drop = FALSE])
      },
      character(1)
    )

    new_syn_cache <- tibble::tibble(
      dtxsid = returned_dtxsids,
      synonyms = syn_strings
    )

    # Add NA rows for DTXSIDs not in API response
    missing_dtxsids <- setdiff(dtxsids_to_fetch, returned_dtxsids)
    if (length(missing_dtxsids) > 0) {
      missing_rows <- tibble::tibble(
        dtxsid = missing_dtxsids,
        synonyms = NA_character_
      )
      new_syn_cache <- dplyr::bind_rows(new_syn_cache, missing_rows)
    }
  }

  # Merge new synonym data into existing cache
  if (!is.null(existing_cache) && nrow(existing_cache) > 0) {
    if (has_synonyms_col) {
      # Existing cache already has synonyms column: bind new rows
      combined <- dplyr::bind_rows(existing_cache, new_syn_cache)
    } else {
      # Existing cache lacks synonyms column: add it via left_join
      combined <- dplyr::left_join(existing_cache, new_syn_cache, by = "dtxsid")
    }
  } else {
    combined <- new_syn_cache
  }

  message(sprintf("[synonyms] Synonym cache now has %d entries", nrow(combined)))

  list(
    cache = combined,
    failed_dtxsids = response$failed
  )
}

# ============================================================================
# get_dedup_preview
# ============================================================================

#' Get deduplication preview counts before running full pipeline
#'
#' @param clean_data The cleaned data frame
#' @param column_tags Named list (col_name -> "Name"|"CASRN"|"Other")
#' @return List with n_names and n_cas
#' @export
get_dedup_preview <- function(clean_data, column_tags) {
  dedup_result <- curation_search_keys(clean_data, column_tags)

  list(
    n_names = length(dedup_result$unique_names),
    n_cas = length(dedup_result$unique_cas)
  )
}

# ============================================================================
# validate_manual_dtxsids
# ============================================================================

#' Validate manually-entered DTXSIDs via CompTox bulk API
#'
#' @param dtxsids Character vector of DTXSID strings (e.g., "DTXSID7020182")
#' @param batch_size Integer batch size for API calls (default 20)
#' @param delay_sec Numeric delay in seconds between batches (default 1)
#' @param lookup_fn Injectable authoritative equality lookup.
#' @return Tibble with searchValue, dtxsid, preferredName, rank, is_valid and
#'   validation_status. Unavailable, not_found, ambiguous and returned_id_mismatch
#'   remain distinct; only an exact unique requested/returned ID is valid.
#' @export
validate_manual_dtxsids <- function(
  dtxsids,
  batch_size = 20,
  delay_sec = 1,
  lookup_fn = ComptoxR::ct_chemical_search_equal_bulk
) {
  ids <- unique(as.character(dtxsids[!is.na(dtxsids) & nzchar(dtxsids)]))
  result <- tibble::tibble(
    searchValue = ids,
    dtxsid = rep(NA_character_, length(ids)),
    preferredName = rep(NA_character_, length(ids)),
    rank = rep(NA_integer_, length(ids)),
    is_valid = rep(FALSE, length(ids)),
    validation_status = rep("invalid_format", length(ids))
  )
  if (!length(ids)) {
    return(result)
  }
  if (length(batch_size) != 1L || is.na(batch_size) || batch_size < 1L) {
    stop("batch_size must be positive.")
  }
  eligible <- grep("^DTXSID[0-9]+$", ids)
  batches <- split(eligible, ceiling(seq_along(eligible) / batch_size))
  for (batch_idx in seq_along(batches)) {
    rows <- batches[[batch_idx]]
    raw <- tryCatch(
      {
        require_online()
        lookup_fn(ids[rows])
      },
      error = function(e) e
    )
    if (inherits(raw, "error") || is.null(raw) || !is.data.frame(raw)) {
      result$validation_status[rows] <- "unavailable"
    } else if (nrow(raw) == 0L) {
      result$validation_status[rows] <- "not_found"
    } else {
      column <- function(pattern) {
        found <- grep(pattern, names(raw), ignore.case = TRUE, value = TRUE)
        if (length(found) == 1L) found else NA_character_
      }
      search_col <- column("^search.?value$")
      id_col <- column("^dtxsid$")
      pref_col <- column("^preferred.?name$")
      rank_col <- column("^rank$")
      if (is.na(search_col) || is.na(id_col)) {
        result$validation_status[rows] <- "unavailable"
      } else {
        for (row in rows) {
          hits <- which(!is.na(raw[[search_col]]) & as.character(raw[[search_col]]) == ids[row])
          status <- if (!length(hits)) {
            "not_found"
          } else if (length(hits) != 1L) {
            "ambiguous"
          } else if (is.na(raw[[id_col]][hits]) || as.character(raw[[id_col]][hits]) != ids[row]) {
            "returned_id_mismatch"
          } else {
            "validated"
          }
          result$validation_status[row] <- status
          if (status == "validated") {
            result$dtxsid[row] <- ids[row]
            result$is_valid[row] <- TRUE
            if (!is.na(pref_col)) {
              result$preferredName[row] <- as.character(raw[[pref_col]][hits])
            }
            if (!is.na(rank_col)) result$rank[row] <- suppressWarnings(as.integer(raw[[rank_col]][hits]))
          }
        }
      }
    }
    if (batch_idx < length(batches) && delay_sec > 0) Sys.sleep(delay_sec)
  }
  result
}

# ============================================================================
# merge_retry_results
# ============================================================================

#' Merge retry curation results back into original resolution state
#'
#' @param original_state Original resolution_state data frame
#' @param retry_results Retry pipeline results data frame
#' @param selected_row_indices Integer vector of original row indices that were re-curated
#' @param tags_changed Logical indicating if column tags were changed (default FALSE)
#' @return Updated original_state data frame with retry results merged
#' @export
merge_retry_results <- function(original_state, retry_results, selected_row_indices, tags_changed = FALSE) {
  # Validate input
  if (nrow(retry_results) != length(selected_row_indices)) {
    stop(
      "Mismatch: retry_results has ",
      nrow(retry_results),
      " rows but selected_row_indices has ",
      length(selected_row_indices),
      " elements"
    )
  }

  # Initialize resolution state if needed
  original_state <- init_resolution_state(original_state)

  # Safety check: skip pinned rows
  pinned_mask <- original_state$.pinned[selected_row_indices]
  if (any(pinned_mask, na.rm = TRUE)) {
    pinned_indices <- selected_row_indices[pinned_mask]
    warning(sprintf(
      "Skipping %d pinned rows: %s",
      sum(pinned_mask, na.rm = TRUE),
      paste(pinned_indices, collapse = ", ")
    ))
    # Filter out pinned rows from both selected_row_indices and retry_results
    selected_row_indices <- selected_row_indices[!pinned_mask]
    retry_results <- retry_results[!pinned_mask, , drop = FALSE]
  }

  if (length(selected_row_indices) == 0) {
    message("No rows to merge after filtering pinned rows")
    return(original_state)
  }

  # If tags changed, add new columns from retry_results that don't exist in original_state
  if (tags_changed) {
    new_cols <- setdiff(names(retry_results), names(original_state))
    if (length(new_cols) > 0) {
      message(sprintf("Adding %d new columns from retry: %s", length(new_cols), paste(new_cols, collapse = ", ")))
      for (col in new_cols) {
        # Initialize with NA, matching the type from retry_results
        original_state[[col]] <- rep(NA, nrow(original_state))
        # Preserve column type
        if (is.numeric(retry_results[[col]])) {
          original_state[[col]] <- as.numeric(original_state[[col]])
        } else if (is.logical(retry_results[[col]])) {
          original_state[[col]] <- as.logical(original_state[[col]])
        } else {
          original_state[[col]] <- as.character(original_state[[col]])
        }
      }
    }
  }

  # Track original error status for unresolvable detection
  original_errors <- original_state$consensus_status[selected_row_indices] == "error"

  # Update consensus columns for selected rows
  consensus_cols <- c("consensus_dtxsid", "consensus_status", "consensus_source", "qc_tier")
  for (col in consensus_cols) {
    if (col %in% names(retry_results)) {
      original_state[[col]][selected_row_indices] <- retry_results[[col]]
    }
  }

  # Update per-column lookup columns (dtxsid_*, preferredName_*, rank_*, source_tier_*, tied_dtxsids_*)
  lookup_col_patterns <- c("^dtxsid_", "^preferredName_", "^rank_", "^source_tier_", "^tied_dtxsids_")
  for (pattern in lookup_col_patterns) {
    retry_cols <- grep(pattern, names(retry_results), value = TRUE)
    for (col in retry_cols) {
      if (col %in% names(original_state)) {
        original_state[[col]][selected_row_indices] <- retry_results[[col]]
      } else if (tags_changed) {
        # New column was already added above
        original_state[[col]][selected_row_indices] <- retry_results[[col]]
      }
    }
  }

  # Mark unresolvable: rows that were error before AND are still error after retry
  retry_errors <- original_state$consensus_status[selected_row_indices] == "error"
  unresolvable_mask <- original_errors & retry_errors
  if (any(unresolvable_mask, na.rm = TRUE)) {
    unresolvable_indices <- selected_row_indices[unresolvable_mask]
    original_state$consensus_status[unresolvable_indices] <- "unresolvable"
    message(sprintf(
      "Marked %d rows as unresolvable (error before and after retry)",
      sum(unresolvable_mask, na.rm = TRUE)
    ))
  }

  message(sprintf("Merged retry results for %d rows", length(selected_row_indices)))
  original_state
}
