# Only durable domain data belongs in a session. In particular, never persist
# a reactive store, an open project, user credentials, or a Shiny upload path.
session_sections <- function() {
  list(
    source = c("raw", "clean", "detection", "file_info", "workbook_sheets"),
    settings = c(
      "pending_search",
      "selected_columns",
      "column_tags",
      "numeric_tags",
      "metadata_tags",
      "study_type_tags",
      "ignored_identifier_cols",
      "wqx_threshold",
      "starts_with",
      "pubchem",
      "desalt",
      "activate_all_references",
      "site_context_detection",
      "site_context_candidates",
      "site_alias_map",
      "site_manifest",
      "site_context_status",
      "dedup_preview",
      "toxval_identity_mode"
    ),
    references = c("reference_lists", "unit_map_working", "corrections_working", "media_map_working"),
    cleaning = c("cleaning_steps", "cleaned_data", "cleaning_audit", "resolved_data", "review_decisions"),
    review = c(
      "resolution_state",
      "script_baseline_state",
      "consensus_summary",
      "curation_report",
      "dtxsid_cols",
      "source_identifier_evidence",
      "identifier_diagnostics",
      "review_decision_evidence",
      "review_row_flags",
      "identity_decisions",
      "candidate_validation",
      "priority_order",
      "manual_queue",
      "qc_results"
    ),
    evidence = c("enrichment_cache", "enrichment_failed", "parent_cache"),
    harmonization = c(
      "harmonize_results",
      "harmonize_audit",
      "media_results",
      "method_results",
      "duration_results",
      "date_results",
      "detection_results",
      "toxval_output",
      "numeric_correction_queue",
      "harmonize_step_mask",
      "harmonize_results_stale",
      "changed_units"
    )
  )
}

# Cleaning or expanding the source invalidates row-aligned review data. Keep
# the last verified review in its own slot until this draft passes replay.
start_project_draft <- function(store) {
  store$pending_search <- store$curation_counts <- store$curation_error <- NULL
  if (is.null(store$project)) {
    return(invisible(NULL))
  }
  sections <- session_sections()
  derived <- setdiff(sections$harmonization, c("numeric_correction_queue", "harmonize_step_mask"))
  for (field in c(
    sections$review,
    derived,
    "project_view",
    "curation_results",
    "curation_status",
    "consensus_data",
    "review_decisions",
    "selected_error_rows",
    "selected_visible_rows",
    "display_row_map"
  )) {
    store[[field]] <- NULL
  }
  store$manual_queue <- list()
  store$harmonize_results_stale <- FALSE
  store$changed_units <- character()
}

session_stage <- function(store) {
  if (!is.null(store$toxval_output) && !isTRUE(store$harmonize_results_stale)) {
    return("harmonized")
  }
  if (!is.null(store$resolution_state)) {
    return("reviewed")
  }
  if (!is.null(store$cleaned_data)) {
    return("cleaned")
  }
  if (length(project_tag_map(store))) {
    return("tagged")
  }
  "uploaded"
}

session_source <- function(info, source) {
  path <- info$datapath
  if (!identical(info$name, source) || is.null(path) || !file.exists(path)) {
    stop("Upload the original project source to save a session.", call. = FALSE)
  }
  size <- file.size(path)
  if (!is.finite(size) || size <= 0 || size > 50 * 1024^2) {
    stop("Invalid project upload size.", call. = FALSE)
  }
  bytes <- readBin(path, "raw", n = as.integer(size))
  if (length(bytes) != size) {
    stop("Could not read the whole upload.", call. = FALSE)
  }
  bytes
}

