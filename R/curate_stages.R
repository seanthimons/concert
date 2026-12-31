# Stage functions that compose into curate_headless(). Each stage takes the
# state list returned by the previous stage and returns it with more fields.
# State fields (added in order):
#   ingest:    input_path, file_ext, raw_df, detection, clean_data, tag_map,
#              reference_lists, site_manifest, site_alias_map, file_info
#   clean:     cleaning_result, merged_tags, merged_chemical_tags
#   curate:    resolution_state, consensus_summary, enrichment_cache,
#              enrichment_failed, script_baseline_state
#   review:    resolution_state (edited), consensus_summary
#   harmonize: harmonize (logical), harmonization_refs,
#              harmonization_runtime_result, toxval_output, harmonize_audit,
#              detection_results

#' Stage 1: read a file, detect frontmatter, and validate the tag map
#'
#' @inheritParams curate_headless
#' @return A curation state list. See [curate_headless()] for the composed run.
#' @export
stage_ingest <- function(
  input_path,
  tag_map,
  header_row = NULL,
  reference_lists = NULL,
  reference_list_snapshot = NULL,
  activate_all_references = FALSE,
  site_manifest = NULL,
  site_alias_map = NULL,
  ignored_identifier_cols = character()
) {
  if (!file.exists(input_path)) {
    stop(sprintf("curate_headless: file not found: %s", input_path))
  }

  file_ext <- tolower(tools::file_ext(input_path))
  if (!file_ext %in% c("csv", "xlsx", "xls")) {
    stop(sprintf(
      "curate_headless: unsupported file type '%s'. Use csv, xlsx, or xls.",
      file_ext
    ))
  }

  if (!is.null(reference_lists) && !is.null(reference_list_snapshot)) {
    stop(
      "curate_headless: provide either reference_lists or reference_list_snapshot, not both.",
      call. = FALSE
    )
  }

  if (!is.null(reference_list_snapshot)) {
    cache_dir <- resolve_reference_cache_dir()
    reference_lists <- reconstruct_reference_list_snapshot(
      reference_list_snapshot,
      cache_dir = cache_dir
    )
  } else if (is.null(reference_lists)) {
    cache_dir <- resolve_reference_cache_dir()
    reference_lists <- load_all_reference_lists(cache_dir)
  } else {
    expected <- c("stop_words", "functional_categories", "block_patterns", "strip_terms", "isotope_lookup")
    missing_keys <- setdiff(expected, names(reference_lists))
    if (length(missing_keys) > 0) {
      stop(sprintf(
        "curate_headless: reference_lists is missing required keys: %s",
        paste(missing_keys, collapse = ", ")
      ))
    }
  }
  if (isTRUE(activate_all_references)) {
    reference_lists <- activate_all_reference_terms(reference_lists)
  }

  message(sprintf("[headless] Reading file: %s", basename(input_path)))
  raw_df <- safely_read_file(input_path, file_ext)

  if (!is.null(header_row)) {
    detection <- detect_data_start(raw_df, mode = "manual", manual_row = header_row)
  } else {
    detection <- detect_data_start(raw_df, mode = "auto")
  }

  message(sprintf(
    "[headless] Detection: method=%s, confidence=%.2f, header_row=%d",
    detection$method,
    detection$confidence,
    detection$header_row
  ))

  clean_data <- extract_clean_data(raw_df, detection)
  clean_data <- handle_merged_cells(clean_data)
  clean_data <- janitor::clean_names(clean_data)
  clean_data <- janitor::remove_empty(clean_data, which = c("rows", "cols"))
  assert_no_source_result_flag(clean_data, "curate_headless input")

  site_alias_map_for_export <- build_site_alias_map(site_context_alias_source(site_alias_map, site_manifest))
  site_manifest_input <- if (nrow(site_alias_map_for_export) > 0L) site_alias_map_for_export else site_manifest
  site_manifest_for_export <- build_site_manifest(site_manifest_input)

  missing_cols <- setdiff(names(tag_map), names(clean_data))
  if (length(missing_cols) > 0) {
    stop(sprintf(
      "curate_headless: tag_map column names not found after normalization: %s\nActual columns: %s",
      paste(missing_cols, collapse = ", "),
      paste(names(clean_data), collapse = ", ")
    ))
  }

  list(
    input_path = input_path,
    file_ext = file_ext,
    raw_df = raw_df,
    detection = detection,
    clean_data = clean_data,
    tag_map = tag_map,
    ignored_identifier_cols = ignored_identifier_cols,
    reference_lists = reference_lists,
    site_manifest = site_manifest_for_export,
    site_alias_map = site_alias_map_for_export,
    file_info = list(name = basename(input_path), size = file.info(input_path)$size)
  )
}

