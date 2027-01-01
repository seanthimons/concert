# Only the parent keeps the reactive store, callbacks and the displayed review.
# Keep the original objects here for the final comparison (copy on modify).
curation_job_state <- function(store) {
  fields <- c(
    "file_info",
    "detection",
    "clean",
    "cleaned_data",
    "column_tags",
    "numeric_tags",
    "metadata_tags",
    "study_type_tags",
    "ignored_identifier_cols",
    "wqx_threshold",
    "starts_with",
    "pubchem",
    "desalt",
    "script_baseline_state",
    "resolution_state",
    "identity_decisions",
    "review_decision_evidence",
    "candidate_validation",
    "project_view",
    "source_identifier_evidence",
    "enrichment_cache",
    "enrichment_failed",
    "priority_order",
    "unit_map_working",
    "corrections_working",
    "media_map_working",
    "toxval_output",
    "harmonize_results_stale"
  )
  stats::setNames(lapply(fields, function(field) store[[field]]), fields)
}

curation_job_options <- function() {
  names <- c(
    "ComptoxR.ctx_burl",
    "ComptoxR.chemi_burl",
    "ComptoxR.pubchem_burl",
    "ComptoxR.dsstox_path",
    "concert.checkpoint_rows",
    "concert.chemical_cache",
    "concert.cichem_path",
    "concert.ctx_concurrency",
    "concert.envharmonizer_cache",
    "concert.local_name_ties",
    "concert.pubchem_evidence",
    "concert.pubchem_path"
  )
  values <- stats::setNames(lapply(names, getOption), names)
  plain <- function(x) {
    if (is.object(x)) {
      return(FALSE)
    }
    if (is.list(x)) {
      return(all(vapply(x, plain, logical(1))))
    }
    is.null(x) || is.atomic(x)
  }
  if (!all(vapply(values, plain, logical(1)))) {
    stop("Worker options must be plain values.", call. = FALSE)
  }
  values
}

prepare_curation_job <- function(store, retry = NULL, directory = NULL) {
  dispatch <- project_dispatch(store$project, store$file_info$datapath)
  settings <- curation_job_options()
  before <- curation_job_state(store)
  data <- before[c(
    "clean",
    "cleaned_data",
    "file_info",
    "detection",
    "column_tags",
    "numeric_tags",
    "metadata_tags",
    "study_type_tags",
    "ignored_identifier_cols",
    "wqx_threshold",
    "starts_with",
    "pubchem",
    "desalt",
    "enrichment_cache"
  )]
  if (is.null(dispatch) && is.null(retry)) {
    history <- c("script_baseline_state", "resolution_state", "identity_decisions")
    data[history] <- before[history]
  }
  if (!is.null(retry)) {
    data$cleaned_data <- retry$input$clean_data
    data$column_tags <- retry$tags
  }
  if (length(before$enrichment_failed) && NROW(data$enrichment_cache)) {
    data$enrichment_cache <- data$enrichment_cache[!data$enrichment_cache$dtxsid %in% before$enrichment_failed, ]
  }
  source <- curation_input(data)
  signature <- curation_signature(
    source$clean_data,
    source$original_data,
    data$column_tags,
    data$ignored_identifier_cols,
    data[c("wqx_threshold", "starts_with", "pubchem", "desalt")],
    data$detection,
    data$file_info$datapath
  )
  job <- list(
    data = data,
    signature = signature,
    selected = !is.null(retry),
    dispatch = dispatch,
    project = store$project$worker,
    directory = directory,
    lookup = getOption("concert.lookup_store")$worker,
    options = settings,
    offline = offline_search(),
    strict = isTRUE(getOption("concert.lookup_session")$strict)
  )
  if (!is.null(store$project) && is.null(job$project)) {
    stop("Reopen this project with the current project adapter.", call. = FALSE)
  }
  list(before = before, retry = retry, job = job)
}