session_save <- function(store, index, slot, changed, tab, finish_draft) {
  project <- store$project
  sections <- session_sections()
  parts <- lapply(sections[intersect(names(sections), changed)], function(fields) {
    stats::setNames(lapply(fields, function(field) store[[field]]), fields)
  })
  if ("source" %in% names(parts)) {
    upload <- parts$source$file_info
    parts$source$bytes <- session_source(upload, project$source)
    parts$source$file_info$datapath <- NULL
  }
  head <- store$project_view$head %||% project$head()
  details <- list(stage = session_stage(store), tab = tab, saved = Sys.time(), search = store$pending_search$signature)
  if (
    "source" %in%
      names(parts) &&
      slot == "review" &&
      !identical(
        digest::digest(parts$source$bytes, "sha256", serialize = FALSE),
        store$project_view$fields$checkpoint$sha256
      )
  ) {
    stop("Source changed. The previous reviewed session was kept.", call. = FALSE)
  }
  project$save_session(index, slot, head, details, parts, finish_draft = finish_draft)
}

# Validate everything in a detached store before exposing even the first row.
# Restore the original bytes privately so subsequent replays have the same
# input hash even after the browser's upload and all lookup caches disappear.
session_restore <- function(project, index, slot, session) {
  item <- index[[slot]]
  parts <- project$load_session(index, slot)
  sections <- session_sections()
  if (!setequal(names(parts), names(sections)) || !identical(parts$source$file_info$name, project$source)) {
    stop("Incomplete session or unexpected project source.", call. = FALSE)
  }
  private <- tempfile("concert-session-")
  if (!dir.create(private, mode = "0700")) {
    stop("Cannot restore private upload.", call. = FALSE)
  }
  session$onSessionEnded(function() unlink(private, recursive = TRUE, expand = FALSE))
  path <- file.path(private, project$source)
  bytes <- parts$source$bytes
  parts$source$bytes <- NULL
  if (
    !is.raw(bytes) ||
      !length(bytes) ||
      length(bytes) > 50 * 1024^2 ||
      !tolower(tools::file_ext(path)) %in% c("csv", "xlsx", "xls")
  ) {
    stop("Invalid saved upload.", call. = FALSE)
  }
  writeBin(bytes, path)
  hash <- digest::digest(bytes, "sha256", serialize = FALSE)
  if (!identical(hash, digest::digest(file = path, algo = "sha256"))) {
    stop("Restored upload checksum mismatch.")
  }
  parts$source$file_info$datapath <- path
  candidate <- new.env(parent = emptyenv())
  for (section in names(sections)) {
    if (!identical(names(parts[[section]]), sections[[section]])) {
      stop("Unsupported session fields.", call. = FALSE)
    }
    list2env(parts[[section]], candidate)
  }
  candidate$prev_chemical_tags <- candidate$column_tags
  candidate$prev_numeric_tags <- candidate$numeric_tags
  candidate$project <- project
  if (!is.null(candidate$pending_search)) {
    candidate$curation_counts <- project$search_progress(candidate$pending_search$signature)
  }
  if (slot == "review") {
    view <- project$view()
    if (!identical(hash, view$fields$checkpoint$sha256) || is.null(candidate$script_baseline_state)) {
      stop("Project source changed. Reopen the original review before resuming.", call. = FALSE)
    }
    candidate$project_view <- view
    candidate$curation_results <- candidate$consensus_data <- candidate$resolution_state
    candidate$curation_status <- "completed"
    if (!identical(view$head, item$head)) {
      restore_project_review(candidate, refresh = TRUE, dispatch = list(head = view$head, sha256 = hash))
      candidate$toxval_output <- NULL
      candidate$harmonize_results_stale <- TRUE
    }
    check_project_review(candidate)
  }
  candidate
}

session_navigation <- function(store, tab, show, session) {
  visible <- c("data_preview", "detection_info", "raw_data", "tag_columns", "dataset_context")
  if (has_required_chemical_tags(store$column_tags)) {
    visible <- c(visible, "clean_data")
  }
  if (length(store$column_tags) && (!has_required_chemical_tags(store$column_tags) || !is.null(store$cleaned_data))) {
    visible <- c(visible, "run_curation_tab")
  }
  if (!is.null(store$resolution_state)) {
    visible <- c(visible, "review_results")
  }
  if (!is.null(store$resolution_state) && length(store$numeric_tags)) {
    visible <- c(visible, "harmonize_tab")
  }
  for (name in setdiff(visible, "data_preview")) {
    show(name)
  }
  if (!is.null(store$pending_search)) {
    tab <- if (is.null(store$pending_search$rows)) "run_curation_tab" else "review_results"
    if (!tab %in% visible) {
      visible <- c(visible, tab)
      show(tab)
    }
  }
  if (!length(tab) || !tab %in% visible) {
    tab <- utils::tail(visible, 1L)
  }
  bslib::nav_select("main_tabs", tab, session = session)
}

