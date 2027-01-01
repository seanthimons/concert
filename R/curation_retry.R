# The review table indexes expanded rows. Look up the cleaned occurrence by
# lineage before searching, and keep the unsplit source for evidence lookups.
curation_input <- function(store) {
  original <- store$clean
  if (!"original_row_id" %in% names(original)) {
    original$original_row_id <- seq_len(nrow(original))
  }
  list(original_data = original, clean_data = store$cleaned_data %||% original)
}

retry_indices <- function(from, to, rows, columns) {
  keys <- c("original_row_id", intersect("multi_analyte_part_index", union(names(from), names(to))))
  invalid <- function() stop("Selected source rows changed or became ambiguous. Select them again.", call. = FALSE)
  if (
    !length(rows) ||
      anyNA(rows) ||
      anyDuplicated(rows) ||
      any(rows < 1L | rows > nrow(from)) ||
      !all(keys %in% intersect(names(from), names(to))) ||
      anyNA(from$original_row_id[rows]) ||
      any(vctrs::vec_duplicate_detect(from[keys])[rows])
  ) {
    invalid()
  }
  idx <- vctrs::vec_match(from[rows, keys, drop = FALSE], to[keys])
  if (anyNA(idx) || anyDuplicated(idx) || any(vctrs::vec_duplicate_detect(to[keys])[idx])) {
    invalid()
  }
  for (name in columns) {
    if (
      !name %in% intersect(names(from), names(to)) ||
        !identical(as.character(from[[name]][rows]), as.character(to[[name]][idx]))
    ) {
      invalid()
    }
  }
  idx
}

retry_request <- function(store, rows, tags) {
  state <- store$resolution_state
  check_project_review(store)
  protected <- identity_col(state, ".pinned") %in% TRUE | identity_col(state, "identity_scope_reviewed") %in% TRUE
  rows <- rows[!protected[rows]]
  if (!length(rows)) {
    stop("The selected rows are pinned or already reviewed.", call. = FALSE)
  }
  input <- curation_input(store)
  columns <- union(names(store$column_tags), names(tags))
  idx <- retry_indices(state, input$clean_data, rows, columns)
  input$clean_data <- input$clean_data[idx, , drop = FALSE]
  list(
    rows = rows,
    input = input,
    tags = tags,
    view = store$project_view,
    state = state,
    baseline = store$script_baseline_state,
    column_tags = store$column_tags
  )
}

# Replace the pipeline-owned evidence as a unit. A retry can add or drop
# columns (e.g. a new source identifier, or a resolver that is no longer needed).
replace_retry_evidence <- function(before, fresh, rows, input_cols) {
  keep <- c(input_cols, "row_flag", "row_flag_reason")
  for (name in setdiff(union(names(before), names(fresh)), keep)) {
    if (!name %in% names(before)) {
      before[[name]] <- vctrs::vec_init(fresh[[name]], nrow(before))
    }
    values <- fresh[[name]] %||% vctrs::vec_init(before[[name]], length(rows))
    before[[name]] <- vctrs::vec_assign(before[[name]], rows, values)
  }
  before
}

apply_curation_retry <- function(store, request, result, post) {
  if (
    !identical(store$resolution_state, request$state) ||
      !identical(store$script_baseline_state, request$baseline) ||
      !identical(store$column_tags, request$column_tags) ||
      !identical(store$project_view, request$view)
  ) {
    stop("The review changed during re-curation. Select the rows again.", call. = FALSE)
  }
  check_project_review(store)
  rows <- request$rows
  fresh <- post$resolution_state
  cleaned <- request$input$clean_data
  idx <- retry_indices(cleaned, fresh, seq_len(nrow(cleaned)), names(request$tags))
  if (nrow(fresh) != length(rows)) {
    stop("Unexpected retry row count.", call. = FALSE)
  }
  fresh <- fresh[idx, , drop = FALSE]
  # Only an authoritative second miss can resolve an error. A timeout or
  # an offline retry still belongs in the retryable set.
  missed <- request$state$consensus_status[rows] == "error" &
    fresh$consensus_status == "error" &
    identity_col(fresh, "verification_status") %in% "verified_no_match"
  fresh$consensus_status[which(missed)] <- "unresolvable"
  updated <- replace_retry_evidence(request$state, fresh, rows, names(cleaned))
  baseline <- request$baseline
  if (!is.null(baseline)) {
    target <- retry_indices(cleaned, baseline, seq_len(nrow(cleaned)), names(request$tags))
    baseline <- replace_retry_evidence(baseline, fresh, target, names(cleaned))
  }
  evidence <- store$source_identifier_evidence
  incoming <- result$source_identifier_evidence
  if (NROW(evidence)) {
    evidence <- evidence[!evidence$row_index %in% rows, ]
  }
  if (NROW(incoming)) {
    incoming$row_index <- rows[match(incoming$row_index, idx)]
  }
  evidence <- dplyr::bind_rows(evidence, incoming)
  summary <- recalc_consensus_summary(updated)
  cache <- post$enrichment_cache
  refreshed <- intersect(collect_candidate_dtxsids(result$results), cache$dtxsid)
  failed <- union(setdiff(store$enrichment_failed, refreshed), post$enrichment_failed)
  # Failed IDs were omitted from the worker input so they could be retried.
  # Keep partial details for the IDs this selection did not replace.
  previous <- store$enrichment_cache
  if (NROW(previous)) {
    keep <- !previous$dtxsid %in% cache$dtxsid
    if (any(keep)) cache <- dplyr::bind_rows(cache, previous[keep, ])
  }
  store$source_identifier_evidence <- evidence
  store$script_baseline_state <- baseline
  store$resolution_state <- store$consensus_data <- store$curation_results <- updated
  store$dtxsid_cols <- find_dtxsid_cols(updated)
  store$consensus_summary <- summary
  store$enrichment_cache <- cache
  store$enrichment_failed <- failed
  updated$consensus_status[rows]
}
