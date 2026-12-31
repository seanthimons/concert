# Share lookup results across projects. Remote services are keyed by endpoint,
# local WQX distances by their dictionary and distance algorithm.
chemical_cache_path <- function(source, context = NULL) {
  root <- getOption("concert.chemical_cache", tools::R_user_dir("concert", "cache"))
  if (isTRUE(root)) {
    root <- tools::R_user_dir("concert", "cache")
  }
  private <- identical(root, FALSE)
  if (private && is.null(getOption("concert.curation_checkpoint"))) {
    return(NULL)
  }
  if (is.null(context)) {
    key <- switch(source, pubchem = "pubchem_burl", resolver = , structure_parents = "chemi_burl", "ctx_burl")
    context <- getOption(paste0("ComptoxR.", key), Sys.getenv(key))
  }
  name <- paste0(source, "-", digest::digest(context), ".rds")
  if (private) {
    return(structure(name, private = TRUE))
  }
  file.path(root, "chemicals-v1", name)
}

read_chemical_cache <- function(path, queries = NULL, refresh = .lookup_cache$refresh, require_echo = FALSE) {
  if (is.null(path) || is.null(queries) || is.null(getOption("concert.curation_checkpoint"))) {
    return(read_shared_chemicals(path, queries, refresh))
  }
  source <- basename(path)
  saved <- checkpoint_read(source, queries)
  shared <- read_shared_chemicals(path, setdiff(queries, saved$queried), refresh)
  # Older bulk-name stores considered an omitted reply a negative. Do not
  # reserve its journal key before the retry receives an actual response.
  if (require_echo) {
    shared$queried <- intersect(shared$queried, shared$rows$.query)
  }
  if (length(shared$queried)) {
    checkpoint_answers(source, shared$queried, shared$rows)
    saved$queried <- c(saved$queried, shared$queried)
    if (NROW(shared$rows)) saved$rows <- bind_lookup_rows(saved$rows, shared$rows)
  }
  saved
}

read_shared_chemicals <- function(path, queries, refresh) {
  if (isTRUE(attr(path, "private"))) {
    return(list(queried = character(), rows = NULL))
  }
  store <- getOption("concert.lookup_store")
  if (!is.null(store)) {
    return(store$read_chemical_cache(path, queries, refresh))
  }
  empty <- list(queried = character(), rows = NULL)
  if (is.null(path) || (!is.null(queries) && !length(queries)) || !file.exists(path)) {
    return(empty)
  }
  if (!is.null(queries) && isTRUE(refresh)) {
    # Invalidate only requested keys before dispatch, including interrupted refreshes.
    checkpoint_chemicals(path, character(), NULL, invalidate = queries)
    return(empty)
  }
  stored <- tryCatch(readRDS(path), error = function(e) NULL)
  if (!is.list(stored) || !is.character(stored$queried) || (!is.null(stored$rows) && !is.data.frame(stored$rows))) {
    return(empty)
  }
  if (!is.null(queries)) {
    stored$queried <- intersect(queries, stored$queried)
    if (!is.null(stored$rows)) stored$rows <- stored$rows[stored$rows$.query %in% stored$queried, , drop = FALSE]
  }
  stored
}

# Merge just this response under a short writer lock. A busy or read-only
# cache must never prevent a search. Readers see only completed checkpoints.
checkpoint_chemicals <- function(path, queried, rows, invalidate = character()) {
  if (!is.null(path)) {
    checkpoint_answers(basename(path), queried, rows)
  }
  if (isTRUE(attr(path, "private"))) {
    return(invisible(NULL))
  }
  store <- getOption("concert.lookup_store")
  if (!is.null(store)) {
    return(store$checkpoint_chemicals(path, queried, rows, invalidate))
  }
  if (is.null(path) || (!length(queried) && !length(invalidate))) {
    return(invisible(NULL))
  }
  tryCatch(
    {
      dir <- dirname(path)
      if (!dir.exists(dir)) {
        dir.create(dir, recursive = TRUE, mode = "0700", showWarnings = FALSE)
      }
      lock <- paste0(path, ".lock")
      # Only a local read/merge/rename holds this directory. A crash can
      # leave it behind. Retire old empty locks without removing a new owner.
      if (dir.exists(lock) && isTRUE(file.mtime(lock) < Sys.time() - 3600)) {
        stale <- tempfile("abandoned-", tmpdir = dir)
        if (!length(list.files(lock, all.files = TRUE, no.. = TRUE)) && file.rename(lock, stale)) {
          unlink(stale, recursive = TRUE)
        }
      }
      if (!dir.create(lock, showWarnings = FALSE)) {
        message("[chemical cache] Cannot acquire writer lock. Skipping checkpoint.")
        return(invisible(NULL))
      }
      on.exit(unlink(lock, recursive = TRUE), add = TRUE)
      old <- read_shared_chemicals(path, NULL, FALSE)
      if (length(invalidate)) {
        if (!any(old$queried %in% invalidate)) {
          return(invisible(NULL))
        }
        old$queried <- setdiff(old$queried, invalidate)
      }
      keep <- old$rows
      if (!is.null(keep)) {
        keep <- keep[!keep$.query %in% c(queried, invalidate), , drop = FALSE]
      }
      if (!is.null(rows)) {
        rows <- rows[rows$.query %in% queried, , drop = FALSE]
      }
      combined <- list(
        queried = union(old$queried, queried),
        rows = if (NROW(keep) || NROW(rows)) bind_lookup_rows(keep, rows)
      )
      tmp <- tempfile(tmpdir = dir)
      on.exit(unlink(tmp), add = TRUE)
      saveRDS(combined, tmp, compress = FALSE)
      fs::file_move(tmp, path)
    },
    error = function(e) message("[chemical cache] Checkpoint skipped: ", conditionMessage(e))
  )
  invisible(NULL)
}

chemi_endpoint_key <- function() {
  digest::digest(ComptoxR::chemi_server(url_only = TRUE))
}