#' Stage 2: run the cleaning pipeline
#'
#' @param state State list from [stage_ingest()].
#' @inheritParams curate_headless
#' @return The state with `cleaning_result`, `merged_tags`, and
#'   `merged_chemical_tags` added.
#' @export
stage_clean <- function(state, multi_analyte_resolutions = NULL, value_corrections = NULL, cleaning_steps = NULL) {
  if (!is.null(cleaning_steps)) {
    validate_portable_cleaning_steps(cleaning_steps)
  }
  state$cleaning_steps <- if (is.null(cleaning_steps)) NULL else normalize_cleaning_step_mask(cleaning_steps)
  tag_groups <- classify_tags(state$tag_map)
  chemical_tag_map <- tag_groups$chemical_tags
  validate_source_identifier_config(state$clean_data, state$tag_map, state$ignored_identifier_cols %||% character())
  source_tags <- chemical_tag_map[unlist(chemical_tag_map) %in% "DTXSID"]
  chemical_tag_map <- chemical_tag_map[!unlist(chemical_tag_map) %in% "DTXSID"]

  input_data <- state$clean_data
  correction_audit <- empty_cleaning_audit()
  if (!is.null(value_corrections) && nrow(value_corrections) > 0) {
    message(sprintf("[headless] Applying %d value corrections...", nrow(value_corrections)))
    correction_result <- apply_value_corrections(input_data, value_corrections)
    input_data <- correction_result$cleaned_data
    correction_audit <- correction_result$audit_trail
  }

  message("[headless] Running cleaning pipeline...")
  if (!is.null(cleaning_steps) && !any(unlist(normalize_cleaning_step_mask(cleaning_steps)))) {
    # The GUI permits curation without entering Clean Data. Replaying that
    # path must not rescue embedded CAS or add cleaning-derived evidence.
    if (!"original_row_id" %in% names(input_data)) {
      input_data$original_row_id <- seq_len(nrow(input_data))
    }
    cleaning_result <- list(cleaned_data = input_data, audit_trail = empty_cleaning_audit(), new_tags = list())
  } else {
    cleaning_result <- run_cleaning_pipeline(
      input_data,
      chemical_tag_map,
      state$reference_lists,
      mask = cleaning_steps,
      # Unicode folding is limited to tagged columns, as in the app, so untagged keys keep the source text.
      unicode_cols = names(state$tag_map)
    )
  }
  cleaning_result$audit_trail <- dplyr::bind_rows(correction_audit, cleaning_result$audit_trail)
  merged_chemical_tags <- combine_tag_maps(combine_tag_maps(chemical_tag_map, cleaning_result$new_tags), source_tags)
  merged_tags <- combine_tag_maps(state$tag_map, cleaning_result$new_tags)

  if (!is.null(multi_analyte_resolutions) && length(multi_analyte_resolutions) > 0) {
    message("[headless] Applying multi-analyte resolutions...")
    name_cols <- names(merged_chemical_tags)[merged_chemical_tags == "Name"]
    cas_cols <- names(merged_chemical_tags)[merged_chemical_tags == "CASRN"]
    multi_result <- apply_multi_analyte_resolutions(
      cleaning_result$cleaned_data,
      name_cols,
      multi_analyte_resolutions,
      cas_cols = cas_cols
    )
    # The replay script records the name + CASRN form, which survives rows
    # moving in the input.
    keyed <- key_multi_analyte_resolutions(
      cleaning_result$cleaned_data,
      multi_analyte_resolutions,
      name_cols[1],
      cas_cols[1]
    )
    if (is.null(keyed)) {
      warning(
        "multi_analyte_resolutions could not be keyed by name and CASRN (rows sharing a name and CASRN ",
        "are decided differently or only in part); the replay keeps row_index and depends on input row order.",
        call. = FALSE
      )
      keyed <- multi_analyte_resolutions
    }
    state$multi_analyte_resolutions_replay <- keyed
    cleaning_result$cleaned_data <- multi_result$cleaned_data
    cleaning_result$audit_trail <- dplyr::bind_rows(
      cleaning_result$audit_trail,
      multi_result$audit_trail
    )
  }

  state$cleaning_result <- cleaning_result
  state$merged_chemical_tags <- merged_chemical_tags
  state$merged_tags <- merged_tags
  state
}

# The ComptoxR version the lookup caches are keyed on.
comptoxr_cache_version <- function() as.character(utils::packageVersion("ComptoxR"))

# A later individual search can supersede an earlier local agreement.
search_evidence_checksums <- function(shared_dir) {
  store <- getOption("concert.lookup_store")
  if (!is.null(store)) {
    return(store$search_evidence_checksums(shared_dir))
  }
  evidence <- c(chemical_cache_path("search_equal_by_query"), file.path(shared_dir, "lookups.rds"))
  unname(tools::md5sum(evidence))
}