# Reopen optional SQLite stores in the process that uses them. No connection
# or callback is serialized, including on a selected-row run.
compute_curation_job <- function(job, progress) {
  previous <- options(job$options)
  on.exit(options(previous), add = TRUE)
  resources <- list(
    concert.lookup_session = lookup_session(job$offline, job$strict, pipeline = TRUE),
    concert.lookup_store = NULL,
    concert.local_project = NULL,
    concert.curation_checkpoint = NULL,
    concert.dsstox_install = FALSE
  )
  old <- options(resources)
  on.exit(options(old), add = TRUE)
  data <- job$data
  if (!is.null(job$project) || !is.null(job$lookup)) {
    adapter <- new.env(parent = baseenv())
    sys.source(system.file("scripts", "curation_project.R", package = "concert", mustWork = TRUE), adapter)
    if (!is.null(job$lookup)) {
      cache <- adapter$open_sqlite_store(job$lookup$path, "cache")
      on.exit(DBI::dbDisconnect(cache), add = TRUE)
      options(concert.lookup_store = adapter$lookup_methods(cache, job$lookup$allow_bypass))
    }
    if (!is.null(job$project)) {
      ref <- job$project
      p <- adapter$open_curation_project(ref$path, ref$source, ref$actor)
      on.exit(adapter$close_curation_project(p), add = TRUE)
      if (!identical(p$id, ref$id)) {
        stop("The project changed since submission.")
      }
      data$project <- adapter$with_curation_project(p, getOption("concert.local_project"))
      if (!identical(data$project$head(), job$dispatch$head)) stop("Stale project. Run curation again.")
    }
  }

  source <- curation_input(data)
  if (!is.null(data$project) || !is.null(job$directory)) {
    checkpoint <- open_curation_checkpoint(
      job$signature,
      nrow(source$clean_data),
      data$project,
      job$directory,
      progress = function(counts) progress("checkpoint", counts)
    )
    options(concert.curation_checkpoint = checkpoint)
    if (!is.null(checkpoint$last)) progress("checkpoint", checkpoint$last)
  }
  answer <- run_curation_job(data, source, job, progress)
  check_curation_checkpoint()
  answer$signature <- job$signature
  answer
}

