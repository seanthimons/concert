# Keep the global deduplication and resolution plan intact. Checkpoint only
# verified responses, keyed by the queries they answered, not slices of the
# resolved table. Splits, repeated chemicals and ties can span any batch.
curation_signature <- function(cleaned, original, tags, ignored, settings, detection = NULL, input = NULL) {
  source <- if (length(input) == 1L && file.exists(input)) digest::digest(file = input, algo = "sha256")
  layout <- detection[intersect(names(detection), c("sheet", "header_rows", "header_row", "data_start_row"))]
  digest::digest(
    list(
      "curation-batches-v1",
      as.character(utils::packageVersion("concert")),
      comptoxr_cache_version(),
      identity_policy_version(),
      ctx_endpoint_key(),
      chemi_endpoint_key(),
      local_structure_version(),
      cichem_version(),
      local_tie_version(),
      pubchem_snapshot(),
      getOption("concert.pubchem_evidence"),
      getOption("ComptoxR.pubchem_burl", Sys.getenv("pubchem_burl")),
      unname(tools::md5sum(file.path(resolve_curation_reference_cache_dir(), "wqx_dictionary.rds"))),
      source,
      layout,
      cleaned,
      original,
      tags,
      ignored %||% character(),
      settings
    ),
    "sha256"
  )
}

# A caller without SQLite can opt into recovery with the existing per-dataset
# cache_dir. Each closed RDS is published by a same-directory rename. A kill
# during serialization leaves only a temporary file, never a readable batch.
open_file_search <- function(directory, key, reset) {
  path <- file.path(directory, "checkpoints", key)
  if (reset && dir.exists(path)) {
    unlink(path, recursive = TRUE, expand = FALSE)
  }
  fs::dir_create(path, recurse = TRUE, mode = "0700")
  files <- list.files(path, pattern = "^[0-9]+-[0-9a-f]+[.]batch$", full.names = TRUE)
  sequence <- seq_along(files)
  batches <- lapply(sequence, function(i) {
    name <- sprintf("%09d-%s.batch", i, digest::digest(file = files[i], algo = "sha256"))
    if (!identical(basename(files[i]), name)) {
      stop("Invalid curation checkpoint. Use refresh_cache to restart.")
    }
    record <- readRDS(files[i])
    if (!identical(record$key, key)) {
      stop("Unexpected curation checkpoint.")
    }
    record$batch
  })
  count <- length(files)
  append <- function(batch) {
    temp <- tempfile(tmpdir = path)
    on.exit(unlink(temp, expand = FALSE))
    saveRDS(list(key = key, batch = batch), temp, compress = FALSE, version = 3L)
    name <- sprintf("%09d-%s.batch", count + 1L, digest::digest(file = temp, algo = "sha256"))
    if (!file.rename(temp, file.path(path, name))) {
      stop("Could not save curation checkpoint.")
    }
    count <<- count + 1L
  }
  list(batches = batches, append = append)
}

checkpoint_width <- function() {
  n <- getOption("concert.checkpoint_rows", 200L)
  if (length(n) != 1L || !is.numeric(n) || !is.finite(n) || n < 1 || n != floor(n)) {
    stop("concert.checkpoint_rows must be a positive integer.", call. = FALSE)
  }
  as.integer(min(n, 200L))
}

checkpoint_groups <- function(keys) {
  if (!length(keys)) {
    return(list())
  }
  width <- getOption("concert.curation_checkpoint")$width
  if (is.null(width) || length(keys) <= width) {
    return(list(keys))
  }
  split(keys, ceiling(seq_along(keys) / width))
}

checkpoint_batch_size <- function(maximum) {
  min(maximum, getOption("concert.curation_checkpoint")$width %||% maximum)
}

open_curation_checkpoint <- function(
  signature,
  nrows,
  project = NULL,
  directory = NULL,
  reset = FALSE,
  progress = NULL
) {
  backend <- if (!is.null(project$open_search)) {
    project$open_search(signature, reset)
  } else {
    open_file_search(directory, signature, reset)
  }
  state <- new.env(parent = emptyenv())
  state$streams <- new.env(parent = emptyenv())
  state$width <- checkpoint_width()
  state$append <- backend$append
  state$progress <- progress
  state$total <- nrows
  for (batch in backend$batches) {
    remember_batch(state, batch)
  }
  state
}

