# The records POST removes components shared by different salts. Keep
# individual GETs, reusing one pool across bounded windows of work.
chemi_standardizations <- function(
  smiles,
  workflows,
  endpoint = ComptoxR::chemi_server(url_only = TRUE),
  parse_components = chemi_components,
  files = NULL,
  refresh = FALSE,
  single = NULL
) {
  # Keep transformations independent of the input DTXSID. One file per
  # validated reply allows a worker to publish without a shared writer lock.
  unanswered <- simpleError("Unanswered Chemi standardization")
  answers <- rep(list(unanswered), length(smiles))
  if (length(files) && refresh) {
    # A failed refresh must not resurrect an earlier transformation on retry.
    unlink(files, expand = FALSE)
  } else if (length(files)) {
    for (i in which(file.exists(files))) {
      answers[[i]] <- tryCatch(parse_components(readRDS(files[i])), error = identity)
    }
  }
  pending <- which(vapply(answers, inherits, logical(1), "error"))
  if (!length(pending)) {
    return(answers)
  }
  save_answer <- function(i) {
    if (!length(files) || inherits(answers[[i]], "error")) {
      return(invisible(NULL))
    }
    tmp <- tempfile(tmpdir = dirname(files[i]))
    on.exit(unlink(tmp))
    tryCatch(
      {
        saveRDS(answers[[i]], tmp, compress = FALSE)
        fs::file_move(tmp, files[i])
      },
      error = function(e) message("[desalt] Checkpoint skipped: ", conditionMessage(e))
    )
  }
  if (!is.null(single)) {
    for (i in pending) {
      answers[[i]] <- tryCatch(parse_components(single(smiles[i], workflows[i])), error = identity)
      save_answer(i)
    }
    return(answers)
  }
  rejected <- logical(length(smiles))
  width <- 2L
  pool <- curl::new_pool(total_con = width, host_con = width, multiplex = FALSE)
  req <- httr2::request(endpoint) |>
    httr2::req_url_path("/api/stdizer")
  pause <- 0
  queue <- function(i) {
    force(i)
    url <- httr2::req_url_query(req, workflow = workflows[i], smiles = smiles[i])$url
    handle <- curl::new_handle(url = url, timeout = 60, followlocation = FALSE)
    curl::handle_setheaders(handle, Accept = "application/json")
    curl::multi_add(
      handle,
      pool = pool,
      fail = function(message) NULL,
      done = function(response) {
        if (response$status_code == 429L) {
          # A long or date-based Retry-After defers remaining requests to the next run.
          delay <- if (length(response$headers)) curl::parse_headers_list(response$headers)[["retry-after"]]
          seconds <- suppressWarnings(as.numeric(delay %||% 1))
          pause <<- if (is.finite(seconds)) max(pause, seconds, 1) else Inf
        }
        if (response$status_code != 200L) {
          rejected[i] <<- response$status_code %in% c(400L, 413L, 422L)
          return(NULL)
        }
        answers[[i]] <<- tryCatch(parse_components(response$content), error = identity)
      }
    )
  }
  for (window in split(pending, ceiling(seq_along(pending) / 16L))) {
    lapply(window, queue)
    curl::multi_run(pool = pool)
    failed <- vapply(answers[window], inherits, logical(1), "error")
    if (length(files)) {
      lapply(window[!failed], save_answer)
    }
    if (all(failed & !rejected[window]) || pause > 5 || window[length(window)] == pending[length(pending)]) {
      break
    }
    if (pause > 0) {
      Sys.sleep(pause)
      pause <- 0
    }
    next_width <- if (any(failed)) max(1L, width %/% 2L) else min(4L, width * 2L)
    if (next_width != width) {
      width <- next_width
      curl::multi_set(total_con = width, host_con = width, multiplex = FALSE, pool = pool)
    }
  }
  answers
}

# Only the worker's own completed transformations are published by the worker.
# Database handles, parent classification and review stay in the main process.
concurrent_chemi <- function(smiles, workflows, review, files = NULL, refresh = FALSE) {
  parser <- chemi_components
  environment(parser) <- baseenv()
  worker <- tryCatch(
    callr::r_bg(
      chemi_standardizations,
      args = list(smiles, workflows, ComptoxR::chemi_server(url_only = TRUE), parser, files, refresh),
      user_profile = FALSE,
      supervise = TRUE
    ),
    error = function(e) NULL
  )
  if (!is.null(worker)) {
    on.exit(if (worker$is_alive()) worker$kill(), add = TRUE)
    message(sprintf("[desalt] Standardizing %d structures alongside PubChem", length(smiles)))
    force(review)
    worker$wait()
    results <- tryCatch(worker$get_result(), error = function(e) NULL)
    if (length(results) == length(smiles)) return(results)
  }
  force(review)
  message("[desalt] Background standardization unavailable, continuing sequentially")
  chemi_standardizations(smiles, workflows, files = files, refresh = refresh)
}

# Only an explicit empty array means no parent. Do not cache error
# objects, partial component records or non-JSON responses as negatives.
chemi_components <- function(content) {
  components <- if (is.raw(content)) jsonlite::parse_json(rawToChar(content), simplifyVector = FALSE) else content
  # The small-request client can decode JSON null as logical NA.
  if (is.list(components) && is.null(names(components)) && !is.raw(content)) {
    components <- lapply(components, function(x) {
      if (!is.list(x)) {
        return(x)
      }
      for (key in intersect(names(x), c("sid", "smiles", "name", "casrn"))) {
        if (identical(x[[key]], NA)) x[[key]] <- NA_character_
      }
      x
    })
  }
  valid <- function(x) {
    if (!is.list(x) || is.null(names(x))) {
      return(FALSE)
    }
    scalar <- function(value) is.character(value) && length(value) == 1L && !is.na(value) && nzchar(value)
    fields <- x[intersect(names(x), c("sid", "smiles", "name", "casrn"))]
    all(vapply(fields, function(value) is.null(value) || (is.character(value) && length(value) == 1L), logical(1))) &&
      (scalar(x$sid) || scalar(x$smiles))
  }
  if (!is.list(components) || !is.null(names(components)) || !all(vapply(components, valid, logical(1)))) {
    stop("Invalid Chemi standardization response.")
  }
  components
}

# Private run cache when sharing is disabled. Hash the full input including
# workflow, since the same structure can have two different parents.
chemi_checkpoints <- function(smiles, workflows, run_path) {
  shared <- chemical_cache_path("structure_parents")
  if (isTRUE(attr(shared, "private"))) {
    shared <- NULL
  }
  if (is.null(shared) && is.null(run_path)) {
    return(NULL)
  }
  root <- file.path(dirname(shared %||% run_path), "chemi-transforms-v1")
  if (
    !dir.exists(root) && !dir.create(root, recursive = TRUE, mode = "0700", showWarnings = FALSE) && !dir.exists(root)
  ) {
    return(NULL)
  }
  endpoint <- ComptoxR::chemi_server(url_only = TRUE)
  key <- vapply(
    seq_along(smiles),
    function(i) {
      digest::digest(list(endpoint, workflows[[i]], smiles[[i]]), algo = "sha256")
    },
    character(1)
  )
  file.path(root, paste0(key, ".rds"))
}
