# Rows the fallback lookups query: unresolved rows without a DTXSID. WQX rows are left out. Their
# names are vocabulary terms, often aggregates such as Alkalinity, so a name lookup returns a wrong
# single substance, and the candidate it adds changes reviewed evidence on every run (#203).
fallback_rows <- function(df) {
  ids <- df$consensus_dtxsid
  which(df$consensus_status %in% c("error", "unresolvable") & (is.na(ids) | !nzchar(trimws(ids))))
}

unresolved_name_queries <- function(df, name_cols, original_data = NULL) {
  name_cols <- intersect(name_cols, names(df))
  empty <- list(
    rows = integer(),
    names = character(),
    role = character(),
    source_column = character(),
    original_row_id = character()
  )
  if (!length(name_cols) || !nrow(df)) {
    return(empty)
  }
  unresolved <- fallback_rows(df)
  if (!length(unresolved)) {
    return(empty)
  }
  # Query the first Name column, as the source wrote it when that row is known.
  # A split multi-analyte part keeps its own name, never the unsplit parent.
  column <- name_cols[1]
  original <- as.character(df[[column]][unresolved])
  if (!is.null(original_data) && column %in% names(original_data) && "original_row_id" %in% names(df)) {
    input_rows <- if ("original_row_id" %in% names(original_data)) {
      match(df$original_row_id[unresolved], original_data$original_row_id)
    } else {
      suppressWarnings(as.integer(df$original_row_id[unresolved]))
    }
    valid <- !is.na(input_rows) & input_rows >= 1L & input_rows <= nrow(original_data)
    # Raw footnotes or enclosures can disguise an already identified disclosure.
    valid <- valid & (is_blank_text(original) | !is_disclosure_name(original))
    if ("multi_analyte_part_count" %in% names(df)) {
      valid <- valid & (is.na(df$multi_analyte_part_count[unresolved]) | df$multi_analyte_part_count[unresolved] <= 1L)
    }
    values <- as.character(original_data[[column]][input_rows[valid]])
    available <- !is.na(values) & nzchar(trimws(values))
    original[which(valid)[available]] <- values[available]
  }
  n <- length(unresolved)
  lineage <- rep(NA_character_, n)
  if ("original_row_id" %in% names(df)) {
    lineage <- as.character(df$original_row_id[unresolved])
  }
  list(
    rows = unresolved,
    names = searchable_name(trimws(original)),
    role = rep("original", n),
    source_column = rep(column, n),
    original_row_id = lineage
  )
}

fallback_join <- function(values) {
  values <- unique(values[!is.na(values) & nzchar(values)])
  if (length(values)) paste(values, collapse = "; ") else NA_character_
}

# Join once per distinct query, skipping the common no-hit case.
join_query_results <- function(results) {
  text <- rep(NA_character_, length(results))
  hits <- lengths(results) > 0L
  text[hits] <- vapply(results[hits], fallback_join, character(1))
  text
}

# One record per row. Keep the same JSON array and scalar/array conventions
# as multi-query rows, including empty candidate lists and null lineage.
single_query_details <- function(info, indices, keys, statuses, candidates, cids = NULL) {
  as_lists <- function(values) {
    items <- if (is.null(values)) vector("list", length(keys)) else unname(values[keys])
    items[lengths(items) == 0L] <- list(character())
    I(items)
  }
  records <- data.frame(
    query = info$names[indices],
    role = info$role[indices],
    source_column = info$source_column[indices],
    original_row_id = info$original_row_id[indices],
    status = unname(statuses[keys]),
    candidates = as_lists(candidates),
    cids = as_lists(cids),
    row.names = NULL
  )
  json <- jsonlite::toJSON(records, collapse = FALSE, auto_unbox = TRUE, na = "null", null = "null")
  paste0("[", json, "]")
}

fallback_query_details <- function(info, indices, statuses, candidates, fallback) {
  records <- lapply(indices, function(i) {
    list(
      query = info$names[i],
      role = info$role[i],
      source_column = info$source_column[i],
      original_row_id = info$original_row_id[i],
      status = unname(statuses[info$names[i]]),
      candidates = candidates[[info$names[i]]] %||% character(),
      cids = character()
    )
  })
  if (length(fallback) && any(info$names[indices] %in% names(fallback))) {
    records <- do.call(
      c,
      lapply(records, function(record) {
        hits <- fallback[[record$query]]
        extra <- lapply(names(hits), function(source) {
          record$status <- source
          record$candidates <- hits[[source]]
          record
        })
        c(if (!is.na(record$status)) list(record), extra)
      })
    )
  }
  as.character(jsonlite::toJSON(records, auto_unbox = TRUE, na = "null", null = "null"))
}

# The client can warn and return an empty table for HTTP or decoding failures.
# Only a genuine miss may become reusable negative evidence.
pubchem_response <- function(expr) {
  if (lookup_paused("pubchem")) {
    return(simpleError("PubChem unavailable"))
  }
  result <- tryCatch(
    withCallingHandlers(expr, warning = function(w) {
      if (!grepl("PUGREST[.]NotFound|No PubChem CIDs found", conditionMessage(w))) {
        stop(conditionMessage(w), call. = FALSE)
      }
      invokeRestart("muffleWarning")
    }),
    error = identity
  )
  # A rejected name or invalid CID must not stop the next independent query.
  unavailable <- inherits(result, "error") &&
    (inherits(result, "httr2_failure") ||
      grepl("HTTP (429|50[0234])|timed out|could not connect", conditionMessage(result), ignore.case = TRUE))
  service_response("pubchem", unavailable)
  result
}

pubchem_fields <- c(
  "pubchem_query",
  "pubchem_cid_candidates",
  "pubchem_dtxsid_candidates",
  "pubchem_lookup_status",
  "pubchem_query_details"
)

# Running PubChem last must not move its columns behind salt and resolver
# evidence in the exported workbook. Restore the same order for saved results.
pubchem_pass <- function(df, tags, original_data, desalt, evidence = NULL) {
  started <- proc.time()[["elapsed"]]
  if (is.null(evidence)) {
    df <- add_pubchem_candidates(df, names(tags)[tags == "Name"], original_data)
  } else {
    df[pubchem_fields] <- evidence
  }
  anchor <- if (desalt) "parent_name_candidate" else "resolver_dtxsid_candidate"
  fields <- setdiff(names(df), pubchem_fields)
  if (anchor %in% fields) {
    df <- df[append(fields, pubchem_fields, after = match(anchor, fields) - 1L)]
  }
  message(sprintf("[timing] PubChem %.2fs", proc.time()[["elapsed"]] - started))
  df
}

