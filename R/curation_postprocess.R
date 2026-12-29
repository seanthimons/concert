# Shared post-curation enrichment, scoring, and auto-resolution helpers.

collect_candidate_dtxsids <- function(resolution_state, dtxsid_cols = NULL) {
  if (is.null(resolution_state) || nrow(resolution_state) == 0) {
    return(character(0))
  }

  dtxsid_cols <- dtxsid_cols %||% find_dtxsid_cols(resolution_state)
  all_unique_dtxsids <- character(0)

  disagree_idx <- which(resolution_state$consensus_status == "disagree")
  if (length(disagree_idx) > 0 && length(dtxsid_cols) > 0) {
    for (dc in dtxsid_cols) {
      vals <- resolution_state[[dc]][disagree_idx]
      all_unique_dtxsids <- c(
        all_unique_dtxsids,
        vals[!is.na(vals)],
        tied_candidates(resolution_state, dc, disagree_idx)$id
      )
    }
  }

  resolved_idx <- which(
    resolution_state$consensus_status %in%
      c("agree", "agree_caveat", "single", "manual", "auto_resolved", "suggested")
  )
  if (length(resolved_idx) > 0 && "consensus_dtxsid" %in% names(resolution_state)) {
    consensus_vals <- resolution_state$consensus_dtxsid[resolved_idx]
    all_unique_dtxsids <- c(all_unique_dtxsids, consensus_vals[!is.na(consensus_vals)])
  }

  keep <- !is.na(all_unique_dtxsids) & nzchar(all_unique_dtxsids)
  unique(all_unique_dtxsids[keep])
}

# Review can accept a DTXSID no search returned. Fetch details for every
# accepted ID missing from the cache so app exports and their replays agree.
enrich_accepted_dtxsids <- function(resolution_state, enrichment_cache = NULL) {
  ids <- resolution_state$consensus_dtxsid
  enrich_candidates(grep("^DTXSID[0-9]+$", unique(ids), value = TRUE), enrichment_cache)
}

empty_postprocess_result <- function(resolution_state, enrichment_cache, enrichment_failed) {
  list(
    resolution_state = resolution_state,
    enrichment_cache = enrichment_cache,
    enrichment_failed = enrichment_failed %||% character(0),
    consensus_summary = recalc_consensus_summary(resolution_state),
    n_dtxsids = 0L,
    n_enriched = 0L,
    n_total = if (!is.null(enrichment_cache)) nrow(enrichment_cache) else 0L,
    n_failed = length(enrichment_failed %||% character(0)),
    n_auto = sum(resolution_state$consensus_status == "auto_resolved", na.rm = TRUE),
    n_suggested = sum(resolution_state$consensus_status == "suggested", na.rm = TRUE)
  )
}

postprocess_curation_candidates <- function(
  resolution_state,
  column_tags,
  dtxsid_cols = NULL,
  enrichment_cache = NULL,
  synonym_queries = NULL
) {
  resolution_state <- init_resolution_state(resolution_state)
  dtxsid_cols <- dtxsid_cols %||% find_dtxsid_cols(resolution_state)
  enrichment_failed <- character(0)

  all_unique_dtxsids <- collect_candidate_dtxsids(resolution_state, dtxsid_cols)
  if (length(all_unique_dtxsids) == 0) {
    return(empty_postprocess_result(resolution_state, enrichment_cache, enrichment_failed))
  }

  path <- chemical_cache_path("enrichment")
  shared <- read_chemical_cache(path, setdiff(all_unique_dtxsids, enrichment_cache$dtxsid))$rows
  if (NROW(shared)) {
    shared$.query <- NULL
    enrichment_cache <- dplyr::bind_rows(enrichment_cache, shared)
  }
  missing_ids <- setdiff(all_unique_dtxsids, enrichment_cache$dtxsid)
  enrich_result <- enrich_candidates(
    dtxsids = all_unique_dtxsids,
    existing_cache = enrichment_cache
  )
  # Only the incoming cache knows which IDs have already had a synonym lookup.
  synonym_result <- enrich_synonyms(
    dtxsids = all_unique_dtxsids,
    existing_cache = if ("synonyms" %in% names(enrichment_cache)) enrichment_cache[c("dtxsid", "synonyms")]
  )
  enrichment_cache <- enrich_result$cache
  synonyms <- synonym_result$cache
  enrichment_cache$synonyms <- synonyms$synonyms[match(enrichment_cache$dtxsid, synonyms$dtxsid)]
  enrichment_failed <- union(enrich_result$failed_dtxsids, synonym_result$failed_dtxsids)
  if (!is.null(path) && length(missing_ids)) {
    ids <- setdiff(missing_ids, enrichment_failed)
    fields <- c(names(empty_candidate_detail_cache()), "synonyms")
    fresh <- enrichment_cache[enrichment_cache$dtxsid %in% ids, fields]
    fresh <- fresh[!is.na(fresh$preferredName) | !is.na(fresh$casrn), ]
    fresh$.query <- fresh$dtxsid
    checkpoint_chemicals(path, fresh$.query, fresh)
  }

  if (
    !is.null(resolution_state) &&
      length(dtxsid_cols) > 0 &&
      !is.null(column_tags) &&
      length(column_tags) > 0
  ) {
    scores <- candidate_scores(resolution_state, enrichment_cache, dtxsid_cols, column_tags)
    resolution_state$similarity_score <- scores$best
    resolution_state <- classify_scored_candidates(
      resolution_state,
      enrichment_cache,
      dtxsid_cols,
      column_tags,
      scores = scores,
      synonym_queries = synonym_queries,
      primary = TRUE
    )
  }

  list(
    resolution_state = resolution_state,
    enrichment_cache = enrichment_cache,
    enrichment_failed = enrichment_failed,
    consensus_summary = recalc_consensus_summary(resolution_state),
    n_dtxsids = length(all_unique_dtxsids),
    n_enriched = if (!is.null(enrichment_cache) && "casrn" %in% names(enrichment_cache)) {
      sum(!is.na(enrichment_cache$casrn))
    } else {
      0L
    },
    n_total = if (!is.null(enrichment_cache)) nrow(enrichment_cache) else 0L,
    n_failed = length(enrichment_failed),
    n_auto = sum(resolution_state$consensus_status == "auto_resolved", na.rm = TRUE),
    n_suggested = sum(resolution_state$consensus_status == "suggested", na.rm = TRUE)
  )
}
