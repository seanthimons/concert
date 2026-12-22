# Share lookup results across projects. Remote services are keyed by endpoint,
# local WQX distances by their dictionary and distance algorithm.
chemical_cache_path <- function(source, context = NULL) {
  root <- getOption("concert.chemical_cache", tools::R_user_dir("concert", "cache"))
  if (identical(root, FALSE)) {
    return(NULL)
  }
  if (is.null(context)) {
    key <- switch(source, pubchem = "pubchem_burl", resolver = , structure_parents = "chemi_burl", "ctx_burl")
    context <- getOption(paste0("ComptoxR.", key), Sys.getenv(key))
  }
  file.path(root, "chemicals-v1", paste0(source, "-", digest::digest(context), ".rds"))
}

read_chemical_cache <- function(path, queries = NULL) {
  empty <- list(queried = character(), rows = NULL)
  if (is.null(path) || (!is.null(queries) && !length(queries)) || !file.exists(path)) {
    return(empty)
  }
  if (!is.null(queries) && isTRUE(.lookup_cache$refresh)) {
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
checkpoint_chemicals <- function(path, queried, rows) {
  if (is.null(path) || !length(queried)) {
    return(invisible(NULL))
  }
  tryCatch(
    {
      dir <- dirname(path)
      if (!dir.exists(dir)) {
        dir.create(dir, recursive = TRUE, mode = "0700", showWarnings = FALSE)
      }
      lock <- paste0(path, ".lock")
      if (!dir.create(lock, showWarnings = FALSE)) {
        message("[chemical cache] Cannot acquire writer lock. Skipping checkpoint.")
        return(invisible(NULL))
      }
      on.exit(unlink(lock, recursive = TRUE), add = TRUE)
      old <- read_chemical_cache(path)
      keep <- old$rows
      if (!is.null(keep)) {
        keep <- keep[!keep$.query %in% queried, , drop = FALSE]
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