pubchem_name_search <- function(query, type) {
  if (!grepl("[/%#?]", query)) {
    return(ComptoxR::pubchem_search(query, type = type, cache = FALSE))
  }
  pubchem_form_search(query)
}

pubchem_form_search <- function(query) {
  # Reserved characters in a URL path can cause false or unstructured misses.
  # Send the original name in a form, sharing ComptoxR's endpoint and throttle.
  response <- httr2::request(ComptoxR::pubchem_server(url_only = TRUE)) |>
    httr2::req_url_path_append("compound/name/cids/JSON") |>
    httr2::req_body_form(name = query) |>
    httr2::req_timeout(30) |>
    httr2::req_throttle(capacity = 4L, fill_time_s = 1) |>
    httr2::req_retry(max_tries = 4L, is_transient = function(resp) {
      httr2::resp_status(resp) %in% c(429, 500, 503, 504)
    }) |>
    httr2::req_error(is_error = function(resp) httr2::resp_status(resp) >= 400L && httr2::resp_status(resp) != 404L) |>
    httr2::req_perform()
  body <- httr2::resp_body_json(response, simplifyVector = TRUE)
  if (identical(body$Fault$Code, "PUGREST.NotFound")) {
    return(tibble::tibble(cid = integer()))
  }
  ids <- body$IdentifierList$CID
  if (
    httr2::resp_status(response) != 200L ||
      !is.null(body$Fault) ||
      !length(ids) ||
      !is.integer(ids) ||
      anyNA(ids) ||
      any(ids <= 0L)
  ) {
    stop("Unexpected PubChem name response.")
  }
  tibble::tibble(cid = ids)
}

# PubChem is a source of review candidates, not a source of accepted DTXSIDs.
add_pubchem_candidates <- function(
  df,
  name_cols,
  original_data = NULL,
  search_fn = pubchem_name_search,
  synonyms_fn = pubchem_remote_synonyms,
  recorded = getOption("concert.pubchem_evidence")
) {
  df$pubchem_query <- NA_character_
  df$pubchem_cid_candidates <- NA_character_
  df$pubchem_dtxsid_candidates <- NA_character_
  df$pubchem_lookup_status <- NA_character_

  df$pubchem_query_details <- NA_character_
  info <- unresolved_name_queries(df, name_cols, original_data)
  keep <- !is.na(info$names) & nzchar(info$names)
  queries <- unique(info$names[keep])
  if (!length(queries)) {
    return(df)
  }
  statuses <- stats::setNames(rep("no_hit", length(queries)), queries)
  cid_results <- candidate_results <- stats::setNames(vector("list", length(queries)), queries)
  if (!is.null(recorded)) {
    cached <- sum(queries %in% names(recorded))
    message(sprintf("[pubchem] %d recorded queries reused, %d pending", cached, length(queries) - cached))
  }
  path <- if (is.null(recorded)) chemical_cache_path("pubchem", pubchem_snapshot())
  cached <- read_chemical_cache(path, queries, capture = FALSE)$rows
  if (NROW(cached)) {
    # Recheck only negatives that could have come from an unsafe URL path.
    legacy <- is.na(cached[["form_safe"]] %||% NA)
    stale <- legacy & cached$status == "no_hit" & grepl("[/%#?]", cached$.query)
    cached <- cached[!stale, , drop = FALSE]
    checkpoint_answers(basename(path), cached$.query, cached)
    statuses[cached$.query] <- cached$status
    cid_results[cached$.query] <- cached$cids
    candidate_results[cached$.query] <- cached$candidates
  }
  todo <- setdiff(queries, cached$.query)
  # A name lookup and a synonym lookup are separate requests. Preserve
  # even a multi-CID answer when only some of its synonyms have returned.
  names_saved <- if (is.null(recorded)) checkpoint_read("pubchem_names", todo)$rows
  if (NROW(names_saved)) {
    cid_results[names_saved$.query] <- names_saved$cids
    statuses[names_saved$.query[lengths(names_saved$cids) > 0L]] <- "hit"
    todo <- setdiff(todo, names_saved$.query)
  }
  if (is.null(recorded)) {
    message(sprintf("[pubchem] %d cached, %d to search", NROW(cached), length(todo)))
  }
  live <- is.null(recorded) && identical(search_fn, pubchem_name_search)
  local <- if (live) pubchem_local_search(todo)
  bulk <- if (live && !offline_search()) pubchem_online_batch(todo, local)
  ready <- c(unlist(local$answers, use.names = TRUE), bulk$answers)
  verify <- c(local$verify, bulk$verify)
  if (length(ready)) {
    found <- ready[nzchar(ready)]
    cid_results[names(found)] <- as.list(found)
    statuses[names(found)] <- "hit"
  }
  pending <- setdiff(todo, names(ready))
  chunks <- split(pending, ceiling(seq_along(pending) / checkpoint_batch_size(100L)))
  resolved <- c(names_saved$.query, names(ready))
  if (length(resolved)) {
    chunks <- c(list(resolved), chunks)
  }
  for (chunk in chunks) {
    for (query in setdiff(chunk, resolved)) {
      if (!is.null(recorded)) {
        evidence <- recorded[[query]]
        statuses[query] <- if (is.null(evidence)) "pending" else evidence$status
        cid_results[query] <- list(evidence$cids)
        candidate_results[query] <- list(evidence$candidates)
        next
      }
      if (offline_search()) {
        statuses[query] <- "error"
        next
      }
      hits <- if (query %in% verify) {
        pubchem_response(pubchem_form_search(query))
      } else {
        pubchem_response(search_fn(query, type = "name"))
      }
      if (inherits(hits, "error") || !"cid" %in% names(hits)) {
        statuses[query] <- "error"
        next
      }
      cids <- unique(as.character(hits$cid))
      cids <- cids[!is.na(cids) & nzchar(cids)]
      if (!length(cids)) {
        next
      }
      cid_results[[query]] <- cids
      statuses[query] <- "hit"
    }
    if (is.null(recorded)) {
      known <- chunk[statuses[chunk] %in% c("hit", "no_hit")]
      checkpoint_answers("pubchem_names", known, tibble::tibble(.query = known, cids = unname(cid_results[known])))
      hits <- chunk[statuses[chunk] == "hit"]
      enriched <- pubchem_links(cid_results[hits], synonyms_fn, !is.null(local))
      candidate_results[hits] <- enriched$links
      statuses[enriched$errors] <- "synonyms_error"
    }
    if (!is.null(path)) {
      answered <- chunk[statuses[chunk] %in% c("hit", "no_hit")]
      checkpoint_chemicals(
        path,
        answered,
        tibble::tibble(
          .query = answered,
          form_safe = TRUE,
          status = unname(statuses[answered]),
          cids = unname(cid_results[answered]),
          candidates = unname(candidate_results[answered])
        )
      )
    }
  }

  queue_retry("pubchem", queries[statuses %in% c("error", "synonyms_error", "pending")])
  # unresolved_name_queries supplies one original name per eligible row.
  rows <- info$rows[keep]
  keys <- match(info$names[keep], queries)
  df$pubchem_query[rows] <- queries[keys]
  df$pubchem_cid_candidates[rows] <- join_query_results(cid_results)[keys]
  df$pubchem_dtxsid_candidates[rows] <- join_query_results(candidate_results)[keys]
  df$pubchem_lookup_status[rows] <- statuses[keys]
  df$pubchem_query_details[rows] <- single_query_details(
    info,
    which(keep),
    keys,
    statuses,
    candidate_results,
    cid_results
  )

  df
}