#' Stage 3: run the CompTox curation search and optional candidate postprocessing
#'
#' @param state State list from [stage_clean()].
#' @inheritParams curate_headless
#' @return The state with `resolution_state`, `consensus_summary`,
#'   `enrichment_cache`, `enrichment_failed`, and `script_baseline_state` added.
#'   Shadow mode also adds `tie_shadow` as described in [run_curation_pipeline()].
#'   With `options(concert.cas_evidence = "shadow")`, `cas_evidence` records
#'   the source, extraction confidence and lookup result of each mapped field.
#' @export
stage_curate <- function(
  state,
  wqx_threshold = 0.85,
  starts_with = FALSE,
  postprocess_candidates = FALSE,
  cache_dir = NULL,
  pubchem = FALSE,
  desalt = FALSE,
  desalt_workflows = c("qsar-ready", "ms-ready"),
  refresh_cache = FALSE
) {
  previous_refresh <- .lookup_cache$refresh
  .lookup_cache$refresh <- refresh_cache
  on.exit(.lookup_cache$refresh <- previous_refresh, add = TRUE)
  cleaned <- state$cleaning_result$cleaned_data
  project <- getOption("concert.local_project")
  if (!is.null(project$open_search) || !is.null(cache_dir)) {
    signature <- curation_signature(
      cleaned,
      state$clean_data,
      state$merged_chemical_tags,
      state$ignored_identifier_cols,
      list(wqx_threshold, starts_with, pubchem, desalt, desalt_workflows),
      state$detection,
      state$input_path
    )
    checkpoint <- open_curation_checkpoint(signature, nrow(cleaned), project, cache_dir, refresh_cache)
    # Deferred PubChem, structure parents and post-review enrichment share
    # the run, even when executed after this stage. Standalone calls end here.
    previous_checkpoint <- options(concert.curation_checkpoint = checkpoint)
    if (!isTRUE(getOption("concert.lookup_session")$pipeline)) on.exit(options(previous_checkpoint), add = TRUE)
  }
  has_isotopes <- length(get_pre_resolved_isotope_rows(cleaned)) > 0L
  search_cache_path <- NULL
  enrichment_cache_path <- NULL
  retry_resolver <- FALSE
  pipeline_result <- NULL
  if (!is.null(cache_dir)) {
    endpoint <- ctx_endpoint_key()
    if (!is.null(endpoint)) {
      cache_dir <- file.path(cache_dir, paste0("ctx-", endpoint))
    }
    # Raw lookups and candidate enrichment hold API responses, so they outlive a concert upgrade and
    # follow the ComptoxR version instead. Bump the "-v1" format token when the stored shape changes:
    # the columns kept by find_name_ties(), or what enrich_candidates(), enrich_synonyms(),
    # flatten_synonym_tiers() and normalize_candidate_detail_cache() put in the enrichment cache.
    shared_dir <- file.path(cache_dir, paste0("comptoxr-", comptoxr_cache_version(), "-v1"))
    # A concert upgrade invalidates the search result. Within one version (e.g.
    # under load_all) code changes rely on the "-v1" tokens in the key below.
    cache_dir <- file.path(cache_dir, paste0("concert-", utils::packageVersion("concert")))
    if (isTRUE(refresh_cache)) {
      message("[headless] refresh_cache = TRUE: discarding cached curation state")
      unlink(c(cache_dir, shared_dir), recursive = TRUE)
    }
    fs::dir_create(c(cache_dir, shared_dir), recurse = TRUE)
    # The cached result carries every column, so the key covers the whole
    # cleaned and detected frames, not only the searched columns.
    key <- digest::digest(list(
      cleaned,
      state$clean_data,
      state$merged_chemical_tags,
      state$ignored_identifier_cols,
      "source-id-v1",
      "synonym-list-v1",
      "resolver-source-cas-v2",
      chemi_endpoint_key(),
      "disclosure-placeholders-v2",
      "resolver-structure-match-v1",
      "row-local-cas-evidence-v1",
      "cas-block-boundaries-v1",
      "independent-cas-hits-v1",
      "qualifier-fallback-v2",
      "exact-name-cas-hold-v1",
      identity_policy_version(),
      local_structure_version(),
      comptoxr_cache_version(),
      unname(tools::md5sum(file.path(resolve_curation_reference_cache_dir(), "wqx_dictionary.rds"))),
      wqx_threshold,
      starts_with,
      FALSE, # PubChem is a separate pass over the same primary result.
      desalt
    ))
    # Older searches copied isotope evidence into unrelated fields.
    if (has_isotopes) {
      key <- digest::digest(list(key, "isotope-name-cell-v1"))
    }
    snapshot <- cichem_version()
    if (!is.null(snapshot)) {
      key <- digest::digest(list(key, snapshot, "cichem-conflicts-v1"))
      local_version <- local_tie_version()
      if (!is.null(local_version)) {
        key <- digest::digest(list(key, local_version, search_evidence_checksums(shared_dir)))
      }
    }
    search_cache_path <- file.path(cache_dir, paste0("curation_", key, ".rds"))
    enrichment_cache_path <- file.path(shared_dir, "enrichment.rds")
    if (file.exists(search_cache_path)) {
      pipeline_result <- read_curation_rds(search_cache_path)
    }
    if (!is.null(pipeline_result)) {
      failed <- search_failure_summary(pipeline_result)$lookup
      # Unverified means the local public-ID check was unavailable. Retain
      # that evidence for review instead of replacing it on a network retry.
      retry_resolver <- any(failed %in% c("resolver_ctx", "resolver_service")) ||
        any(grepl("(^|; )error(; |$)", pipeline_result$results[["resolver_lookup_status"]]))
      other_failures <- setdiff(failed, c("resolver", "resolver_ctx", "resolver_service"))
      if (
        (length(failed) && (offline_search() || isTRUE(getOption("concert.lookup_session")$strict))) ||
          length(other_failures) > 0L
      ) {
        pipeline_result <- NULL
        retry_resolver <- FALSE
      }
    }
    message(
      if (is.null(pipeline_result)) {
        "[headless] No reusable cached curation search for these inputs; searching afresh"
      } else {
        sprintf("[headless] Reusing cached curation search: %s", search_cache_path)
      }
    )
  }

  reused <- !is.null(pipeline_result)
  enrichment_cache <- NULL
  need_names <- !reused && has_isotopes
  if (
    (isTRUE(postprocess_candidates) || need_names) &&
      !is.null(enrichment_cache_path) &&
      file.exists(enrichment_cache_path)
  ) {
    enrichment_cache <- read_curation_rds(enrichment_cache_path)
  }
  if (!reused) {
    message("[headless] Running curation pipeline (chemical search)...")
    if (!is.null(cache_dir)) {
      # Per-query responses survive input edits that miss the cache above, so
      # appended rows only search their new values (#151). Saved even when the
      # run fails, keeping what a long run fetched before the error.
      lookup_path <- file.path(shared_dir, "lookups.rds")
      saved <- if (file.exists(lookup_path)) read_curation_rds(lookup_path)
      comptoxr_version <- comptoxr_cache_version()
      .lookup_cache$lookups <- if (identical(saved$comptoxr_version, comptoxr_version)) saved$lookups else list()
      .lookup_cache$enrichment <- enrichment_cache
      .lookup_cache$enabled <- TRUE
      on.exit(
        {
          .lookup_cache$enabled <- FALSE
          .lookup_cache$enrichment <- NULL
          lookups <- .lookup_cache$lookups
          .lookup_cache$lookups <- list()
          write_curation_rds(list(comptoxr_version = comptoxr_version, lookups = lookups), lookup_path)
        },
        add = TRUE
      )
    }
    pipeline_result <- run_curation_pipeline(
      cleaned,
      state$merged_chemical_tags,
      wqx_threshold = wqx_threshold,
      starts_with = starts_with,
      pubchem = FALSE,
      desalt = desalt,
      original_data = state$clean_data,
      ignored_identifier_cols = state$ignored_identifier_cols %||% character()
    )
    check_curation_checkpoint()
    if (!is.null(search_cache_path)) {
      write_curation_rds(pipeline_result, search_cache_path)
    }
  }
  if (retry_resolver) {
    message("[headless] Retrying resolver evidence against cached primary matches")
    tags <- state$merged_chemical_tags
    .search_failures$rows <- list()
    pipeline_result$results <- add_resolver_candidates(
      pipeline_result$results,
      names(tags)[tags == "Name"],
      state$clean_data,
      cas_cols = names(tags)[tags == "CASRN"],
      retry = TRUE
    )
    failures <- pipeline_result$search_failures
    if (NROW(failures)) {
      failures <- failures[!failures$lookup %in% c("resolver_ctx", "resolver_service"), ]
    }
    pipeline_result$search_failures <- dplyr::bind_rows(failures, collected_search_failures())
    write_curation_rds(pipeline_result, search_cache_path)
  }

  # Save the primary result before a long PubChem pass. Enabling it later or
  # retrying failed requests must not repeat WQX, consensus or the resolver.
  if (isTRUE(pubchem)) {
    pipeline_result$results <- cached_pubchem_pass(pipeline_result$results, state, desalt, cache_dir)
  }
  state$tie_shadow <- if (shadow_name_ties()) pipeline_result$tie_shadow %||% tie_shadow_report()
  state$search_failures <- search_failure_summary(pipeline_result)
  warn_degraded_search(state$search_failures, reused && !retry_resolver)
  resolution_state <- pipeline_result$results
  if (shadow_cas()) {
    state$synonym_queries <- attr(pipeline_result, "synonym_queries")
    state$cas_evidence <- cas_evidence(state, resolution_state)
  }
  state$source_identifier_evidence <- pipeline_result$source_identifier_evidence
  state$identifier_diagnostics <- pipeline_result$identifier_diagnostics
  consensus_summary <- pipeline_result$consensus_summary
  enrichment_failed <- character(0)
  # Reading isotope names must not add enrichment columns to the export.
  if (!isTRUE(postprocess_candidates)) {
    enrichment_cache <- NULL
  }

  if (isTRUE(postprocess_candidates)) {
    message("[headless] Running post-curation candidate enrichment...")
    postprocess_result <- postprocess_curation_candidates(
      resolution_state = resolution_state,
      column_tags = state$merged_chemical_tags,
      dtxsid_cols = find_dtxsid_cols(resolution_state),
      enrichment_cache = enrichment_cache,
      synonym_queries = attr(pipeline_result, "synonym_queries")
    )
    resolution_state <- postprocess_result$resolution_state
    consensus_summary <- postprocess_result$consensus_summary
    enrichment_cache <- postprocess_result$enrichment_cache
    enrichment_failed <- postprocess_result$enrichment_failed
    if (!is.null(enrichment_cache_path) && !is.null(enrichment_cache)) {
      # Rows a lookup left empty are fetched again next run rather than kept.
      details <- intersect(
        c("preferredName", "casrn", "molecular_formula", "molecular_weight", "synonyms"),
        names(enrichment_cache)
      )
      empty <- Reduce(`&`, lapply(enrichment_cache[details], is.na))
      write_curation_rds(
        enrichment_cache[!empty & !enrichment_cache$dtxsid %in% enrichment_failed, ],
        enrichment_cache_path
      )
    }
    message(sprintf(
      "[headless] Candidate postprocessing: %d auto-resolved, %d suggested",
      postprocess_result$n_auto,
      postprocess_result$n_suggested
    ))
  }

  check_curation_checkpoint()
  state$resolution_state <- resolution_state
  state$consensus_summary <- consensus_summary
  state$enrichment_cache <- enrichment_cache
  state$enrichment_failed <- enrichment_failed
  state$script_baseline_state <- resolution_state
  state$postprocess_candidates <- isTRUE(postprocess_candidates)
  state$desalt <- isTRUE(desalt)
  state$desalt_workflows <- desalt_workflows
  # Parent lookups run after review edits, outside this stage's refresh scope.
  state$refresh_parent_cache <- isTRUE(refresh_cache)
  state$parent_cache_path <- if (!is.null(cache_dir)) {
    file.path(cache_dir, paste0("desalt_parents-", chemi_endpoint_key(), ".rds"))
  }
  state
}

