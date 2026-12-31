# Scoped by the two headless entry points. Keep failures out of the shared
# chemical cache, including requests skipped after repeated transport errors.
lookup_session <- function(offline, strict) {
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
enrichment_response <- function(ids, request) {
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