# Parent names are search suggestions only; a parent DTXSID never identifies its salt.
add_salt_parent_candidates <- function(
  df,
  name_cols,
  original_data = NULL,
  search_fn = ComptoxR::ct_chemical_search_equal_bulk
) {
  df$parent_name_candidate <- NA_character_
  df$parent_dtxsid_candidates <- NA_character_
  df$parent_lookup_status <- NA_character_
  queries_info <- unresolved_name_queries(df, name_cols, original_data)
  rows <- queries_info$rows
  if (!length(rows)) {
    return(df)
  }

  # Whole terminal expressions only. Keep isotope labels, hydrates and any
  # remaining name components for review; prefix salts need manual handling.
  pattern <- paste0("(?i)\\s+(?:", SALT_SUFFIX, ")$")
  query <- queries_info$names
  eligible <- !is.na(query) & grepl(pattern, query, perl = TRUE)
  rows <- rows[eligible]
  if (!length(rows)) {
    return(df)
  }
  parent <- trimws(sub(pattern, "", query[eligible], perl = TRUE))
  valid <- nzchar(parent) & !grepl("(?i)(?:\\bcomplex|,\\s*basic)$", parent, perl = TRUE)
  rows <- rows[valid]
  parent <- parent[valid]
  if (!length(rows)) {
    return(df)
  }
  df$parent_name_candidate[rows] <- parent

  # Keep the raw exact-search rows, including rank and explicit misses, so
  # the same cache can serve a subsequent primary name search.
  fetch <- function(queries) {
    hits <- tryCatch(search_fn(queries), error = function(e) {
      message("[desalt] Parent search failed: ", conditionMessage(e))
      NULL
    })
    if (!is.data.frame(hits) || !nrow(hits)) {
      return(tibble::tibble())
    }
    value <- grep("^search.?value$", names(hits), ignore.case = TRUE)
    id <- grep("^dtxsid$", names(hits), ignore.case = TRUE)
    if (length(value) != 1L || length(id) != 1L) {
      return(tibble::tibble())
    }
    names(hits)[c(value, id)] <- c("searchValue", "dtxsid")
    echoed <- trimws(as.character(hits$searchValue))
    # Prefer the literal query. Fold only an unambiguous variant.
    folded <- tolower(queries)
    unique_case <- !duplicated(folded) & !duplicated(folded, fromLast = TRUE)
    i <- match(echoed, queries)
    other <- match(tolower(echoed), folded)
    use <- which(is.na(i) & unique_case[other])
    i[use] <- other[use]
    hits$searchValue <- queries[i]
    hits$dtxsid <- as.character(hits$dtxsid)
    valid <- is.na(hits$dtxsid) | grepl("^DTXSID[0-9]+$", hits$dtxsid)
    hits[!is.na(i) & valid, , drop = FALSE]
  }
  hits <- cached_lookup("search_equal_bulk", unique(parent), fetch, "desalt", require_echo = TRUE)
  ids <- as.character(hits[["dtxsid"]])
  ok <- grepl("^DTXSID[0-9]+$", ids)
  candidates <- vapply(split(ids[ok], hits[["searchValue"]][ok]), fallback_join, character(1))
  result <- unname(candidates[parent])
  df$parent_dtxsid_candidates[rows] <- result
  df$parent_lookup_status[rows] <- ifelse(
    !is.na(result),
    "candidate",
    ifelse(parent %in% hits[["searchValue"]], "no_hit", "error")
  )
  df
}

# ---- Structure-based parents --------------------------

DESALT_WORKFLOWS <- c("qsar-ready", "ms-ready")

# Three disjoint probes leave at least one successful sibling with two
# bad inputs. After a wholly failed batch, try the next batch intact only.
chunked_lookup <- function(items, lookup_fn, batch_size = 1000L) {
  if (length(items) && lookup_paused("chemi")) {
    return(list(results = list(), failed = items, failure = if (offline_search()) "offline" else "Chemi unavailable"))
  }
  attempt <- function(chunk) tryCatch(lookup_fn(chunk), error = identity)
  rejected <- function(e) {
    inherits(e, "error") && grepl("(HTTP|status) (400|413|422|500)\\b", conditionMessage(e))
  }
  collect <- function(chunk, response) {
    if (!inherits(response, "error")) {
      return(list(results = list(response), failed = character(), failure = NULL))
    }
    if (length(chunk) > 1L && rejected(response) && !consecutive) {
      probes <- unname(split(chunk, ceiling(seq_along(chunk) * 3 / length(chunk))))
      replies <- lapply(probes, attempt)
      if (!all(vapply(replies, inherits, logical(1), "error"))) {
        parts <- Map(collect, probes, replies)
        return(list(
          results = do.call(c, lapply(parts, `[[`, "results")),
          failed = unlist(lapply(parts, `[[`, "failed"), use.names = FALSE),
          failure = unlist(lapply(parts, `[[`, "failure"), use.names = FALSE)[1]
        ))
      }
    }
    list(results = list(), failed = chunk, failure = conditionMessage(response))
  }

  chunks <- split(items, ceiling(seq_along(items) / batch_size))
  results <- failures <- vector("list", length(chunks))
  failure <- NULL
  consecutive <- 0L
  for (i in seq_along(chunks)) {
    chunk <- chunks[[i]]
    response <- attempt(chunk)
    if (inherits(response, "error") && (length(chunk) == 1L || !rejected(response))) {
      Sys.sleep(1)
      response <- attempt(chunk)
    }
    part <- collect(chunk, response)
    results[[i]] <- part$results
    failures[[i]] <- part$failed
    failure <- failure %||% part$failure
    consecutive <- if (length(part$results)) 0L else consecutive + 1L
    service_response("chemi", !length(part$results) && !rejected(response))
    if (consecutive == 2L && i < length(chunks)) {
      message("[resolver] Two consecutive batches failed. Deferring remaining batches to the next run.")
      rest <- seq.int(i + 1L, length(chunks))
      failures[rest] <- chunks[rest]
      break
    }
  }
  list(
    results = do.call(c, results) %||% list(),
    failed = as.character(unlist(failures, use.names = FALSE)),
    failure = failure
  )
}