warn_degraded_search <- function(failures, reused = FALSE) {
  degraded <- search_failure_message(failures, "Rerun to retry failed lookups after the service recovers.")
  if (!is.null(degraded)) {
    if (reused) {
      degraded <- paste("Reusing cached search with failed lookups.", degraded)
    }
    # Also a message: R keeps only the first 50 warnings of a long run.
    message("[headless] ", degraded)
    warning(degraded, call. = FALSE)
  }
}

# PubChem evidence depends on the unresolved source queries and their row
# positions. Scoring can change disagreements, never these unresolved rows.
cached_pubchem_pass <- function(df, state, desalt, cache_dir) {
  path <- evidence <- NULL
  tags <- state$merged_chemical_tags
  if (!is.null(cache_dir)) {
    info <- unresolved_name_queries(df, names(tags)[tags == "Name"], state$clean_data)
    key <- digest::digest(list(
      "pubchem-form-v3",
      nrow(df),
      info,
      pubchem_snapshot(),
      getOption("concert.pubchem_evidence")
    ))
    path <- file.path(cache_dir, paste0("pubchem_", key, ".rds"))
    if (file.exists(path)) {
      evidence <- read_curation_rds(path)
      if (any(evidence$pubchem_lookup_status %in% c("error", "synonyms_error", "pending"))) evidence <- NULL
    }
  }
  df <- pubchem_pass(df, tags, state$clean_data, desalt, evidence)
  if (is.null(evidence) && !is.null(path)) {
    write_curation_rds(df[pubchem_fields], path)
  }
  df
}

