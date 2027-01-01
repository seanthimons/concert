# One supervised R process at a time per Shiny host process. Waiting sessions
# retain their own request. The queue itself only holds unique ticket names.
.curation_queue <- new.env(parent = emptyenv())
.curation_queue$waiting <- character()

curation_message <- function(text) {
  key <- Sys.getenv("ctx_api_key")
  if (nzchar(key)) {
    text <- gsub(key, "[redacted]", text, fixed = TRUE)
  }
  text
}

curation_worker_entry <- function(directory) {
  status <- list(stage = "Starting curation...")
  progress <- function(stage, message) {
    if (stage == "checkpoint") {
      status$counts <<- message
    } else {
      status$stage <<- message
    }
    write_curation_rds(status, file.path(directory, "progress.rds"))
  }
  tryCatch(
    {
      job <- readRDS(file.path(directory, "request.rds"))
      result <- compute_curation_job(job, progress)
      saveRDS(result, file.path(directory, "answer.rds"), compress = FALSE)
      list(ok = TRUE)
    },
    error = function(e) list(ok = FALSE, message = curation_message(conditionMessage(e)))
  )
}

launch_curation_worker <- function(job, directory) {
  # callr only needs the path. Large requests and answers are uncompressed
  # in the session's private directory, removed on completion or disconnect.
  saveRDS(job, file.path(directory, "request.rds"), compress = FALSE)
  path <- getNamespaceInfo(asNamespace("concert"), "path")
  source <- if (file.exists(file.path(path, "R", "curation_worker.R"))) path
  callr::r_bg(
    function(directory, source) {
      if (!is.null(source)) {
        pkgload::load_all(
          source,
          helpers = FALSE,
          export_all = FALSE,
          attach_testthat = FALSE,
          compile = FALSE,
          quiet = TRUE
        )
      }
      utils::getFromNamespace("curation_worker_entry", "concert")(directory)
    },
    list(directory, source),
    user_profile = FALSE,
    system_profile = FALSE,
    cmdargs = c("--slave", "--vanilla"),
    supervise = TRUE,
    stdout = NULL,
    stderr = NULL
  )
}

curation_progress_text <- function(counts) {
  if (is.null(counts)) {
    return(NULL)
  }
  sprintf("Saved evidence for %d of %d rows (%d confirmed answers).", counts$covered, counts$total, counts$confirmed)
}