# Keep omitted IDs out of the shared cache. Only an explicit response
# can confirm a missing structure.
desalt_lookup_structures <- function(dtxsids) {
  res <- suppressWarnings(suppressMessages(ComptoxR::chemi_resolver_lookup_bulk(dtxsids, tidy = FALSE)))
  smiles <- name <- casrn <- rep(NA_character_, length(dtxsids))
  answered <- logical(length(dtxsids))
  for (x in res) {
    unresolved <- identical(x$result, "NOT_RESOLVED")
    if (!unresolved && !is.null(x$result) && !x$result %in% c("FOUND", "DUPLICATE")) {
      next
    }
    id <- if (unresolved) x$query else x$chemical$sid
    i <- match(id %||% NA_character_, dtxsids)
    if (is.na(i)) {
      next
    }
    answered[i] <- TRUE
    if (unresolved) {
      next
    }
    smiles[i] <- x$chemical$smiles %||% NA_character_
    name[i] <- x$chemical$name %||% NA_character_
    casrn[i] <- x$chemical$casrn %||% NA_character_
  }
  tibble::tibble(dtxsid = dtxsids, smiles = smiles, name = name, casrn = casrn)[answered, ]
}

desalt_standardize <- function(smiles, workflow) {
  suppressWarnings(suppressMessages(ComptoxR::chemi_stdizer(workflow = workflow, smiles = smiles)))
}

empty_parent_cache <- function() {
  tibble::tibble(
    dtxsid = character(),
    workflow = character(),
    parent_dtxsid = character(),
    parent_name = character(),
    parent_casrn = character(),
    parent_status = character()
  )
}

# One cache row per DTXSID and workflow. Statuses: self (single unlabelled
# component, or unchanged by the workflow), parent, isotope_parent, stereo_lost
# (may combine with isotope_parent), mixture, no_parent, not_registered,
# markush (CXSMILES with variable attachment, e.g. Xylenes; not standardized),
# no_structure, error.
structure_parent_rows <- function(todo, structures, stdize_fn, batch_fn = chemi_standardizations) {
  i <- match(todo$dtxsid, structures$dtxsid)
  field <- function(col) as.character(structures[[col]])[i]
  smiles <- field("smiles")
  status <- rep("self", nrow(todo))
  status[grepl("*", smiles, fixed = TRUE)] <- "markush"
  status[is.na(smiles) | !nzchar(smiles)] <- "no_structure"
  status[is.na(i)] <- "error"
  self <- status == "self"
  rows <- tibble::tibble(
    dtxsid = todo$dtxsid,
    workflow = todo$workflow,
    parent_dtxsid = ifelse(self, todo$dtxsid, NA_character_),
    parent_name = ifelse(self, field("name"), NA_character_),
    parent_casrn = ifelse(self, field("casrn"), NA_character_),
    parent_status = status
  )
  labelled <- grepl("\\[[0-9]+[A-Z]", smiles)
  idx <- which(self & (grepl(".", smiles, fixed = TRUE) | labelled))
  if (!length(idx)) {
    return(rows)
  }

  # Reuse only the transformation. A returned ID can be self for one
  # source and a parent for another with the same SMILES.
  keys <- paste(todo$workflow[idx], smiles[idx])
  unique_idx <- idx[!duplicated(keys)]
  replies <- if (
    identical(stdize_fn, desalt_standardize) &&
      (length(unique_idx) >= 16L || !identical(batch_fn, chemi_standardizations))
  ) {
    batch_fn(smiles[unique_idx], todo$workflow[unique_idx])
  } else {
    lapply(unique_idx, function(k) tryCatch(stdize_fn(smiles[k], todo$workflow[k]), error = identity))
  }
  answers <- replies[match(keys, unique(keys))]
  rows[idx, ] <- dplyr::bind_rows(Map(
    function(k, res) {
      standardized_parent(rows[k, ], smiles[k], labelled[k], res)
    },
    idx,
    answers
  ))
  rows
}

standardized_parent <- function(source, smiles, labelled, res) {
  row <- function(status, parent = NA_character_, name = NA_character_, casrn = NA_character_) {
    tibble::tibble(
      dtxsid = source$dtxsid,
      workflow = source$workflow,
      parent_dtxsid = parent,
      parent_name = name,
      parent_casrn = casrn,
      parent_status = status
    )
  }
  if (inherits(res, "error")) {
    return(row("error"))
  }
  if (!length(res)) {
    return(row("no_parent"))
  }
  field <- function(f) vapply(res, function(x) x[[f]] %||% NA_character_, character(1))
  keep <- !duplicated(field("sid"))
  ids <- field("sid")[keep]
  names <- field("name")[keep]
  cas <- field("casrn")[keep]
  if (length(ids) > 1) {
    join <- function(x) paste(ifelse(is.na(x), "?", x), collapse = "; ")
    return(row("mixture", join(ids), join(names), join(cas)))
  }
  if (is.na(ids)) {
    return(row("not_registered"))
  }
  if (ids == source$dtxsid) {
    return(source)
  }
  out_smiles <- res[[1]]$smiles %||% ""
  stereo <- "[@/\\\\]"
  flags <- c(
    if (labelled && !grepl("\\[[0-9]+[A-Z]", out_smiles)) "isotope_parent",
    if (grepl(stereo, smiles) && !grepl(stereo, out_smiles)) "stereo_lost"
  )
  row(if (length(flags)) paste(flags, collapse = "; ") else "parent", ids, names, cas)
}