watch_project_session <- function(store, input, output, session, show) {
  project <- shiny::isolate(store$project)
  if (is.null(project$session_index)) {
    return(invisible(NULL))
  }
  report <- function(e) notify_user(conditionMessage(e), type = "error", duration = NULL)
  index <- tryCatch(project$session_index(), error = function(e) {
    report(e)
    NULL
  })
  if (is.null(index)) {
    return(invisible(NULL))
  }
  status <- shiny::reactiveVal(NULL)
  changed <- character()
  active <- NULL
  output$project_resume <- shiny::renderUI({
    if (!is.null(store$file_info)) {
      return(shiny::tags$small(status(), class = "text-muted"))
    }
    prompt <- function(slot, id) {
      item <- index[[slot]]
      if (is.null(item)) {
        return(NULL)
      }
      counts <- if (!is.null(item$details$search)) {
        tryCatch(project$search_progress(item$details$search), error = function(e) NULL)
      }
      shiny::tags$div(
        shiny::actionButton(id, paste("Resume", item$details$stage, "session"), class = "btn-outline-primary mb-2"),
        shiny::tags$small(curation_progress_text(counts))
      )
    }
    shiny::tagList(
      shiny::tags$p(class = "small", "This local project saves a private copy of the upload and your progress."),
      prompt("draft", "resume_project"),
      prompt("review", "resume_project_review")
    )
  })

  resume <- function(slot) {
    shiny::req(is.null(store$file_info), !is.null(index[[slot]]))
    tryCatch(
      {
        candidate <- session_restore(project, index, slot, session)
        store$restoring_project <- TRUE
        for (field in ls(candidate)) {
          store[[field]] <- candidate[[field]]
        }
        active <<- slot
        session_navigation(store, index[[slot]]$details$tab, show, session)
        status(paste("Resumed", session_stage(store), "session"))
      },
      error = report
    )
  }
  shiny::observeEvent(input$resume_project, resume("draft"))
  shiny::observeEvent(input$resume_project_review, resume("review"))

  # Perform one save after all cascade resets for the step have settled.
  # Moving between tabs writes just the manifest. Large unchanged sections
  # (including the upload) are never reserialized for a navigation event.
  sections <- session_sections()
  for (section in names(sections)) {
    local({
      name <- section
      shiny::observe({
        for (field in sections[[name]]) {
          store[[field]]
        }
        changed <<- union(changed, name)
      })
    })
  }
  shiny::observe({
    input$main_tabs
    store$project_view
    changed <<- union(changed, "manifest")
  })
  session$onFlushed(
    function() {
      shiny::isolate({
        if (isTRUE(store$restoring_project)) {
          store$restoring_project <- FALSE
          # Replaying a later decision changed both the review and its
          # derived files. Save them together before recording the new head.
          if (active == "draft" || identical(index[[active]]$head, store$project_view$head)) {
            changed <<- character()
          }
        }
        if (is.null(store$file_info) || is.null(store$clean)) {
          active <<- NULL
        } else if (length(changed)) {
          slot <- if (is.null(store$project_view) || is.null(store$resolution_state)) "draft" else "review"
          dirty <- if (identical(active, slot)) changed else names(sections)
          changed <<- character()
          tryCatch(
            {
              index <<- session_save(store, index, slot, dirty, input$main_tabs, identical(active, "draft"))
              active <<- slot
              status(paste("Saved", index[[slot]]$details$stage, "session locally"))
            },
            error = function(e) {
              active <<- NULL
              status("Progress could not be saved")
              report(e)
            }
          )
        }
      })
    },
    once = FALSE
  )
}