# Both modules use the same controller. Only this session can publish its
# own ticket, and only after a process has exited and returned a full answer.
curation_controller <- function(store, session) {
  root <- session$rootScope()
  if (!is.null(root$userData$curation)) {
    return(root$userData$curation)
  }
  scratch <- tempfile("concert-curation-")
  current <- NULL
  process <- NULL
  ticket <- NULL
  store$curation_busy <- FALSE

  release <- function() {
    if (!is.null(process) && process$is_alive()) {
      process$kill()
      process$wait(1500L)
    }
    .curation_queue$waiting <- setdiff(.curation_queue$waiting, ticket)
    if (!is.null(ticket)) {
      unlink(ticket, recursive = TRUE, expand = FALSE)
    }
    process <<- current <<- ticket <<- NULL
    store$curation_busy <- FALSE
  }

  cancel <- function() {
    if (is.null(current)) {
      return(invisible(NULL))
    }
    release()
    store$curation_status <- "cancelled"
  }
  root$onSessionEnded(function() {
    if (!is.null(current)) {
      release()
    }
    unlink(scratch, recursive = TRUE, expand = FALSE)
  })

  fail <- function(e) {
    release()
    store$curation_status <- "failed"
    store$curation_error <- curation_message(conditionMessage(e))
    notify_user(paste("Curation failed:", store$curation_error), type = "error", duration = NULL)
  }

  advance <- function() {
    if (!identical(.curation_queue$waiting[1L], ticket)) {
      return(invisible(NULL))
    }
    if (is.null(process)) {
      if (!identical(current$request$before, curation_job_state(store))) {
        stop("The source, settings or review changed while queued. Run curation again.")
      }
      store$curation_status <- "Starting curation..."
      process <<- launch_curation_worker(current$request$job, ticket)
    }
    path <- file.path(ticket, "progress.rds")
    if (file.exists(path)) {
      progress <- readRDS(path)
      store$curation_status <- progress$stage
      store$curation_counts <- progress$counts
    }
    if (process$is_alive()) {
      return(invisible(NULL))
    }
    result <- tryCatch(process$get_result(), error = function(e) {
      stop("The curation worker stopped unexpectedly. Resume from the last checkpoint.", call. = FALSE)
    })
    if (!isTRUE(result$ok)) {
      stop(result$message, call. = FALSE)
    }
    answer <- readRDS(file.path(ticket, "answer.rds"))
    notices <- commit_curation_job(store, current$request, answer)
    complete <- current$complete
    release()
    if (!isTRUE(answer$incomplete)) {
      store$pending_search <- NULL
    } else if (!is.null(store$project)) {
      # A successful partial review can commit its own source checkpoint.
      # Use that exact revision, even if a second reviewer has moved on.
      store$pending_search$head <- store$project_view$head
    }
    store$curation_status <- "completed"
    for (msg in notices) {
      notify_user(curation_message(msg$message), type = msg$type, duration = msg$duration)
    }
    # A follow-up such as Unicode QC can fail independently of the review
    # that was already verified and published above.
    if (!is.null(complete)) {
      tryCatch(complete(), error = function(e) {
        notify_user(
          paste("Curation finished, but a follow-up step failed:", curation_message(conditionMessage(e))),
          type = "warning",
          duration = NULL
        )
      })
    }
  }

  shiny::observe(
    {
      if (isTRUE(store$curation_busy)) {
        shiny::isolate(tryCatch(advance(), error = fail))
        if (isTRUE(store$curation_busy)) shiny::invalidateLater(200L, root)
      }
    },
    domain = root
  )

  submit <- function(retry = NULL, complete = NULL, resume = FALSE) {
    if (!is.null(current)) {
      notify_user("This session already has a curation run.", type = "warning")
      return(invisible(NULL))
    }
    fs::dir_create(scratch, mode = "0700")
    request <- prepare_curation_job(store, retry, scratch)
    pending <- list(
      signature = request$job$signature,
      rows = retry$rows,
      tags = retry$tags,
      head = request$job$dispatch$head
    )
    if (resume && !identical(pending, store$pending_search)) {
      stop("The project, source, tags or search settings changed. Start a new run.", call. = FALSE)
    }
    ticket <<- tempfile("job-", tmpdir = scratch)
    fs::dir_create(ticket, mode = "0700")
    current <<- list(request = request, complete = complete)
    .curation_queue$waiting <- c(.curation_queue$waiting, ticket)
    store$pending_search <- pending
    store$curation_error <- NULL
    store$curation_counts <- NULL
    store$curation_status <- "Queued for curation..."
    store$curation_busy <- TRUE
    invisible(NULL)
  }
  root$userData$curation <- list(submit = submit, cancel = cancel)
  root$userData$curation
}

curation_progress_ui <- function(store, session, selected = FALSE) {
  pending <- store$pending_search
  if (selected != !is.null(pending$rows)) {
    return(NULL)
  }
  status <- store$curation_status
  counts <- curation_progress_text(store$curation_counts)
  if (isTRUE(store$curation_busy)) {
    return(shiny::tags$div(
      class = "mt-3 small",
      role = "status",
      shiny::tags$span(class = "spinner-border spinner-border-sm me-2"),
      status,
      counts,
      shiny::actionButton(session$ns("cancel_curation"), "Stop curation", class = "btn-sm btn-outline-danger ms-2")
    ))
  }
  issue <- switch(
    status %||% "",
    failed = store$curation_error,
    cancelled = "Curation stopped.",
    completed = if (!is.null(pending)) "Some lookups are still missing."
  )
  if (!is.null(pending)) {
    return(shiny::tags$div(
      class = "mt-3 alert alert-warning small",
      role = "status",
      issue,
      counts,
      shiny::actionButton(
        session$ns("resume_curation"),
        if (selected) "Resume selected rows" else "Resume curation",
        class = "btn-sm btn-primary ms-2"
      )
    ))
  }
  if (identical(status, "completed")) {
    shiny::tags$div(
      class = "mt-3 alert alert-success small",
      bsicons::bs_icon("check-circle"),
      " Pipeline completed successfully!"
    )
  }
}
