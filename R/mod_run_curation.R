# Run Curation Module
# Curation execution with progress tracking and statistics

# Replay scoped decisions only after comparing the fresh automated evidence.
# The GUI lookup projection is safe to reconstruct only when that evidence is
# unchanged; otherwise it could conceal a changed consensus from the reviewer.
reapply_curation_identity_decisions <- function(df, prior_baseline, baseline, prior_state, decisions) {
  messages <- character()
  for (decision in decisions %||% list()) {
    outcome <- tryCatch(
      {
        if (is.null(prior_baseline)) {
          stop("The earlier automated baseline is missing.", call. = FALSE)
        }
        reviewed_row <- gui_identity_row(prior_state, decision$selector)
        if (
          !identical(
            as.character(identity_col(prior_state, "identity_decision_fingerprint")[reviewed_row]),
            identity_evidence_fingerprint(prior_state, reviewed_row)
          )
        ) {
          stop("The earlier source decision is stale.", call. = FALSE)
        }
        old_row <- gui_identity_row(prior_baseline, decision$selector)
        new_row <- gui_identity_row(baseline, decision$selector)
        if (
          !identical(
            identity_evidence_fingerprint(prior_baseline, old_row),
            identity_evidence_fingerprint(baseline, new_row)
          )
        ) {
          stop("Automated source or identity evidence changed.", call. = FALSE)
        }
        apply_identity_decisions(list(resolution_state = df), list(decision))$resolution_state
      },
      error = function(e) e
    )
    if (inherits(outcome, "error")) {
      messages <- c(
        messages,
        paste(
          "Source decision was not re-applied:",
          conditionMessage(outcome),
          "Review the current evidence before accepting this source."
        )
      )
      # Keep the prior decision visible as stale, without copying source content,
      # lookup results, candidates or validation over the fresh automated result.
      old_row <- tryCatch(gui_identity_row(prior_state, decision$selector), error = function(e) NULL)
      lineage <- decision$selector[intersect(
        c("original_row_id", "multi_analyte_part_index"),
        names(decision$selector)
      )]
      matches <- rep(length(lineage) > 0L, nrow(df))
      for (col in names(lineage)) {
        if (!col %in% names(df)) {
          matches[] <- FALSE
          break
        }
        value <- lineage[[col]]
        matches <- matches & if (is.na(value)) is.na(df[[col]]) else !is.na(df[[col]]) & df[[col]] == value
      }
      if (!is.null(old_row)) {
        for (col in intersect(
          c(
            "identity_scope",
            "identity_conflict",
            "identity_scope_reviewed",
            "identity_decision_fingerprint",
            "identity_decision_record"
          ),
          names(prior_state)
        )) {
          if (!col %in% names(df)) {
            df[[col]] <- if (is.logical(prior_state[[col]])) FALSE else NA_character_
          }
          df[[col]][matches] <- prior_state[[col]][old_row]
        }
        df$identity_scope_reviewed[matches] <- TRUE
        df$identity_decision_fingerprint[matches] <- NA_character_
      }
    } else {
      df <- outcome
    }
  }
  list(resolution_state = df, messages = messages)
}

#' Run Curation Module - UI
#'
#' @param id Module namespace ID
#'
#' @return UI elements for run curation tab
#' @export
mod_run_curation_ui <- function(id) {
  ns <- NS(id)

  tagList(
    # Content when tags are applied
    conditionalPanel(
      condition = paste0("output['", ns("tags_applied"), "']"),

      div(
        class = "alert alert-info",
        uiOutput(ns("curation_summary"))
      ),

      shinyjs::disabled(
        actionButton(
          ns("run_curation"),
          "Start Curation",
          class = "btn-success btn-lg mt-3",
          icon = icon("play")
        )
      ),

      uiOutput(ns("curation_progress"))
    ),

    # Empty state when tags not applied
    conditionalPanel(
      condition = paste0("!output['", ns("tags_applied"), "']"),
      div(
        class = "text-center text-muted py-5",
        bsicons::bs_icon("tags", size = "3em"),
        h4("No columns tagged yet"),
        p("Go to the Tag Columns tab and assign column types first.")
      )
    )
  )
}