#' Stage 4: apply Review Results edits
#'
#' @param state State list from [stage_curate()].
#' @param on_identity_drift Passed to [apply_identity_decisions()] as
#'   `on_drift`: `"stop"` (default) or `"report"`.
#' @inheritParams curate_headless
#' @return The state with `resolution_state` and `consensus_summary` updated,
#'   plus `unmatched_decisions`: a character vector naming any `review_picks`
#'   or `row_flags` entries that matched no row. If the state includes
#'   `cas_evidence`, `cas_shadow` compares the proposed and current identities
#'   as described in [curate_iterate()].
#' @export
stage_review <- function(
  state,
  review_overrides = NULL,
  accept_suggestions = FALSE,
  review_picks = NULL,
  row_flags = NULL,
  review_decision_evidence = NULL,
  candidate_validation = NULL,
  identity_decisions = NULL,
  on_identity_drift = "stop"
) {
  rs <- state$resolution_state
  automated <- rs
  unmatched <- character(0)
  unmatched_group <- FALSE
  changed <- FALSE

  if (review_overrides_present(review_overrides)) {
    message("[headless] Applying review overrides...")
    rs <- apply_review_overrides(rs, review_overrides)
    changed <- TRUE
  }

  if (isTRUE(accept_suggestions)) {
    rs <- accept_all_suggestions(init_resolution_state(rs), find_dtxsid_cols(rs))
    changed <- TRUE
  }

  name_col <- first_tag_col(state$merged_chemical_tags, "Name")
  cas_col <- first_tag_col(state$merged_chemical_tags, "CASRN")
  scope_cols <- review_scope_columns(state, rs)
  grouped <- "review_group" %in% c(names(review_picks), names(row_flags))
  if (grouped) {
    for (decisions in list(review_picks, row_flags)) {
      ids <- decisions[["review_group"]]
      if (anyNA(ids) || !all(nzchar(trimws(ids)))) stop("Missing review_group on a grouped decision.")
    }
    if ("review_group" %in% names(rs)) {
      stop("The source already contains a review_group column.")
    }
    group_ids <- review_group_ids(state, seq_len(nrow(rs)))
    rs$review_group <- group_ids
    scope_cols <- c(scope_cols, "review_group")
  }

  if (!is.null(review_picks) && NROW(review_picks) > 0) {
    picks <- tibble::as_tibble(review_picks)
    if (!"name" %in% names(picks) || !any(c("dtxsid", "wqx_name") %in% names(picks))) {
      stop("review_picks must have a name column and a dtxsid or wqx_name column (casrn optional).", call. = FALSE)
    }
    for (col in setdiff(c("casrn", "note", "dtxsid", "wqx_name"), names(picks))) {
      picks[[col]] <- NA_character_
    }
    if (!all(is_blank_text(picks$note)) && !"review_note" %in% names(rs)) {
      rs$review_note <- NA_character_
    }
    # A pick names a chemical or a WQX characteristic, never both.
    is_wqx <- !is_blank_text(picks$wqx_name)
    unclear <- which(is_wqx == !is_blank_text(picks$dtxsid))
    if (length(unclear)) {
      stop(
        sprintf(
          "review_picks needs exactly one of dtxsid or wqx_name per row: %s",
          paste(picks$name[unclear], collapse = ", ")
        ),
        call. = FALSE
      )
    }
    message(sprintf("[headless] Applying %d review picks...", nrow(picks)))
    wanted <- unique(picks$dtxsid[!is_wqx])
    validation <- validate_manual_dtxsids(wanted)
    invalid <- setdiff(wanted, validation$searchValue[validation$is_valid])
    if (length(invalid) > 0) {
      stop(
        sprintf("review_picks membership invalid, ambiguous or unavailable: %s", paste(invalid, collapse = ", ")),
        call. = FALSE
      )
    }
    wqx_canonical <- rep(NA_character_, nrow(picks))
    if (any(is_wqx)) {
      dictionary <- load_wqx_dictionary(resolve_curation_reference_cache_dir())
      wqx_canonical[is_wqx] <- vapply(
        picks$wqx_name[is_wqx],
        validate_wqx_override_name,
        character(1),
        wqx_dictionary = dictionary
      )
      if (anyNA(wqx_canonical[is_wqx])) {
        stop(
          sprintf(
            "review_picks wqx_name is not a WQX characteristic: %s",
            paste(picks$wqx_name[is_wqx & is.na(wqx_canonical)], collapse = ", ")
          ),
          call. = FALSE
        )
      }
    }
    rs <- init_resolution_state(rs)
    for (col in c(
      "consensus_dtxsid",
      "consensus_source",
      "consensus_status",
      "consensus_name",
      "manual_preferredName",
      "wqx_override_name"
    )) {
      if (!col %in% names(rs)) rs[[col]] <- NA_character_
    }
    for (i in seq_len(nrow(picks))) {
      narrow <- decision_scope(picks, i, scope_cols)
      mask <- content_row_mask(rs, name_col, cas_col, picks$name[i], picks$casrn[i], narrow)
      if (!any(mask)) {
        unmatched_group <- unmatched_group || "review_group" %in% names(picks)
        unmatched <- c(
          unmatched,
          sprintf("review_picks: name=%s casrn=%s%s", picks$name[i], picks$casrn[i], scope_label(narrow))
        )
        next
      }
      if (is_wqx[i]) {
        # The same fields the app's WQX override sets, plus the name the export and mapping read.
        rs$consensus_status[mask] <- "wqx"
        rs$consensus_dtxsid[mask] <- NA_character_
        rs$consensus_name[mask] <- wqx_canonical[i]
        rs$consensus_source[mask] <- "manual_wqx"
        rs$wqx_override_name[mask] <- wqx_canonical[i]
        rs$manual_preferredName[mask] <- NA_character_
        rs$.manual_entry[mask] <- FALSE
        rs$.resolution_method[mask] <- "manual_wqx"
      } else {
        rs$consensus_status[mask] <- "manual"
        rs$consensus_dtxsid[mask] <- picks$dtxsid[i]
        rs$consensus_source[mask] <- "manual_entry"
        rs$manual_preferredName[mask] <- validation$preferredName[match(picks$dtxsid[i], validation$searchValue)]
        rs$wqx_override_name[mask] <- NA_character_
        rs$.manual_entry[mask] <- TRUE
        rs$.resolution_method[mask] <- "manual"
      }
      rs$.pinned[mask] <- TRUE
      if (!is_blank_text(picks$note[i])) rs$review_note[mask] <- picks$note[i]
    }
    changed <- TRUE
  }

  if (!is.null(row_flags) && NROW(row_flags) > 0) {
    flags <- tibble::as_tibble(row_flags)
    if (!all(c("name", "flag") %in% names(flags))) {
      stop("row_flags must have name and flag columns (casrn and reason optional).", call. = FALSE)
    }
    if (!"casrn" %in% names(flags)) {
      flags$casrn <- NA_character_
    }
    if (!"reason" %in% names(flags)) {
      flags$reason <- NA_character_
    }
    message(sprintf("[headless] Applying %d row flags...", nrow(flags)))
    rs <- init_resolution_state(rs)
    for (i in seq_len(nrow(flags))) {
      narrow <- decision_scope(flags, i, scope_cols)
      mask <- content_row_mask(rs, name_col, cas_col, flags$name[i], flags$casrn[i], narrow)
      if (!any(mask)) {
        unmatched_group <- unmatched_group || "review_group" %in% names(flags)
        unmatched <- c(
          unmatched,
          sprintf("row_flags: name=%s casrn=%s%s", flags$name[i], flags$casrn[i], scope_label(narrow))
        )
        next
      }
      rs <- set_row_flags(rs, which(mask), flags$flag[i], flags$reason[i])
    }
    changed <- TRUE
  }

  if (grouped) {
    rs$review_group <- NULL
  }
  state$resolution_state <- rs
  # The frame decisions are fingerprinted against; the ledger recorder reads it back.
  state$identity_decision_input <- rs
  state <- apply_identity_decisions(state, identity_decisions, on_drift = on_identity_drift)
  rs <- state$resolution_state
  changed <- changed || length(identity_decisions) > 0L
  # A verification outlives the pick it confirmed (a name that now ties); the workbook marks these needs_review.
  stale_verified <- if ("row_flag" %in% names(rs)) sum(verified_unresolved_rows(rs)) else 0L
  if (stale_verified) {
    message(sprintf(
      "[headless] %d VERIFIED rows have no current identity and need a review pick or a FOLLOW-UP/BAD flag",
      stale_verified
    ))
  }

  # Enriching accepted IDs keeps the export independent of what an earlier
  # run left in the enrichment cache.
  if (isTRUE(state$postprocess_candidates) && "consensus_dtxsid" %in% names(rs)) {
    enriched <- enrich_accepted_dtxsids(rs, state$enrichment_cache)
    state$enrichment_cache <- enriched$cache
    state$enrichment_failed <- union(state$enrichment_failed, enriched$failed_dtxsids)
    if (length(enriched$failed_dtxsids)) {
      message(sprintf("[headless] Enrichment failed for %d accepted DTXSIDs", length(enriched$failed_dtxsids)))
    }
  }

  # Parents follow the final DTXSIDs, so they run after every review edit.
  state$resolution_state <- rs
  if (isTRUE(state$desalt)) {
    state <- review_structure_parents(state)
    rs <- state$resolution_state
  }
  if (changed) {
    state$consensus_summary <- recalc_consensus_summary(rs)
  }
  state$unmatched_decisions <- unmatched
  state$unmatched_group <- unmatched_group
  state$review_decision_evidence <- validate_review_evidence(review_decision_evidence)
  state$candidate_validation <- normalize_review_validation(candidate_validation)
  state$identity_decisions <- strip_ledger_fields(identity_decisions)
  if (!is.na(name_col)) {
    flags_input <- rs
    if (grouped) {
      flags_input$review_group <- group_ids
    }
    row_flags <- effective_review_flags(flags_input, name_col, cas_col, row_flags, scope_cols)
  }
  state$review_row_flags <- row_flags
  state$review_automated_state <- automated
  cols <- review_scope_columns(state, automated)
  if (grouped) {
    automated$review_group <- group_ids
    cols <- c(cols, "review_group")
  }
  source_cols <- names(state$merged_chemical_tags)[unlist(state$merged_chemical_tags) %in% "DTXSID"]
  state$review_reconciliation <- empty_review_reconciliation()
  state$candidate_review <- candidate_review_table()
  if (!is.na(name_col)) {
    args <- list(
      automated = automated,
      final = rs,
      row_flags = row_flags,
      evidence = state$review_decision_evidence,
      name_col = name_col,
      cas_col = cas_col,
      scope_data = automated,
      scope_cols = cols,
      validation = state$candidate_validation,
      source_id_cols = unique(c("source_dtxsid", source_cols))
    )
    state$review_reconciliation <- do.call(build_review_reconciliation, args)
    state$candidate_review <- do.call(build_candidate_review, args)
  }
  state$accepted_identity_state <- identity_review_state(rs)
  if (!is.null(state$cas_evidence)) {
    state$cas_shadow <- cas_shadow_report(state)
  }
  state
}