#' Add structure-based parent DTXSIDs for resolved rows
#'
#' Matches simple salts to original structures in CICHEM and DSSTox, using
#' Chemi for ambiguous, complex or unmatched structures. Writes
#' `parent_dtxsid_<workflow>`, `parent_name_<workflow>`,
#' `parent_casrn_<workflow>`, and `parent_status_<workflow>` columns per
#' workflow. `consensus_dtxsid` is never changed. Results are cached per
#' DTXSID and workflow. The run's saved parents take precedence over shared
#' results for the same Chemi endpoint. Omitted IDs and failed lookups are
#' retried on the next call. Explicit no-structure responses stay cached.
#'
#' @param df Resolution state with `consensus_dtxsid`.
#' @param cache Parent cache from a previous call, or NULL.
#' @param workflows One or both of "qsar-ready" and "ms-ready".
#' @param lookup_fn,stdize_fn Injectable DTXSID structure lookup and standardizer calls.
#' @param batch_fn Standardizer for large batches of distinct structure and workflow pairs.
#' @param refresh_cache Bypass shared parent results for this search.
#' @param enrichment_cache Optional candidate details with original and standardized SMILES.
#' @return List with `data` and `cache`.
#' @keywords internal
add_structure_parents <- function(
  df,
  cache = NULL,
  workflows = DESALT_WORKFLOWS,
  lookup_fn = desalt_lookup_structures,
  stdize_fn = desalt_standardize,
  refresh_cache = FALSE,
  enrichment_cache = NULL,
  batch_fn = chemi_standardizations
) {
  workflows <- match.arg(workflows, DESALT_WORKFLOWS, several.ok = TRUE)
  cache <- cache %||% empty_parent_cache()
  if (!"consensus_dtxsid" %in% names(df)) {
    return(list(data = df, cache = cache))
  }

  # Older run snapshots used no_structure for omitted IDs as well as
  # confirmed misses. Shared entries have always required a response.
  if (!isTRUE(attr(cache, "confirmed_no_structure"))) {
    cache <- cache[cache$parent_status != "no_structure", ]
  }

  ids <- unique(df$consensus_dtxsid[grepl("^DTXSID[0-9]+$", df$consensus_dtxsid)])
  requested <- tidyr::expand_grid(dtxsid = ids, workflow = unique(workflows))
  keys <- paste(requested$dtxsid, requested$workflow)
  local_keys <- paste(cache$dtxsid, cache$workflow)
  pending <- !keys %in% local_keys[cache$parent_status != "error"]
  path <- chemical_cache_path("structure_parents")
  shared <- read_chemical_cache(path, keys[pending], refresh = refresh_cache)$rows
  if (NROW(shared)) {
    pending <- pending & !keys %in% shared$.query
    cache <- rbind(cache[!local_keys %in% shared$.query, ], shared[names(cache)])
  }
  # Local matches belong to this run, never to the shared Chemi endpoint.
  if (any(pending)) {
    if (!isTRUE(refresh_cache)) {
      needed <- setdiff(unique(requested$dtxsid[pending]), enrichment_cache$dtxsid)
      shared_details <- read_chemical_cache(chemical_cache_path("enrichment"), needed)$rows
      if (NROW(shared_details)) {
        enrichment_cache <- dplyr::bind_rows(enrichment_cache, shared_details)
      }
    }
    matched <- local_structure_parents(requested[pending, ], enrichment_cache)
    if (NROW(matched)) {
      resolved <- paste(matched$dtxsid, matched$workflow)
      pending <- pending & !keys %in% resolved
      cache <- rbind(cache[!paste(cache$dtxsid, cache$workflow) %in% resolved, ], matched)
    }
  }
  todo <- requested[pending, ]
  missing <- unique(todo$dtxsid)
  if (length(missing)) {
    saved <- checkpoint_read("structure_input", missing)
    looked <- chunked_lookup(
      setdiff(missing, saved$queried),
      function(chunk) {
        found <- lookup_fn(chunk)
        if (NROW(found)) {
          confirmed <- intersect(chunk, found$dtxsid)
          checkpoint_answers("structure_input", confirmed, cbind(.query = found$dtxsid, found))
        }
        found
      },
      batch_size = checkpoint_batch_size(1000L)
    )
    if (length(looked$failed)) {
      message(sprintf(
        "[desalt] Structure lookup failed for %d of %d DTXSIDs: %s",
        length(looked$failed),
        length(missing),
        looked$failure
      ))
    }
    structures <- do.call(rbind, looked$results)
    if (NROW(saved$rows)) {
      structures <- dplyr::bind_rows(saved$rows, structures)
    }
    fresh <- structure_parent_rows(todo, structures, stdize_fn, batch_fn)
    confirmed <- fresh$parent_status != "error"
    queue_retry("structure_parent", keys[pending][!confirmed])
    successful <- fresh[confirmed, ]
    successful$.query <- keys[pending][confirmed]
    checkpoint_chemicals(path, successful$.query, successful)
    stale <- paste(cache$dtxsid, cache$workflow) %in% keys[pending]
    cache <- rbind(cache[!stale, ], fresh)
  }

  attr(cache, "confirmed_no_structure") <- TRUE
  list(data = attach_structure_parents(df, cache, workflows), cache = cache)
}

attach_structure_parents <- function(df, cache, workflows) {
  for (wf in workflows) {
    suffix <- gsub("-", "_", wf)
    hit <- cache[cache$workflow == wf, ]
    i <- match(df$consensus_dtxsid, hit$dtxsid)
    for (col in c("parent_dtxsid", "parent_name", "parent_casrn", "parent_status")) {
      df[[paste0(col, "_", suffix)]] <- hit[[col]][i]
    }
  }
  df
}

# Rows whose structure parent is "error" in any workflow (lookup or standardizer failure).
structure_parent_error_rows <- function(df) {
  cols <- grep("^parent_status_", names(df), value = TRUE)
  if (!length(cols)) {
    return(0L)
  }
  sum(Reduce(`|`, lapply(cols, function(col) df[[col]] %in% "error")))
}

