# Only fold ordinary ASCII names. In particular CTX interprets exactly 14
# uppercase letters as an InChIKey skeleton before looking for an exact name.
ctx_exact_names <- function(query, fetch) {
  protected <- grepl("[^ -~]|^[A-Za-z]{14}$|^[0-9-]+$|^[A-Za-z]{14}-[A-Za-z]{10}-[A-Za-z]$|^[[:alnum:]]{1,3}$", query)
  keys <- query
  keys[!protected] <- chartr("abcdefghijklmnopqrstuvwxyz", "ABCDEFGHIJKLMNOPQRSTUVWXYZ", query[!protected])
  first <- match(keys, keys)
  requested <- query[!duplicated(keys)]
  copies <- if (length(requested) != length(query)) {
    tibble::tibble(.representative = query[first], .original = query)
  }
  state <- getOption("concert.curation_checkpoint")
  if (!is.null(state)) {
    state$copies <- copies
    on.exit(state$copies <- NULL)
  }
  expand_exact_names(fetch(requested), copies)
}

expand_exact_names <- function(raw, copies) {
  if (is.null(copies) || !NROW(raw)) {
    return(raw)
  }
  echo <- grep("^search.?value$", names(raw), ignore.case = TRUE, value = TRUE)[1]
  if (is.na(echo)) {
    return(raw)
  }
  # Expand before caching so every caller sees its own spelling and order.
  expanded <- dplyr::inner_join(copies, raw, by = c(.representative = echo), relationship = "many-to-many")
  expanded[[echo]] <- expanded$.original
  expanded <- expanded[names(raw)]
  attr(expanded, "defer_retry") <- attr(raw, "defer_retry")
  expanded
}

# Keep the same transport on retry even when only one item was omitted.
ctx_cached_names <- function(values, label) {
  limit <- min(200, suppressWarnings(as.numeric(Sys.getenv("batch_limit", "200"))))
  if (!is.finite(limit) || limit < 1 || limit != floor(limit)) {
    stop("Invalid CTX batch limit.")
  }
  if (!is.null(getOption("concert.curation_checkpoint"))) {
    limit <- min(limit, checkpoint_width())
  }
  fetch <- if (length(values) > limit) {
    function(query) ctx_batch_post(query, limit)
  } else {
    ctx_single_post
  }
  cached_lookup("search_equal_bulk", values, function(query) ctx_exact_names(query, fetch), label, require_echo = TRUE)
}

# ComptoxR throws on a failed single POST but warns for a dropped batch.
# Use the same retry and failure accounting in cached_lookup for both.
ctx_single_post <- function(query) {
  dropped <- function(e) {
    if (identical(as.integer(e$status), 401L)) {
      stop(e)
    }
    if (is.null(e$status) || e$status %in% c(429, 500, 502, 503, 504)) {
      service_response("search_equal_bulk", TRUE)
      Sys.sleep(1)
    }
    warning("API request to CTX failed: ", conditionMessage(e), call. = FALSE)
    tibble::tibble()
  }
  tryCatch(
    {
      rows <- ComptoxR::ct_chemical_search_equal_bulk(query)
      service_response("search_equal_bulk", FALSE)
      rows
    },
    comptoxr_http_result_error = dropped,
    httr2_failure = dropped
  )
}

# Extract just the fields consumed by exact search. An echoed null DTXSID
# is a miss. Absent, duplicate and malformed answers need another request.
ctx_batch_rows <- function(response, queries) {
  if (!inherits(response, "httr2_response") || httr2::resp_status(response) != 200L) {
    return(NULL)
  }
  rows <- tryCatch(httr2::resp_body_json(response), error = function(e) NULL)
  if (!is.list(rows) || !length(rows) || !is.null(names(rows))) {
    return(NULL)
  }
  field <- function(key) {
    vapply(
      rows,
      function(row) {
        value <- if (is.list(row)) row[[key]]
        if (is.character(value) && length(value) == 1L) value else NA_character_
      },
      character(1)
    )
  }
  echo <- field("searchValue")
  id <- field("dtxsid")
  rank <- vapply(
    rows,
    function(row) {
      r <- if (is.list(row)) row[["rank"]]
      if (is.numeric(r) && length(r) == 1L && is.finite(r) && r >= 0 && r < .Machine$integer.max && floor(r) == r) {
        as.integer(r)
      } else {
        NA_integer_
      }
    },
    integer(1)
  )
  miss <- vapply(
    rows,
    function(row) is.list(row) && "dtxsid" %in% names(row) && is.null(row$dtxsid) && is.null(row$rank),
    logical(1)
  )
  valid <- echo %in%
    queries &
    !duplicated(echo) &
    !duplicated(echo, fromLast = TRUE) &
    (miss | (grepl("^DTXSID[0-9]+$", id) & !is.na(rank)))
  tibble::tibble(
    searchValue = echo,
    dtxsid = id,
    preferredName = field("preferredName"),
    searchName = field("searchName"),
    rank = rank
  )[valid, ]
}

