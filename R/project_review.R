# An ordinary session has no project. The optional local workflow supplies
# callbacks without requiring SQLite or opening a project on package load.
project_tag_map <- function(store) {
  combine_tag_maps(store$column_tags, store$numeric_tags, store$metadata_tags, store$study_type_tags)
}

# Capture the predecessor before ingest/search. A run must never adopt a
# snapshot or reviewer edit that happened while it was computing.
project_dispatch <- function(project, input) {
  if (is.null(project)) {
    return(NULL)
  }
  list(head = project$head(), sha256 = digest::digest(file = input, algo = "sha256"))
}

restore_project_review <- function(store, refresh = FALSE, dispatch = NULL, prepare = FALSE) {
  if (is.null(store$project)) {
    return(invisible(NULL))
  }
  if (is.null(store$script_baseline_state) || is.null(store$file_info$datapath)) {
    stop("Run curation on the project source before restoring a review.", call. = FALSE)
  }
  replay <- if (prepare) store$project$preview else store$project$review
  state <- replay(
    list(
      input_path = store$file_info$datapath,
      project_dispatch = dispatch,
      file_info = store$file_info,
      clean_data = store$clean,
      detection = store$detection,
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

check_project_review <- function(store, expected = store$project_view$head) {
  if (!is.null(store$project)) {
    current <- tryCatch(store$project$head(), error = conditionMessage)
    if (is.character(current) || !identical(expected, current)) {
      message <- if (is.character(current)) current else "Stale project. Reload the current review first."
      notify_user(message, type = "error", duration = NULL)
      shiny::req(FALSE)
    }
  }
  invisible(TRUE)
}

# Shiny serves the temporary file only after the content callback succeeds.
# Do not hold a writer lock during a download or release a superseded review.
review_download_handler <- function(store, filename, content) {
  shiny::downloadHandler(filename, function(file) {
    expected <- store$project_view$head
    check_project_review(store, expected)
    value <- content(file)
    check_project_review(store, expected)
    invisible(value)
  })
}

save_project_review <- function(store, fields, reason, review = NULL) {
  if (is.null(store$project)) {
    return(TRUE)
  }
  tryCatch(
    {
      store$project_view <- store$project$save(store$project_view, fields, reason, store$resolution_state, review)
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

# Keep the ordinary entry points identical outside an explicitly attached
# project. A second review ledger must never silently override SQLite.
session_review <- function(state, ..., on_identity_drift = "stop") {
  project <- getOption("concert.local_project")
  if (is.null(project)) {
    return(stage_review(state, ..., on_identity_drift = on_identity_drift))
  }
  check_project_inputs(list(...))
  project$review_headless(state, on_identity_drift)
}

check_project_inputs <- function(args) {
  fields <- c(
    "review_overrides",
    "review_picks",
    "row_flags",
    "review_decision_evidence",
    "candidate_validation",
    "identity_decisions",
    "identity_ledger_path"
  )
  if (isTRUE(args$accept_suggestions) || any(lengths(args[intersect(fields, names(args))]) > 0L)) {
    stop("Import review decisions into the project before replay. Remove the separate review inputs.", call. = FALSE)
  }
}

session_harmonize <- function(state, ...) {
  project <- getOption("concert.local_project")
  if (is.null(project)) {
    return(stage_harmonize(state, ...))
  }
  project$harmonize(state, ...)
}

# Standalone replay scripts use the original portable override format. Flag
# keys include original lineage and source content, including split children.
project_replay_overrides <- function(view) {
  flags <- view$fields$flags
  overrides <- view$fields$review_overrides
  if (!NROW(flags)) {
    return(overrides)
  }
  fields <- c("row_flag", "row_flag_reason")
  keys <- setdiff(names(flags), fields)
  signatures <- lapply(seq_len(nrow(flags)), function(i) row_signature(flags, i, keys))
  updates <- new_review_override_spec(
    rep(fields, each = nrow(flags)),
    c(as.list(flags$row_flag), as.list(flags$row_flag_reason)),
    rep(signatures, length(fields)),
    NULL
  )
  if (is.null(overrides)) {
    return(updates)
  }
  dplyr::bind_rows(overrides, updates)
}
