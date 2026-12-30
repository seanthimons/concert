# An ordinary session has no project. The optional local workflow supplies
# callbacks without requiring SQLite or opening a project on package load.
project_tag_map <- function(store) {
  combine_tag_maps(store$column_tags, store$numeric_tags, store$metadata_tags, store$study_type_tags)
}

restore_project_review <- function(store, refresh = FALSE) {
  if (is.null(store$project)) {
    return(invisible(NULL))
  }
  if (is.null(store$script_baseline_state) || is.null(store$file_info$datapath)) {
    stop("Run curation on the project source before restoring a review.", call. = FALSE)
  }
  state <- store$project$review(
    list(
      input_path = store$file_info$datapath,
      file_info = store$file_info,
      clean_data = store$clean,
      tag_map = project_tag_map(store),
      merged_chemical_tags = store$column_tags,
      resolution_state = store$script_baseline_state,
      consensus_summary = store$consensus_summary,
      postprocess_candidates = TRUE,
      enrichment_cache = store$enrichment_cache,
      enrichment_failed = store$enrichment_failed
    ),
    refresh
  )
  store$resolution_state <- store$curation_results <- store$consensus_data <- state$resolution_state
  store$consensus_summary <- state$consensus_summary
  store$identity_decisions <- state$identity_decisions
  store$review_decision_evidence <- state$review_decision_evidence
  store$review_row_flags <- state$review_row_flags
  store$candidate_validation <- state$candidate_validation
  store$enrichment_cache <- state$enrichment_cache
  store$enrichment_failed <- state$enrichment_failed
  fields <- state$project_view$fields
  for (name in intersect(names(fields), c("unit_map", "corrections", "media_map"))) {
    store[[paste0(name, "_working")]] <- fields[[name]]
  }
  store$project_view <- state$project_view
  invisible(NULL)
}

watch_project_review <- function(store, session) {
  project <- getOption("concert.local_project")
  if (is.null(project)) {
    return(invisible(NULL))
  }
  store$project <- project
  head <- function() tryCatch(project$head(), error = conditionMessage)
  revision <- shiny::reactivePoll(1000L, session, head, head)
  shiny::observeEvent(revision(), {
    current <- revision()
    if (is.character(current)) {
      notify_user(current, type = "error", duration = NULL)
      return()
    }
    if (is.null(store$script_baseline_state) || identical(current, store$project_view$head)) {
      return()
    }
    refresh <- !is.null(store$project_view)
    if (refresh) {
      # An open editor was prepared against the previous revision.
      shiny::removeModal(session = session)
      store$modal_row_idx <- store$identity_modal_context <- NULL
      store$override_modal_row_idx <- store$wqx_modal_row_idx <- NULL
      store$toxval_output <- NULL
      store$harmonize_results_stale <- TRUE
    }
    tryCatch(restore_project_review(store, refresh), error = function(e) {
      notify_user(conditionMessage(e), type = "error", duration = NULL)
    })
  })
}

check_project_review <- function(store) {
  if (!is.null(store$project)) {
    current <- tryCatch(store$project$head(), error = conditionMessage)
    if (is.character(current) || !identical(store$project_view$head, current)) {
      message <- if (is.character(current)) current else "Stale project. Reload the current review first."
      notify_user(message, type = "error", duration = NULL)
      shiny::req(FALSE)
    }
  }
  invisible(TRUE)
}

save_project_review <- function(store, fields, reason, choice = NULL) {
  if (is.null(store$project)) {
    return(TRUE)
  }
  tryCatch(
    {
      store$project_view <- store$project$save(store$project_view, fields, reason, store$resolution_state, choice)
      TRUE
    },
    error = function(e) {
      notify_user(conditionMessage(e), type = "error", duration = NULL)
      FALSE
    }
  )
}

# Preserve the existing replay semantics for ordinary compound edits. Flags
# and scoped source decisions have separate, more specific selectors.
persist_review_edit <- function(store, updated, evidence = NULL, flags = FALSE) {
  if (is.null(store$project)) {
    return(TRUE)
  }
  tryCatch(
    {
      if (flags) {
        fields <- list(flags = store$project$flags(updated, store$column_tags), review_decision_evidence = evidence)
        return(save_project_review(store, fields, "Review flags"))
      }
      baseline <- store$script_baseline_state
      projected <- gui_identity_replay_state(updated, store$identity_decisions)
      for (col in intersect(c("row_flag", "row_flag_reason"), names(projected))) {
        projected[[col]] <- identity_col(baseline, col)
      }
      overrides <- build_review_overrides(baseline, projected, project_tag_map(store))
      save_project_review(store, list(review_overrides = overrides), "Review corrections")
    },
    error = function(e) {
      notify_user(conditionMessage(e), type = "error", duration = NULL)
      FALSE
    }
  )
}

save_working_map <- function(store, name, value) {
  if (!save_project_review(store, stats::setNames(list(value), name), paste("Edit", name))) {
    return(FALSE)
  }
  store[[paste0(name, "_working")]] <- value
  TRUE
}