# Build a complete replacement off-screen. Any project replay is read-only
# until the parent confirms that this submission can still be applied.
run_curation_job <- function(data_store, source, job, progress_callback) {
  notices <- list()
  notice <- function(message, type = "message", duration = NULL) {
    notices[[length(notices) + 1L]] <<- list(message = message, type = type, duration = duration)
  }
  original_data <- source$original_data
  input_data <- source$clean_data
  progress_callback("search", "Searching chemical identifiers...")

  pipeline_result <- run_curation_pipeline(
    clean_data = input_data,
    column_tags = data_store$column_tags,
    progress_callback = progress_callback,
    dedup_only = FALSE,
    wqx_threshold = data_store$wqx_threshold %||% 0.85,
    starts_with = isTRUE(data_store$starts_with),
    pubchem = isTRUE(data_store$pubchem),
    desalt = isTRUE(data_store$desalt),
    original_data = original_data,
    ignored_identifier_cols = data_store$ignored_identifier_cols %||% character()
  )

  degraded <- search_failure_message(
    search_failure_summary(pipeline_result),
    "Re-run curation once the CompTox API recovers."
  )
  if (!is.null(degraded)) {
    notice(degraded, type = "warning", duration = NULL)
  }

  progress_callback("enrichment", "Enriching candidates...")
  if (job$selected) {
    post <- postprocess_curation_candidates(
      pipeline_result$results,
      data_store$column_tags,
      enrichment_cache = data_store$enrichment_cache,
      synonym_queries = attr(pipeline_result, "synonym_queries")
    )
    return(list(
      result = pipeline_result,
      post = post,
      notices = notices,
      incomplete = !is.null(degraded) || length(post$enrichment_failed) > 0L
    ))
  }
  # Keep both the displayed review and its project view intact until
  # enrichment, replay and the final freshness check have succeeded.
  candidate <- new.env(parent = emptyenv())
  inputs <- c(
    "project",
    "file_info",
    "detection",
    "clean",
    "column_tags",
    "numeric_tags",
    "metadata_tags",
    "study_type_tags"
  )
  for (key in inputs) {
    candidate[[key]] <- data_store[[key]]
  }
  candidate$enrichment_cache <- data_store$enrichment_cache
  candidate$enrichment_failed <- character()
  candidate$consensus_data <- pipeline_result$results
  candidate$source_identifier_evidence <- pipeline_result$source_identifier_evidence
  candidate$identifier_diagnostics <- pipeline_result$identifier_diagnostics
  synonym_diagnostics <- pipeline_result$synonym_diagnostics
  if (!is.null(synonym_diagnostics) && nrow(synonym_diagnostics) > 0) {
    notice(
      paste(synonym_diagnostics$column, "-", synonym_diagnostics$message, collapse = "\n"),
      type = "warning",
      duration = NULL
    )
  }
  candidate$consensus_summary <- pipeline_result$consensus_summary
  candidate$resolution_state <- pipeline_result$results
  candidate$dtxsid_cols <- find_dtxsid_cols(pipeline_result$results)
  candidate$priority_order <- candidate$dtxsid_cols
  candidate$review_visible_cols <- NULL
  candidate$qc_results <- NULL

  # Store in curation_results for backward compatibility with Review tab
  candidate$curation_results <- pipeline_result$results

  # Generate backward-compatible report from new summaries
  candidate$curation_report <- list(
    total_rows = nrow(pipeline_result$results),
    cas_columns = sum(candidate$column_tags == "CASRN"),
    name_columns = sum(candidate$column_tags == "Name"),
    cas_validated = pipeline_result$search_summary$n_cas_valid,
    cas_invalid = pipeline_result$dedup_summary$n_cas - pipeline_result$search_summary$n_cas_valid,
    names_exact_match = pipeline_result$search_summary$n_exact,
    names_fuzzy_match = pipeline_result$search_summary$n_starts_with,
    names_no_match = pipeline_result$search_summary$n_miss
  )

  # --- Enrichment: auto-trigger after curation ---
  enriched <- tryCatch(
    {
      postprocess_result <- postprocess_curation_candidates(
        resolution_state = candidate$resolution_state,
        column_tags = candidate$column_tags,
        dtxsid_cols = candidate$dtxsid_cols,
        enrichment_cache = candidate$enrichment_cache,
        synonym_queries = attr(pipeline_result, "synonym_queries")
      )

      candidate$resolution_state <- postprocess_result$resolution_state
      candidate$enrichment_cache <- postprocess_result$enrichment_cache
      candidate$enrichment_failed <- postprocess_result$enrichment_failed
      candidate$consensus_summary <- postprocess_result$consensus_summary

      if (postprocess_result$n_dtxsids > 0) {
        if (postprocess_result$n_failed > 0) {
          notice(
            sprintf(
              "Enrichment: %d of %d DTXSIDs enriched (%d failed)",
              postprocess_result$n_enriched,
              postprocess_result$n_total,
              postprocess_result$n_failed
            ),
            type = "warning",
            duration = 8
          )
        } else {
          notice(
            sprintf(
              "Enrichment complete: %d of %d DTXSIDs enriched",
              postprocess_result$n_enriched,
              postprocess_result$n_total
            ),
            type = "message",
            duration = 5
          )
        }
      }
      TRUE
    },
    error = function(e) {
      log_condition("post-curation enrichment", e, level = "warning")
      warning(sprintf("[enrich] Enrichment failed: %s", e$message))
      notice(
        paste("Enrichment failed (curation results still valid):", e$message),
        type = "warning",
        duration = 8
      )
      FALSE
    }
  )

  candidate$script_baseline_state <- candidate$resolution_state

  progress_callback("review", "Replaying review decisions...")

  candidate$curation_results <- candidate$consensus_data <- candidate$resolution_state
  if (is.null(data_store$project)) {
    reapply_saved_review(candidate, data_store, notice)
  }
  restore_project_review(candidate, dispatch = job$dispatch, prepare = TRUE)
  # Show tier breakdown notification
  notification_msg <- sprintf(
    "Search complete: %d exact, %d CAS, %d WQX, %d starts-with, %d no match",
    pipeline_result$search_summary$n_exact,
    pipeline_result$search_summary$n_cas_valid,
    pipeline_result$search_summary$n_wqx,
    pipeline_result$search_summary$n_starts_with,
    pipeline_result$search_summary$n_miss
  )

  notice(
    notification_msg,
    type = "message",
    duration = 8
  )
  list(
    fields = as.list(candidate)[setdiff(names(candidate), inputs)],
    notices = notices,
    incomplete = !enriched || !is.null(degraded) || length(candidate$enrichment_failed) > 0L
  )
}