# Count each cleaned occurrence at most once. A single confirmed answer
# can cover many rows, and a row can require several independent lookups.
track_checkpoint_rows <- function(plan, cleaned, tags) {
  state <- getOption("concert.curation_checkpoint")
  if (is.null(state)) {
    return(invisible(NULL))
  }
  keys <- plan$dedup_key_map
  keys <- keys[!keys$row_idx %in% plan$skipped_rows & !is.na(keys$dedup_key), ]
  cas <- keys$tag_type == "CASRN"
  if (any(cas)) {
    keys$dedup_key[cas] <- as.character(as_cas(keys$dedup_key[cas]))
  }
  state$row_keys <- split(keys$row_idx, keys$dedup_key)
  cols <- names(tags)[unlist(tags) %in% "DTXSID"]
  ids <- unlist(lapply(cleaned[cols], normalize_source_dtxsid), use.names = FALSE)
  state$source_keys <- if (length(ids)) split(rep(seq_len(nrow(cleaned)), length(cols)), ids) else list()
  state$covered <- rep(FALSE, state$total)
  for (source in ls(state$streams)) {
    cover_checkpoint_rows(state, source, state$streams[[source]]$queried)
  }
}

cover_checkpoint_rows <- function(state, source, keys) {
  if (is.null(state$covered)) {
    return(invisible(NULL))
  }
  index <- if (source == "source_identifier") {
    state$source_keys
  } else if (startsWith(source, "search_equal_bulk-") || source == "starts_with") {
    state$row_keys
  } else {
    return(invisible(NULL))
  }
  rows <- unlist(index[keys], use.names = FALSE)
  state$covered[rows] <- TRUE
}

remember_batch <- function(state, batch) {
  source <- batch$source
  entry <- state$streams[[source]]
  entry$queried <- c(entry$queried, batch$queried)
  if (NROW(batch$rows)) {
    entry$blocks <- c(entry$blocks, list(batch$rows))
  }
  state$streams[[source]] <- entry
  state$last <- batch$progress
}

checkpoint_answers <- function(source, queries, rows) {
  state <- getOption("concert.curation_checkpoint")
  if (is.null(state) || !length(queries)) {
    return(invisible(NULL))
  }
  pending <- setdiff(queries, state$streams[[source]]$queried)
  if (!length(pending)) {
    return(invisible(NULL))
  }
  by_key <- if (NROW(rows)) match(rows$.query, pending)
  for (index in split(seq_along(pending), ceiling(seq_along(pending) / state$width))) {
    keys <- pending[index]
    block <- if (length(by_key)) rows[by_key %in% index, , drop = FALSE]
    cover_checkpoint_rows(state, source, keys)
    progress <- list(
      total = state$total,
      covered = sum(state$covered),
      confirmed = (state$last$confirmed %||% 0L) + length(keys),
      stage = sub("-[a-f0-9]+[.]rds$", "", source)
    )
    batch <- list(source = source, queried = keys, rows = block, progress = progress)
    # The pipeline degrades network failures into reviewable rows. A storage
    # failure must still surface at the enclosing job boundary.
    tryCatch(state$append(batch), error = function(e) {
      state$error <- e
      stop(e)
    })
    remember_batch(state, batch)
    if (!is.null(state$progress)) state$progress(progress)
  }
  invisible(NULL)
}

checkpoint_read <- function(source, queries) {
  entry <- getOption("concert.curation_checkpoint")$streams[[source]]
  answered <- intersect(queries, entry$queried)
  blocks <- lapply(entry$blocks, function(x) x[x$.query %in% answered, , drop = FALSE])
  list(queried = answered, rows = if (length(blocks)) do.call(bind_lookup_rows, blocks))
}

check_curation_checkpoint <- function() {
  error <- getOption("concert.curation_checkpoint")$error
  if (!is.null(error)) stop(error)
}

# Preserve the existing RDS formats. These accelerators are disposable.
# Closed files are replaced only after the complete serialization succeeds.
write_curation_rds <- function(value, path) {
  tmp <- tempfile(tmpdir = dirname(path))
  on.exit(unlink(tmp, expand = FALSE))
  saveRDS(value, tmp)
  if (!file.rename(tmp, path)) stop("Could not update curation cache.", call. = FALSE)
}

read_curation_rds <- function(path) {
  tryCatch(readRDS(path), error = function(e) {
    message("[headless] Ignoring unreadable cache: ", basename(path))
    NULL
  })
}
