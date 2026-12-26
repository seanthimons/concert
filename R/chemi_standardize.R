# The records POST removes components shared by different salts. Keep
# individual GETs, reusing one pool across bounded windows of work.
chemi_standardizations <- function(
  smiles,
  workflows,
  endpoint = ComptoxR::chemi_server(url_only = TRUE),
  parse_components = chemi_components
) {
  width <- 2L
  pool <- curl::new_pool(total_con = width, host_con = width, multiplex = FALSE)
  req <- httr2::request(endpoint) |>
    httr2::req_url_path("/api/stdizer")
  unanswered <- simpleError("Unanswered Chemi standardization")
  answers <- rep(list(unanswered), length(smiles))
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
          seconds <- suppressWarnings(as.numeric(if (is.null(delay)) 1 else delay))
          pause <<- if (is.finite(seconds)) max(pause, seconds, 1) else Inf
        }
        if (response$status_code != 200L) {
          return(NULL)
        }
        answers[[i]] <<- tryCatch(parse_components(response$content), error = identity)
      }
    )
  }
  for (window in split(seq_along(smiles), ceiling(seq_along(smiles) / 16L))) {
    lapply(window, queue)
    curl::multi_run(pool = pool)
    failed <- vapply(answers[window], inherits, logical(1), "error")
    if (all(failed) || pause > 5 || max(window) == length(smiles)) {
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

# The worker receives only the HTTP inputs and parser. Keep DuckDB handles,
# cache writes and review decisions in the main session.
concurrent_chemi <- function(smiles, workflows, review) {
  parser <- chemi_components
  environment(parser) <- baseenv()
  worker <- tryCatch(
    callr::r_bg(
      chemi_standardizations,
      args = list(smiles, workflows, ComptoxR::chemi_server(url_only = TRUE), parser),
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
  chemi_standardizations(smiles, workflows)
}

# Only an explicit empty array means no parent. Do not cache error
# objects, partial component records or non-JSON responses as negatives.
chemi_components <- function(content) {
  components <- jsonlite::parse_json(rawToChar(content), simplifyVector = FALSE)
  valid <- function(x) {
    if (!is.list(x) || is.null(names(x))) {
      return(FALSE)
    }
    scalar <- function(value) is.character(value) && length(value) == 1L && nzchar(value)
    fields <- x[intersect(names(x), c("sid", "smiles", "name", "casrn"))]
    all(vapply(fields, function(value) is.null(value) || (is.character(value) && length(value) == 1L), logical(1))) &&
      (scalar(x$sid) || scalar(x$smiles))
  }
  if (!is.list(components) || !is.null(names(components)) || !all(vapply(components, valid, logical(1)))) {
    stop("Invalid Chemi standardization response.")
  }
  components
}