# Only read these columns from a previous pipeline result, never from source
# data. The detail records attribute each candidate to its exact query.
saved_resolver_fallback <- function(df) {
  rows <- grep("dsstox_public|ctx_public", df$resolver_lookup_status)
  if (!length(rows)) {
    return(NULL)
  }
  # One query can carry a very large tie set repeated across source rows.
  single <- !grepl("; ", df$resolver_query[rows], fixed = TRUE)
  rows <- c(rows[single][!duplicated(df$resolver_query[rows[single]])], rows[!single])
  records <- lapply(rows, function(i) {
    ids <- strsplit(df$resolver_dtxsid_candidate[i], "; ", fixed = TRUE)[[1]]
    labels <- strsplit(df$resolver_name[i], "; ", fixed = TRUE)[[1]]
    details <- jsonlite::parse_json(df$resolver_query_details[i], simplifyVector = FALSE)
    lapply(details, function(detail) {
      if (!detail$status %in% c("dsstox_public", "ctx_public")) {
        return(NULL)
      }
      sid <- unlist(detail$candidates, use.names = FALSE)
      if (!length(sid)) {
        return(NULL)
      }
      # Names can themselves contain "; ". Keep an ambiguous label list
      # intact for its query without guessing which label belongs to each ID.
      names_by_id <- group_names <- rep(NA_character_, length(sid))
      if (length(ids) == length(labels)) {
        names_by_id <- labels[match(sid, ids)]
      } else if (identical(ids, sid)) {
        group_names[1] <- df$resolver_name[i]
      }
      list(
        query = rep(detail$query, length(sid)),
        sid = sid,
        name = names_by_id,
        group_names = group_names,
        status = rep(detail$status, length(sid))
      )
    })
  })
  records <- Filter(Negate(is.null), do.call(c, records))
  if (!length(records)) {
    return(NULL)
  }
  columns <- names(records[[1]])
  values <- lapply(columns, function(col) unlist(lapply(records, "[[", col), use.names = FALSE))
  as.data.frame(stats::setNames(values, columns))
}