# Local projects use their authoritative decision log instead. For a plain
# session, preserve scoped decisions and flags from the previous display.
reapply_saved_review <- function(candidate, data_store, notice) {
  # Guard against clobbering imported/manual review corrections on a
  # re-run: capture them as content-matched overrides so they can be
  # re-applied to the fresh automated results below.
  prior_baseline <- data_store$script_baseline_state
  prior_state <- data_store$resolution_state
  prior_decisions <- data_store$identity_decisions %||% list()
  prior_flags <- list()
  if (!is.null(prior_state) && !is.null(prior_baseline) && "original_row_id" %in% names(prior_state)) {
    flagged <- which(
      !is.na(identity_col(prior_state, "row_flag")) |
        !is.na(identity_col(prior_state, "row_flag_reason"))
    )
    prior_flags <- vector("list", length(flagged))
    for (index in seq_along(flagged)) {
      row <- flagged[index]
      record <- tryCatch(
        list(
          selector = gui_identity_selector(prior_state, row, data_store$column_tags),
          values = as.list(prior_state[
            row,
            intersect(c("row_flag", "row_flag_reason"), names(prior_state)),
            drop = FALSE
          ])
        ),
        error = function(e) {
          notice(
            paste("Source flags could not be captured:", conditionMessage(e)),
            type = "warning",
            duration = NULL
          )
          NULL
        }
      )
      prior_flags[index] <- list(record)
    }
    prior_flags <- Filter(Negate(is.null), prior_flags)
  }
  prior_overrides <- tryCatch(
    build_review_overrides(
      prior_baseline,
      {
        projected <- gui_identity_replay_state(prior_state, prior_decisions)
        # Flags are source-scoped when lineage is available. Avoid
        # turning them into conflicting compound-wide corrections.
        if (length(prior_flags)) {
          for (col in c("row_flag", "row_flag_reason")) {
            if (col %in% names(projected)) projected[[col]] <- identity_col(prior_baseline, col)
          }
        }
        projected
      },
      tag_map = combine_tag_maps(
        data_store$column_tags,
        data_store$numeric_tags,
        data_store$metadata_tags,
        data_store$study_type_tags
      )
    ),
    error = function(e) {
      notice(
        paste(
          "Existing review corrections could not be captured:",
          conditionMessage(e),
          "Review the new results before exporting replay."
        ),
        type = "warning",
        duration = NULL
      )
      NULL
    }
  )
  # Re-apply any review corrections captured before the re-run so a
  # deliberate re-curation does not silently discard them. The pure
  # automated result stays as script_baseline_state (above) so replay
  # still diffs corrections against it.
  if (review_overrides_present(prior_overrides)) {
    reapplied <- tryCatch(
      apply_review_overrides(candidate$script_baseline_state, prior_overrides),
      error = function(e) {
        notice(
          paste("Review corrections could not be re-applied:", conditionMessage(e)),
          type = "warning",
          duration = NULL
        )
        NULL
      }
    )
    if (!is.null(reapplied)) {
      candidate$resolution_state <- reapplied
      candidate$consensus_data <- reapplied
      candidate$curation_results <- reapplied
      candidate$consensus_summary <- recalc_consensus_summary(reapplied)
      notice(
        "Re-applied existing review corrections to the new curation results.",
        type = "message",
        duration = 6
      )
    } else {
      notice(
        paste(
          "Could not re-apply existing review corrections to the new results;",
          "they were not carried over. Re-enter them or restore from an export."
        ),
        type = "warning",
        duration = 10
      )
    }
  }

  for (record in prior_flags) {
    row <- tryCatch(gui_identity_row(candidate$resolution_state, record$selector), error = function(e) {
      notice(
        paste("Source flags could not be re-applied:", conditionMessage(e)),
        type = "warning",
        duration = NULL
      )
      NULL
    })
    if (!is.null(row)) {
      for (col in names(record$values)) {
        if (!col %in% names(candidate$resolution_state)) {
          candidate$resolution_state[[col]] <- NA_character_
        }
        candidate$resolution_state[[col]][row] <- record$values[[col]]
      }
    }
  }
  candidate$consensus_data <- candidate$resolution_state
  candidate$curation_results <- candidate$resolution_state

  if (length(prior_decisions)) {
    scoped <- reapply_curation_identity_decisions(
      candidate$resolution_state,
      prior_baseline,
      candidate$script_baseline_state,
      prior_state,
      prior_decisions
    )
    candidate$resolution_state <- scoped$resolution_state
    candidate$consensus_data <- scoped$resolution_state
    candidate$curation_results <- scoped$resolution_state
    candidate$consensus_summary <- recalc_consensus_summary(scoped$resolution_state)
    for (message in scoped$messages) {
      notice(message, type = "warning", duration = NULL)
    }
  }
}