# When both lookups are deferred, final_review is a lazy expression. Evaluate
# it while the worker is busy, before serial requests or after a cache hit.
review_structure_parents <- function(state, final_review = state) {
  rs <- state$resolution_state
  path <- state$parent_cache_path
  deferred <- !missing(final_review)
  refresh <- isTRUE(state$refresh_parent_cache)
  batch <- function(smiles, workflows) {
    files <- chemi_checkpoints(smiles, workflows, path)
    large <- length(smiles) >= 16L
    if (deferred && large && requireNamespace("callr", quietly = TRUE)) {
      return(concurrent_chemi(smiles, workflows, final_review, files, refresh))
    }
    if (deferred) {
      force(final_review)
    }
    chemi_standardizations(smiles, workflows, files = files, refresh = refresh, single = if (!large) desalt_standardize)
  }
  cache <- if (!is.null(path) && file.exists(path)) read_curation_rds(path)
  parents <- add_structure_parents(
    rs,
    cache,
    state$desalt_workflows,
    refresh_cache = state$refresh_parent_cache,
    enrichment_cache = state$enrichment_cache,
    batch_fn = batch
  )
  if (!is.null(path)) {
    write_curation_rds(parents$cache, path)
  }
  if (!missing(final_review)) {
    state <- final_review
    if (!identical(rs$consensus_dtxsid, state$resolution_state$consensus_dtxsid)) {
      # Review edits can depend on PubChem evidence. Rejoin by the final IDs,
      # fetching only missing parents from the checkpoint just written.
      return(review_structure_parents(state))
    }
    rs <- attach_structure_parents(state$resolution_state, parents$cache, state$desalt_workflows)
  } else {
    rs <- parents$data
  }
  # Loud, not strict, like a degraded search: the run still finishes.
  n_failed <- structure_parent_error_rows(rs)
  failures <- state$search_failures
  state$search_failures <- dplyr::bind_rows(
    failures[failures$lookup != "structure_parent", ],
    if (n_failed) tibble::tibble(lookup = "structure_parent", n = n_failed, unit = "rows")
  )
  if (n_failed) {
    degraded <- sprintf(
      "Structure parent lookup or standardization failed for %d rows; their parent_status is \"error\". %s",
      n_failed,
      "Rerun to retry them."
    )
    message("[headless] ", degraded)
    warning(degraded, call. = FALSE)
  }
  state$resolution_state <- rs
  state
}