# The chemi resolver reaches DSSTox records the public CTX API lacks (e.g.
# Prochloraz-d4, DTXSID801539501), so hits are review candidates only and
# carry whether the DTXSIDs are in the public DSSTox build (public, not_public,
# some_public when a query has several hits, unverified, no_hit, error). structure_match is added
# when a candidate came from the name parsed into a structure and matched by InChIKey.
# Queries in a resolver batch that failed are looked up in the local DSSTox build when it is
# installed (dsstox_public marks the candidates it found), and the ones it does not hold are asked
# of the public CTX search, one exact-match GET each: ctx_public marks the candidates it found and
# ctx_no_hit a query it answered without one. Only the queries no source answered are left as error.
# The local build has no synonym quality, so it can list more equally placed candidates than CTX
# would; none is ever chosen here.
add_resolver_candidates <- function(
  df,
  name_cols,
  original_data = NULL,
  lookup_fn = ComptoxR::chemi_resolver_lookup_bulk,
  public_fn = dsstox_public_ids,
  cas_cols = character(),
  ctx_fn = ComptoxR::ct_chemical_search_equal,
  local_fn = dsstox_name_hits,
  retry = FALSE
) {
  query_text <- candidate_text <- name_text <- status_text <- detail_text <- rep(NA_character_, nrow(df))
  finish <- function() {
    df$resolver_dtxsid_candidate <- candidate_text
    df$resolver_name <- name_text
    df$resolver_lookup_status <- status_text
    df$resolver_query <- query_text
    df$resolver_query_details <- detail_text
    df
  }
  info <- unresolved_name_queries(df, name_cols, original_data)
  unresolved <- fallback_rows(df)
  for (column in intersect(cas_cols, names(df))) {
    query <- trimws(as.character(df[[column]][unresolved]))
    # Only complete, checksum-valid CAS RNs; never rescue digits from structures or mixtures.
    valid <- !is.na(query) & grepl("^[1-9][0-9]{1,6}-[0-9]{2}-[0-9]$", query)
    valid[valid] <- is_cas(query[valid]) %in% TRUE
    rows <- unresolved[valid]
    info$rows <- c(info$rows, rows)
    info$names <- c(info$names, query[valid])
    info$role <- c(info$role, rep("source_cas", length(rows)))
    info$source_column <- c(info$source_column, rep(column, length(rows)))
    lineage <- if ("original_row_id" %in% names(df)) {
      as.character(df$original_row_id[rows])
    } else {
      rep(NA_character_, length(rows))
    }
    info$original_row_id <- c(info$original_row_id, lineage)
  }
  # Chemi interprets a zero placeholder as PubChem CID 0 and rejects the entire request.
  keep <- !is.na(info$names) & nzchar(info$names) & !grepl("^0+$", info$names)
  queries <- unique(info$names[keep])
  if (!length(queries)) {
    return(finish())
  }
  path <- chemical_cache_path("resolver")
  cached <- read_chemical_cache(path, queries)
  looked <- chunked_lookup(setdiff(queries, cached$queried), function(chunk) {
    response <- lookup_fn(chunk, tidy = FALSE)
    keys <- vapply(response, function(h) as.character(h$query %||% NA_character_), character(1))
    valid <- vapply(
      response,
      function(h) isTRUE(h$result %in% c("FOUND", "DUPLICATE", "NOT_RESOLVED", "CONVERTED")),
      logical(1)
    )
    answered <- setdiff(intersect(chunk, keys), keys[!valid])
    checkpoint_chemicals(path, answered, tibble::tibble(.query = keys, response = response))
    response
  })
  hits <- c(list(), cached$rows$response, do.call(c, looked$results))
  failed_queries <- looked$failed
  failure <- looked$failure
  local_answered <- ctx_answered <- character()
  local_rows <- ctx_rows <- NULL
  if (length(failed_queries)) {
    queue_retry("resolver_service", failed_queries)
    record_search_failure("resolver_service", length(failed_queries), failure)
    message(sprintf(
      "[resolver] Lookup failed for %d of %d queries: %s",
      length(failed_queries),
      length(queries),
      failure
    ))
    local_rows <- tryCatch(local_fn(failed_queries), error = function(e) {
      message("[resolver] Local DSSTox not used: ", conditionMessage(e))
      NULL
    })
    if (!is.null(local_rows)) {
      local_answered <- intersect(failed_queries, local_rows$searchValue)
      message(sprintf(
        "[resolver] Local DSSTox answered %d of the %d failed queries",
        length(local_answered),
        length(failed_queries)
      ))
    }
    # A local miss is not an answer: the build lacks names the CTX search knows.
    left <- setdiff(failed_queries, local_answered)
    # The GET endpoint answers 404 for any name holding "/", so those stay failed.
    askable <- left[!grepl("/", left, fixed = TRUE)]
    ctx_failed <- character()
    fetch <- function(asked) {
      out <- search_equal_each(asked, ctx_fn)
      ctx_failed <<- union(setdiff(ctx_failed, asked), attr(out, "failed"))
      out
    }
    # The store is shared with the tie check: same request, same rows.
    if (length(askable)) {
      ctx_rows <- tryCatch(
        suppressWarnings(cached_lookup("search_equal_by_query", askable, fetch, "resolver_ctx")),
        error = function(e) {
          message("[resolver] CTX fallback failed: ", conditionMessage(e))
          NULL
        }
      )
    }
    if (!is.null(ctx_rows)) {
      ctx_answered <- setdiff(askable, union(ctx_failed, attr(ctx_rows, "failed")))
      message(sprintf(
        "[resolver] CTX answered %d of the %d failed queries left",
        length(ctx_answered),
        length(left)
      ))
    }
  }
  statuses <- stats::setNames(rep("no_hit", length(queries)), queries)
  candidate_results <- name_results <- stats::setNames(vector("list", length(queries)), queries)
  public <- character()
  # Identifier matches, plus InChIKey matches: the resolver parses a systematic name into a
  # structure and finds its record by InChIKey (#206). A formula or abbreviation parses too
  # (PP -> Diphosphane), so an InChIKey hit counts only for a query with a run of four lowercase
  # letters, and is marked structure_match for review. DUPLICATE still carries an attributed candidate.
  by_structure <- function(h) isTRUE(h$resolvedBy %in% "InChIKey") && grepl("[a-z]{4,}", as.character(h$query))
  ok <- Filter(
    function(h) {
      isTRUE(h$result %in% c("FOUND", "DUPLICATE")) &&
        !is.null(h$chemical$sid) &&
        (isTRUE(h$resolvedBy %in% c("Name", "CAS", "DTXSID")) || by_structure(h))
    },
    hits
  )
  hit <- tibble::tibble(
    query = vapply(ok, function(h) as.character(h$query), character(1)),
    sid = vapply(ok, function(h) as.character(h$chemical$sid), character(1)),
    name = vapply(ok, function(h) as.character(h$chemical$name %||% NA_character_), character(1))
  )
  structure_queries <- unique(hit$query[vapply(ok, by_structure, logical(1))])
  hit <- hit[!duplicated(hit[c("query", "sid")]), ]
  if (nrow(hit)) {
    public <- tryCatch(public_fn(unique(hit$sid)), error = function(e) {
      message("[resolver] Hits left unverified: ", conditionMessage(e))
      e
    })
  }
  response_errors <- vapply(hits, function(h) isTRUE(h$result %in% c("ERROR", "FAILED")), logical(1))
  errors <- vapply(hits[response_errors], function(h) as.character(h$query %||% NA_character_), character(1))
  statuses[intersect(errors, queries)] <- "error"
  grouped <- split(seq_len(nrow(hit)), hit$query)
  for (query in intersect(queries, names(grouped))) {
    selected <- hit[grouped[[query]], ]
    failed <- query %in% errors
    if (nrow(selected)) {
      candidate_results[[query]] <- selected$sid
      name_results[[query]] <- selected$name
      statuses[query] <- if (inherits(public, "error")) {
        "unverified"
      } else {
        n <- sum(selected$sid %in% public)
        if (n == nrow(selected)) {
          "public"
        } else if (n == 0L) {
          "not_public"
        } else {
          "some_public"
        }
      }
      if (query %in% structure_queries) {
        statuses[query] <- paste(statuses[query], "structure_match", sep = "; ")
      }
      if (failed) statuses[query] <- paste(statuses[query], "error", sep = "; ")
    } else if (failed) {
      statuses[query] <- "error"
    }
  }
  statuses[failed_queries] <- "error"
  # Every hit at the best rank: both sources return ties, and none is chosen here.
  queue_retry("resolver", queries[grepl("error|unverified", statuses) & !queries %in% c(local_answered, ctx_answered)])
  best_hits <- function(rows, answered, status) {
    # A CTX answer made only of misses has no rows and no columns.
    if (!NROW(rows)) {
      return(data.frame(query = character(), sid = character(), name = character(), status = character()))
    }
    rows <- rows[rows$searchValue %in% answered & !is.na(rows$dtxsid) & !is.na(rows$rank), ]
    rows <- rows[rows$rank == stats::ave(rows$rank, rows$searchValue, FUN = min), ]
    rows <- rows[!duplicated(rows[c("searchValue", "dtxsid")]), ]
    data.frame(query = rows$searchValue, sid = rows$dtxsid, name = rows$preferredName, status = rep(status, nrow(rows)))
  }
  best <- rbind(
    best_hits(local_rows, local_answered, "dsstox_public"),
    best_hits(ctx_rows, ctx_answered, "ctx_public")
  )
  # Keep fallback evidence separate from Chemi answers. A stored fallback
  # never suppresses a retry, and no row identifiers enter the shared store.
  fallback_path <- chemical_cache_path("resolver_fallback", c(path, chemical_cache_path("search_equal_by_query")))
  saved <- read_chemical_cache(fallback_path, queries)$rows
  # Older local matches for Na could include every missing IUPAC name.
  # Keep CTX and unrelated fallback evidence from the same cache.
  if (NROW(saved)) {
    folded <- saved$status == "dsstox_public" & toupper(saved$query) == "NA"
    exact <- identity_col(saved, "exact_case", FALSE) %in% TRUE
    saved <- saved[!folded | exact, , drop = FALSE]
  }
  if (retry) {
    best <- dplyr::bind_rows(best, saved_resolver_fallback(df))
  }
  updated <- intersect(queries, best$query)
  best <- dplyr::bind_rows(best, saved)
  best <- best[best$query %in% queries & !duplicated(best[c("query", "sid", "status")]), ]
  if (length(updated)) {
    best$.query <- best$query
    best$exact_case <- best$status == "dsstox_public" & toupper(best$query) == "NA"
    checkpoint_chemicals(fallback_path, updated, best)
  }
  statuses[ctx_answered] <- "ctx_no_hit"
  chemi_candidates <- candidate_results
  fallback <- split(best, best$query)
  for (q in names(fallback)) {
    hits <- fallback[[q]]
    candidate_results[[q]] <- unique(c(candidate_results[[q]], hits$sid))
    name_results[[q]] <- unique(c(name_results[[q]], hits$name, hits$group_names))
  }
  # Keep a distinct detail record for each source, even for identical IDs.
  extra <- lapply(fallback, function(hits) split(hits$sid, hits$status))
  statuses[intersect(failed_queries, names(fallback))] <- NA_character_
  # Only rows with multiple queries or additional sources need to merge evidence.
  indices <- which(keep)
  targets <- info$rows[indices]
  merge <- duplicated(targets) | duplicated(targets, fromLast = TRUE) | info$names[indices] %in% names(extra)
  single <- indices[!merge]
  if (length(single)) {
    rows <- info$rows[single]
    keys <- match(info$names[single], queries)
    query_text[rows] <- queries[keys]
    candidate_text[rows] <- join_query_results(candidate_results)[keys]
    name_text[rows] <- join_query_results(name_results)[keys]
    status_text[rows] <- statuses[keys]
    detail_text[rows] <- single_query_details(info, single, keys, statuses, chemi_candidates)
  }
  row_groups <- split(indices[merge], targets[merge])
  for (indices in row_groups) {
    row <- info$rows[indices[1]]
    query <- unique(info$names[indices])
    candidates <- unique(unlist(candidate_results[query], use.names = FALSE))
    query_text[row] <- fallback_join(query)
    candidate_text[row] <- fallback_join(candidates)
    name_text[row] <- fallback_join(unlist(name_results[query], use.names = FALSE))
    status <- unique(unname(statuses[query]))
    if (length(candidates)) {
      # Local DSSTox and CTX candidates are public by construction and keep their own status.
      checked <- unique(unlist(chemi_candidates[query], use.names = FALSE))
      status <- if (!length(checked)) {
        character()
      } else if (inherits(public, "error")) {
        "unverified"
      } else {
        n <- sum(checked %in% public)
        if (n == length(checked)) {
          "public"
        } else if (n == 0L) {
          "not_public"
        } else {
          "some_public"
        }
      }
      if (any(query %in% structure_queries)) {
        status <- c(status, "structure_match")
      }
      sources <- unlist(lapply(extra[query], names), use.names = FALSE)
      status <- c(status, intersect(c("dsstox_public", "ctx_public"), sources))
      if (any(grepl("error", statuses[query], fixed = TRUE))) status <- c(status, "error")
    }
    status_text[row] <- fallback_join(status)
    detail_text[row] <- fallback_query_details(info, indices, statuses, chemi_candidates, fallback = extra)
  }

  finish()
}