ctx_batch_post <- function(query, limit) {
  if (any(grepl("[\r\n]", query))) {
    stop("CTX bulk names must each fit on one line.")
  }
  width <- getOption("concert.ctx_concurrency", 2L)
  if (length(width) != 1L || !width %in% c(1L, 2L, 4L)) {
    stop("Use 1, 2 or 4 concurrent CTX requests.")
  }
  template <- httr2::request(ComptoxR::ctx_server(url_only = TRUE)) |>
    httr2::req_url_path_append("chemical/search/equal/") |>
    httr2::req_headers("x-api-key" = ComptoxR::api_token("ctx"), Accept = "application/json", .redact = "x-api-key") |>
    httr2::req_options(followlocation = FALSE) |>
    httr2::req_error(is_error = function(resp) FALSE) |>
    httr2::req_timeout(60) |>
    httr2::req_throttle(capacity = 4L, fill_time_s = 1, realm = "concert-ctx-exact")
  chunks <- split(query, ceiling(seq_along(query) / limit))
  results <- vector("list", length(chunks))
  defer_retry <- FALSE
  # httr2 1.3.0 can exceed max_active by one. Bound each submission too.
  for (window in split(seq_along(chunks), ceiling(seq_along(chunks) / width))) {
    requests <- lapply(chunks[window], function(x) {
      httr2::req_body_raw(template, charToRaw(enc2utf8(paste(x, collapse = "\n"))), type = "text/plain")
    })
    responses <- httr2::req_perform_parallel(requests, max_active = width, on_error = "continue", progress = FALSE)
    if (length(responses) != length(window) || any(vapply(responses, is.null, logical(1)))) {
      stop("Interrupted CTX batch.")
    }
    status <- vapply(
      responses,
      function(r) if (inherits(r, "httr2_response")) as.integer(httr2::resp_status(r)) else 0L,
      integer(1)
    )
    if (any(status == 401L)) {
      stop("CompTox rejected the exact search credentials.")
    }
    results[window] <- Map(
      function(response, keys) {
        decoded <- ctx_batch_rows(response, keys)
        # Commit each validated echo (including explicit null-ID misses)
        # before decoding the next response. Omitted echoes remain retryable.
        if (NROW(decoded) && !is.null(getOption("concert.curation_checkpoint"))) {
          part <- expand_exact_names(decoded, getOption("concert.curation_checkpoint")$copies)
          part$.query <- part$searchValue
          checkpoint_answers(basename(chemical_cache_path("search_equal_bulk")), part$.query, part)
        }
        decoded
      },
      responses,
      chunks[window]
    )
    # A 403 can affect one body while the same key succeeds for another.
    if (all(status == 403L)) {
      break
    }
    busy <- status %in% c(0, 429, 500, 502, 503, 504)
    service_response("search_equal_bulk", all(busy))
    if (any(busy)) {
      delays <- vapply(
        responses[busy],
        function(r) if (inherits(r, "httr2_response")) httr2::resp_retry_after(r) %||% 1 else 1,
        numeric(1)
      )
      delay <- max(1, delays, na.rm = TRUE)
      if (delay > 5) {
        # Respect a long backoff without stalling the review or retrying early.
        defer_retry <- TRUE
        session <- getOption("concert.lookup_session")
        if (!is.null(session)) {
          session$search_equal_bulk <- 2L
        }
        break
      }
      Sys.sleep(delay)
      if (all(busy)) break
    }
  }
  rows <- dplyr::bind_rows(results)
  if (defer_retry) {
    attr(rows, "defer_retry") <- TRUE
  }
  # cached_lookup retries exactly the missing echoes once, then checkpoints
  # only returned values and records any remaining failures for the next run.
  if (length(setdiff(query, rows[["searchValue"]]))) {
    warning("API request to CTX failed to answer all exact names", call. = FALSE)
  }
  rows
}

# Keep a server override out of default batch caches and run locks.
ctx_endpoint_key <- function() {
  endpoint <- getOption("ComptoxR.ctx_burl", Sys.getenv("ctx_burl"))
  if (nzchar(endpoint)) digest::digest(endpoint) else NULL
}