commit_curation_job <- function(store, request, answer) {
  job <- request$job
  if (
    !identical(answer$signature, job$signature) ||
      !identical(request$before, curation_job_state(store)) ||
      !identical(store$project$worker, job$project)
  ) {
    stop("The source, settings or review changed. Run curation again.", call. = FALSE)
  }
  if (!identical(job$dispatch, project_dispatch(store$project, store$file_info$datapath))) {
    stop("Stale project or input changed during curation. Run curation again.", call. = FALSE)
  }
  if (job$selected) {
    statuses <- apply_curation_retry(store, request$retry, answer$result, answer$post)
    resolved <- sum(statuses %in% c("agree", "agree_caveat", "single", "manual"))
    unresolved <- sum(statuses == "unresolvable", na.rm = TRUE)
    answer$notices <- c(
      answer$notices,
      list(list(
        message = sprintf("Re-curation complete: %d resolved, %d unresolvable", resolved, unresolved),
        type = if (unresolved > 0L) "warning" else "message",
        duration = 8
      ))
    )
  } else {
    fields <- answer$fields
    if (is.null(fields$resolution_state) || is.null(fields$script_baseline_state)) {
      stop("Incomplete curation result.", call. = FALSE)
    }
    if (!is.null(store$project)) {
      fields$project_view <- store$project$confirm(list(
        project_view = fields$project_view,
        project_dispatch = job$dispatch,
        input_path = store$file_info$datapath,
        file_info = store$file_info,
        detection = store$detection,
        tag_map = project_tag_map(store)
      ))
    }
    for (key in names(fields)) {
      store[[key]] <- fields[[key]]
    }
  }
  if (!is.null(store$toxval_output)) {
    store$toxval_output <- NULL
    store$harmonize_results_stale <- TRUE
  }
  invisible(answer$notices)
}
