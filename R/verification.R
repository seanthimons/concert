# Scoped by the two headless entry points. Keep failures out of the shared
# chemical cache, including requests skipped after repeated transport errors.
lookup_session <- function(offline, strict, pipeline = FALSE) {
  stopifnot(
    is.logical(offline),
    length(offline) == 1L,
    !is.na(offline),
    is.logical(strict),
    length(strict) == 1L,
    !is.na(strict)
  )
  session <- new.env(parent = emptyenv())
  session$offline <- offline
  session$strict <- strict
  session$pipeline <- pipeline
  session$retry <- new.env(parent = emptyenv())
  session
}

offline_search <- function() isTRUE(getOption("concert.lookup_session")$offline)

lookup_paused <- function(service) {
  session <- getOption("concert.lookup_session")
  offline_search() || isTRUE(session[[service]] >= 2L)
}

service_response <- function(service, unavailable) {
  session <- getOption("concert.lookup_session")
  if (!is.null(session)) {
    session[[service]] <- if (unavailable) (session[[service]] %||% 0L) + 1L else 0L
  }
}

require_online <- function() {
  if (offline_search()) stop("Network lookup disabled in offline mode.", call. = FALSE)
}

queue_retry <- function(lookup, queries) {
  retry <- getOption("concert.lookup_session")$retry
  if (!is.null(retry) && length(queries)) retry[[lookup]] <- union(retry[[lookup]], as.character(queries))
}

recovery_queue <- function(state) {
  queue_retry("enrichment", state$enrichment_failed)
  retry <- getOption("concert.lookup_session")$retry
  lookups <- sort(names(retry))
  # Older run caches retain counts but may have no individual query keys.
  missing <- setdiff(state$search_failures$lookup, lookups)
  keys <- mget(lookups, envir = retry)
  tibble::tibble(
    lookup = c(rep(lookups, lengths(keys)), missing, character()),
    query = c(unlist(keys, use.names = FALSE), rep(NA_character_, length(missing)), character())
  )
}

verify_search <- function(recovery, path = NULL) {
  check_curation_checkpoint()
  if (!is.null(path) && (nrow(recovery) || file.exists(path))) {
    fs::dir_create(dirname(path))
    readr::write_csv(recovery, path, na = "")
  }
  if (nrow(recovery) && isTRUE(getOption("concert.lookup_session")$strict)) {
    stop(errorCondition(
      "Search verification incomplete. Export blocked. Retry after restoring service.",
      class = "concert_verification_error",
      recovery = recovery
    ))
  }
}

# ComptoxR can return a partial or empty table after warning about dropped
# chunks. Keep the successful rows and retry only IDs still unanswered.
enrichment_response <- function(ids, request, source) {
  if (is.null(getOption("concert.curation_checkpoint"))) {
    return(fetch_enrichment(ids, request(ids)))
  }
  saved <- checkpoint_read(source, ids)
  batches <- checkpoint_groups(setdiff(ids, saved$queried))
  blocks <- vector("list", length(batches))
  failed <- vector("list", length(batches))
  for (i in seq_along(batches)) {
    batch <- batches[[i]]
    response <- fetch_enrichment(batch, request(batch))
    rows <- response$rows
    if (inherits(rows, "error") || (NROW(rows) && !"dtxsid" %in% names(rows))) {
      failed[[i]] <- batch
      next
    }
    failed[[i]] <- response$failed
    if (NROW(rows)) {
      rows <- rows[rows$dtxsid %in% batch, , drop = FALSE]
      rows$.query <- rows$dtxsid
      blocks[[i]] <- rows
    }
    checkpoint_answers(source, setdiff(batch, response$failed), rows)
  }
  rows <- do.call(bind_lookup_rows, c(list(saved$rows), blocks))
  if (NROW(rows)) {
    rows <- rows[order(match(rows$.query, ids)), , drop = FALSE]
    rows$.query <- NULL
  }
  list(rows = rows, failed = as.character(unlist(failed, use.names = FALSE)))
}

fetch_enrichment <- function(ids, request) {
  dropped <- FALSE
  raw <- tryCatch(
    {
      require_online()
      withCallingHandlers(suppressMessages(request), warning = function(w) {
        if (is_dropped_chunk_warning(w)) dropped <<- TRUE
      })
    },
    error = identity
  )
  if (inherits(raw, "error")) {
    message("[enrich] Lookup failed: ", conditionMessage(raw))
  }
  failed <- if (dropped) setdiff(ids, raw[["dtxsid"]]) else character()
  list(rows = raw, failed = failed)
}