# Scope uses retained input content, never transient output positions. Split
# children retain their part lineage. Callers capture with these same columns.
review_scope_columns <- function(state, df = state$resolution_state) {
  raw <- names(state$clean_data %||% state$raw %||% data.frame())
  source <- names(state$tag_map %||% state$merged_tags)
  cols <- unique(c(
    raw,
    source,
    "multi_analyte_source_value",
    "multi_analyte_source_cas",
    "multi_analyte_part_index",
    "multi_analyte_part_count"
  ))
  cols <- setdiff(intersect(cols, names(df)), "original_row_id")
  if (!length(cols)) {
    cols <- intersect(names(state$merged_chemical_tags), names(df))
  }
  cols
}

# A pick or flag may carry input columns (a source, a source label) that narrow
# it to some of the rows sharing its name. Blank values narrow nothing.
decision_scope <- function(decisions, i, scope_cols) {
  cols <- setdiff(
    intersect(names(decisions), scope_cols),
    c("name", "casrn", "dtxsid", "wqx_name", "note", "flag", "reason", "decision_id")
  )
  scope <- lapply(decisions[i, cols, drop = FALSE], as.character)
  scope[!vapply(scope, is_blank_text, logical(1))]
}

# Rows whose cleaned Name (and CAS and scope columns, when given) equal the decision key.
scope_label <- function(scope) paste0(sprintf(" %s=%s", names(scope), unlist(scope)), collapse = "")

content_row_mask <- function(rs, name_col, cas_col, name, casrn, scope = NULL) {
  if (is.na(name_col)) {
    stop("review_picks and row_flags need a Name-tagged column.", call. = FALSE)
  }
  mask <- !is.na(rs[[name_col]]) & as.character(rs[[name_col]]) == as.character(name)
  if (!is.na(casrn) && nzchar(casrn) && !is.na(cas_col)) {
    mask <- mask & !is.na(rs[[cas_col]]) & as.character(rs[[cas_col]]) == as.character(casrn)
  }
  for (col in names(scope)) {
    mask <- mask & !is.na(rs[[col]]) & as.character(rs[[col]]) == scope[[col]]
  }
  mask
}

#' Stage 5: run numeric, unit, media, and ToxVal harmonization
#'
#' @param state State list from [stage_review()].
#' @inheritParams curate_headless
#' @return The state with `harmonize`, `harmonization_refs`,
#'   `harmonization_runtime_result`, `toxval_output`, `harmonize_audit`, and
#'   `detection_results` added. When `harmonize = FALSE`, the harmonization flag
#'   and identity policy are retained.
#' @export
stage_harmonize <- function(
  state,
  harmonize = FALSE,
  unit_map = NULL,
  unit_map_snapshot = NULL,
  corrections = NULL,
  media_map = NULL,
  media_map_snapshot = NULL,
  media = NULL,
  source_name = NULL,
  toxval_identity_mode = c("lookup", "accepted")
) {
  toxval_identity_mode <- match.arg(toxval_identity_mode)
  state$toxval_identity_mode <- toxval_identity_mode
  state$harmonize <- isTRUE(harmonize)
  if (!state$harmonize) {
    return(state)
  }

  message("[headless] Running harmonization pipeline...")

  if (!is.null(unit_map_snapshot)) {
    if (!is.null(unit_map)) {
      stop("curate_headless: provide either unit_map or unit_map_snapshot, not both.", call. = FALSE)
    }
    unit_map <- reconstruct_unit_map_snapshot(unit_map_snapshot)
  }
  if (!is.null(media_map_snapshot)) {
    if (!is.null(media_map)) {
      stop("curate_headless: provide either media_map or media_map_snapshot, not both.", call. = FALSE)
    }
    media_map <- reconstruct_media_map_snapshot(media_map_snapshot)
  }

  harmonization_refs <- resolve_harmonization_references(
    unit_map = unit_map,
    corrections = corrections,
    media_map = media_map,
    reference_lists = state$reference_lists
  )

  runtime_result <- run_harmonization_runtime(
    input_data = state$resolution_state,
    tag_map = state$merged_tags,
    unit_map = harmonization_refs$unit_map,
    corrections = harmonization_refs$corrections,
    media_map = harmonization_refs$media_map,
    media = media,
    source_name = source_name %||% tools::file_path_sans_ext(basename(state$input_path)),
    toxval_identity_mode = toxval_identity_mode
  )

  # Advance the replay baseline to the harmonized stage too, so an exported
  # workbook diffs review edits against a like-staged baseline (see the
  # matching logic in mod_harmonize).
  baseline <- state$script_baseline_state
  if (!is.null(baseline) && nrow(baseline) == nrow(runtime_result$data)) {
    harmonized_baseline <- runtime_result$data
    for (col in intersect(review_override_columns(), names(harmonized_baseline))) {
      harmonized_baseline[[col]] <- if (col %in% names(baseline)) {
        baseline[[col]]
      } else {
        empty_review_override_column(col, nrow(harmonized_baseline))
      }
    }
    state$script_baseline_state <- harmonized_baseline
  }

  state$harmonization_refs <- harmonization_refs
  state$harmonization_runtime_result <- runtime_result
  state$resolution_state <- runtime_result$data
  state$toxval_output <- runtime_result$toxval_output
  state$harmonize_audit <- runtime_result$harmonize_audit
  state$detection_results <- runtime_result$detection_results

  message(sprintf(
    "[headless] ToxVal schema: %d rows x %d columns",
    nrow(state$toxval_output),
    ncol(state$toxval_output)
  ))
  state
}