.dsstox_checked <- new.env(parent = emptyenv())

# Checking the upstream release can require a network request. Only do so
# when this session may actually install or refresh the local database.
ensure_dsstox <- function() {
  allow <- !offline_search() && isTRUE(getOption("concert.dsstox_install", FALSE))
  if (allow && !isTRUE(.dsstox_checked$done)) {
    fresh <- suppressMessages(suppressWarnings(ComptoxR::dss_diag_freshness()))
    upstream_known <- !is.na(fresh$latest_upstream_version)
    if (fresh$status == "missing") {
      ComptoxR::dss_install()
    } else if (fresh$status == "stale" || (fresh$status == "unknown" && upstream_known)) {
      message("[dsstox] Refreshing local DSSTox database")
      ComptoxR::dss_disconnect()
      ComptoxR::dss_install(overwrite = TRUE)
    }
    .dsstox_checked$done <- TRUE
  }
  # ComptoxR owns and reuses this read-only connection.
  tryCatch(
    suppressMessages(ComptoxR::dss_connect()),
    error = function(e) {
      if (allow) {
        stop(e)
      }
      stop(
        conditionMessage(e),
        " To enable automatic installation, set options(concert.dsstox_install = TRUE).",
        call. = FALSE
      )
    }
  )
}

dsstox_public_ids <- function(ids) {
  if (!length(ids)) {
    return(character())
  }
  con <- ensure_dsstox()
  # Match the same DTXSID column as dss_synonyms() without loading or
  # sorting every synonym and property associated with these IDs.
  DBI::dbGetQuery(
    con,
    "SELECT DISTINCT d.DTXSID FROM dsstox d
     SEMI JOIN unnest($1::VARCHAR[]) AS requested(id) ON d.DTXSID = requested.id",
    params = list(list(unname(as.character(ids))))
  )$DTXSID
}

# Matches of names and CAS RNs in the local DSSTox build, in the shape of search_equal_each().
# Names match in any letter case, and matches on a formula, SMILES or InChIKey are left out: "CO" is
# a name here. The build has no synonym quality, so rank only says which field matched: approved
# name, CAS RN, IUPAC name, then any other identifier. An approved name that differs from the query
# in letter case ranks with the last ("Co" is not "CO").
dsstox_name_hits <- function(queries) {
  ensure_dsstox()
  tier <- c(PREFERRED_NAME = 1L, CASRN = 2L, IUPAC_NAME = 5L, IDENTIFIER = 7L)
  # Folding Na to NA can match missing IUPAC names in older DSSTox builds.
  resolve <- function(values, fold) {
    if (!length(values)) {
      return(NULL)
    }
    suppressMessages(ComptoxR::dss_resolve(values, ignore_case = fold, fields = names(tier)))
  }
  exact <- toupper(queries) == "NA"
  hits <- dplyr::bind_rows(resolve(queries[!exact], TRUE), resolve(queries[exact], FALSE))
  hits <- hits[!is.na(hits$DTXSID), ]
  folded <- hits$matched_on == "PREFERRED_NAME" & hits$PREFERRED_NAME != hits$input
  tibble::tibble(
    searchValue = hits$input,
    dtxsid = hits$DTXSID,
    rank = ifelse(folded, 7L, unname(tier[hits$matched_on])),
    preferredName = hits$PREFERRED_NAME
  )
}