#' Run Curation Module - Server
#'
#' @param id Module namespace ID
#' @param data_store Reactive values store from main app
#' @param on_curation_complete Callback function to execute after curation completes (for navigation)
#'
#' @return Reactive list with curation_completed indicator
#' @export
mod_run_curation_server <- function(id, data_store, on_curation_complete = NULL) {
  moduleServer(id, function(input, output, session) {
    controller <- curation_controller(data_store, session)

    # Curation summary
    output$curation_summary <- renderUI({
      req(data_store$column_tags)

      col_tags <- data_store$column_tags
      name_count <- sum(col_tags == "Name")
      cas_count <- sum(col_tags == "CASRN")
      other_count <- sum(col_tags == "Other")
      synonym_count <- sum(col_tags == "Synonym")

      # API key check
      has_api_key <- Sys.getenv("ctx_api_key") != ""
      api_status <- if (has_api_key) {
        tags$span(class = "badge bg-success", "API Key Configured")
      } else {
        tags$span(class = "badge bg-danger", "API Key Missing")
      }

      tagList(
        p(strong("Tagged Columns:")),
        tags$ul(
          tags$li(paste(name_count, "Chemical Name column(s)")),
          tags$li(paste(cas_count, "CASRN column(s)")),
          if (other_count > 0) tags$li(paste(other_count, "Other column(s)")),
          if (synonym_count > 0) tags$li(paste(synonym_count, "Synonym list column(s)"))
        ),

        # Dedup preview
        if (!is.null(data_store$dedup_preview)) {
          tagList(
            p(strong("Deduplication Preview:")),
            tags$ul(
              tags$li(paste(data_store$dedup_preview$n_names, "unique chemical names to look up")),
              tags$li(paste(data_store$dedup_preview$n_cas, "unique CAS numbers to validate"))
            )
          )
        },

        # API key status
        p(strong("API Status:"), " ", api_status)
      )
    })

    # Enable/disable Start Curation button based on prerequisites
    observe({
      has_tags <- !is.null(data_store$column_tags) && length(data_store$column_tags) > 0
      has_api_key <- Sys.getenv("ctx_api_key") != ""

      if (has_tags && has_api_key && !isTRUE(data_store$curation_busy)) {
        shinyjs::enable("run_curation")
      } else {
        shinyjs::disable("run_curation")
      }
    })

    # Run curation button
    start <- function(resume = FALSE) {
      req(data_store$clean, data_store$column_tags)

      # Check for ComptoxR API key
      if (Sys.getenv("ctx_api_key") == "") {
        notify_user(
          "ComptoxR API key not set. Please set 'ctx_api_key' environment variable and restart R session.",
          type = "error",
          duration = NULL
        )
        return()
      }

      # Check if there are Name or CASRN columns tagged
      has_name <- any(data_store$column_tags == "Name")
      has_cas <- any(data_store$column_tags == "CASRN")
      has_source <- any(data_store$column_tags == "DTXSID")

      if (!has_name && !has_cas && !has_source) {
        notify_user(
          "Please tag at least one column as 'Chemical Name' or 'CASRN' before running curation.",
          type = "warning",
          duration = 5
        )
        return()
      }

      tryCatch(
        controller$submit(complete = on_curation_complete, resume = resume),
        error = function(e) notify_user(conditionMessage(e), type = "error", duration = NULL)
      )
    }

    observeEvent(input$run_curation, start())
    observeEvent(input$resume_curation, {
      req(!is.null(data_store$pending_search), is.null(data_store$pending_search$rows))
      start(resume = TRUE)
    })
    observeEvent(input$cancel_curation, controller$cancel())
    output$curation_progress <- renderUI(curation_progress_ui(data_store, session))

    # Tags applied indicator (mirrors tag module's state check)
    output$tags_applied <- reactive({
      !is.null(data_store$column_tags) && length(data_store$column_tags) > 0
    })
    outputOptions(output, "tags_applied", suspendWhenHidden = FALSE)

    # Curation completed indicator
    output$curation_completed <- reactive({
      !is.null(data_store$curation_status) && data_store$curation_status == "completed"
    })
    outputOptions(output, "curation_completed", suspendWhenHidden = FALSE)

    # Return reactive list
    return(list(
      curation_completed = reactive({
        !is.null(data_store$curation_status) && data_store$curation_status == "completed"
      })
    ))
  })
}