curation_output_paths <- function(output_path, harmonize, format) {
  base <- sub("\\.xlsx$", "", output_path, ignore.case = TRUE)
  paths <- list(xlsx = output_path)
  if (isTRUE(harmonize)) {
    if (format %in% c("parquet", "both")) {
      paths$parquet <- paste0(base, "_toxval.parquet")
    }
    if (format %in% c("csv", "both")) paths$csv <- paste0(base, "_toxval.csv")
  }
  paths
}

#' Stage 6: write outputs and build the result list
#'
#' @param state State list from [stage_harmonize()].
#' @inheritParams curate_headless
#' @return The list documented under the [curate_headless()] return value.
#' @export
stage_export <- function(state, output_path = NULL, format = "parquet", write_files = TRUE) {
  if (write_files) {
    if (isTRUE(state$unmatched_group)) {
      stop("Unmatched review_group. Check the current group keys before exporting.", call. = FALSE)
    }
    sheets <- build_export_sheets(
      raw = state$raw_df,
      resolution_state = state$resolution_state,
      consensus_summary = state$consensus_summary,
      cleaning_audit = state$cleaning_result$audit_trail,
      reference_lists = state$reference_lists,
      column_tags = state$merged_tags,
      detection = state$detection,
      file_info = state$file_info,
      enrichment_cache = state$enrichment_cache,
      detected_data = state$clean_data,
      cleaned_data = state$cleaning_result$cleaned_data,
      toxval_output = state$toxval_output,
      harmonize_audit = state$harmonize_audit,
      site_manifest = state$site_manifest,
      site_alias_map = state$site_alias_map,
      script_baseline_state = state$script_baseline_state,
      media_map = if (isTRUE(state$harmonize)) state$harmonization_refs$media_map else NULL,
      media_results = state$harmonization_runtime_result$media_results,
      method_results = state$harmonization_runtime_result$method_results,
      ignored_identifier_cols = state$ignored_identifier_cols %||% character(),
      review_decision_evidence = state$review_decision_evidence,
      identity_decisions = state$identity_decisions,
      candidate_validation = state$candidate_validation,
      review_reconciliation = state$review_reconciliation,
      candidate_review = state$candidate_review,
      source_identifier_evidence = state$source_identifier_evidence,
      identifier_diagnostics = state$identifier_diagnostics,
      toxval_identity_mode = state$toxval_identity_mode %||% "lookup",
      cleaning_steps = state$cleaning_steps
    )

    fs::dir_create(dirname(output_path), recurse = TRUE)
    write_curation_output(output_path, "xlsx", sheets = sheets)
    message(sprintf("[headless] Output written to: %s", output_path))

    paths <- curation_output_paths(output_path, state$harmonize, format)
    if (!is.null(paths$parquet)) {
      write_curation_output(paths$parquet, "parquet", toxval_tibble = state$toxval_output)
      message(sprintf("[headless] Parquet written: %s", basename(paths$parquet)))
    }
    if (!is.null(paths$csv)) {
      write_curation_output(paths$csv, "csv", toxval_tibble = state$toxval_output)
      message(sprintf("[headless] CSV written: %s", basename(paths$csv)))
    }
  }

  if (isTRUE(state$harmonize)) {
    runtime <- state$harmonization_runtime_result
    invisible(list(
      data = state$toxval_output,
      audit_trail = state$cleaning_result$audit_trail,
      harmonize_audit = state$harmonize_audit,
      harmonize_results = runtime$harmonize_results,
      media_results = runtime$media_results,
      method_results = runtime$method_results,
      duration_results = runtime$duration_results,
      date_results = runtime$date_results,
      detection = state$detection_results,
      detection_results = state$detection_results,
      row_data = state$resolution_state,
      identity_state = identity_review_state(state$resolution_state),
      review_reconciliation = state$review_reconciliation,
      candidate_review = state$candidate_review,
      review_decision_evidence = state$review_decision_evidence
    ))
  } else {
    invisible(list(
      data = state$resolution_state,
      audit_trail = state$cleaning_result$audit_trail,
      source_identifier_evidence = state$source_identifier_evidence,
      identifier_diagnostics = state$identifier_diagnostics
    ))
  }
}


# Existing imported/replayed flags still receive honest missing-baseline reports.
effective_review_flags <- function(df, name_col, cas_col, explicit = NULL, scope_cols = character()) {
  flags <- init_resolution_state(df)
  idx <- which(!is.na(flags$row_flag))
  if (!length(idx)) {
    return(explicit)
  }
  inferred <- data.frame(
    name = as.character(flags[[name_col]][idx]),
    casrn = if (!is.na(cas_col)) as.character(flags[[cas_col]][idx]) else NA_character_,
    flag = flags$row_flag[idx],
    reason = flags$row_flag_reason[idx],
    stringsAsFactors = FALSE
  )
  if (!is.null(explicit) && NROW(explicit)) {
    covered <- rep(FALSE, nrow(inferred))
    for (i in seq_len(NROW(explicit))) {
      cas <- if ("casrn" %in% names(explicit)) explicit$casrn[i] else NA_character_
      narrow <- decision_scope(explicit, i, scope_cols)
      in_scope <- rep(TRUE, length(idx))
      for (col in names(narrow)) {
        in_scope <- in_scope & as.character(df[[col]][idx]) %in% narrow[[col]]
      }
      covered <- covered |
        (in_scope &
          !is.na(inferred$name) &
          inferred$name == explicit$name[i] &
          (is.na(cas) | !nzchar(cas) | (!is.na(inferred$casrn) & inferred$casrn == cas)))
    }
    inferred <- inferred[!covered, , drop = FALSE]
  }
  dplyr::bind_rows(explicit, unique(inferred))
}
