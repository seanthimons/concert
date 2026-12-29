test_that("case variants share one search without changing the spelling of sensitive identifiers", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  asked <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      tibble::tibble(searchValue = query, dtxsid = paste0("DTXSID", seq_along(query)), preferredName = query, rank = 9L)
    },
    .package = "ComptoxR"
  )
  terms <- c("Acetone", "acetone", "ACETONE", "CINNAMALDEHYDE", "Cinnamaldehyde", "Co", "CO", "αTest", "αtest")
  run <- function() run_curation_pipeline(tibble::tibble(term = terms), list(term = "Name"))$results
  out <- run()
  expect_identical(asked, terms[-c(2, 3)])
  expect_identical(out$dtxsid, c(rep("DTXSID1", 3), paste0("DTXSID", 2:7)))
  expect_identical(out$term, terms)
  expect_identical(run()$dtxsid, out$dtxsid)
  expect_length(asked, 7)
})

test_that("large exact searches bound the POSTs, recover missing answers and preserve ordered values", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = dir, ComptoxR.ctx_burl = "https://example.org/ctx-api/")
  withr::local_envvar(ctx_api_key = "fixture", batch_limit = "200")
  terms <- sprintf("Compound %04d", 1:405)
  df <- tibble::tibble(term = c(terms, "compound 0001"))
  state <- list(cleaning_result = list(cleaned_data = df), clean_data = df, merged_chemical_tags = list(term = "Name"))
  sizes <- integer()
  mock <- function(req) {
    stopifnot(identical(req$url, "https://example.org/ctx-api/chemical/search/equal/"))
    values <- strsplit(rawToChar(req$body$data), "\n", fixed = TRUE)[[1]]
    sizes <<- c(sizes, length(values))
    reply <- function(status, s) {
      httr2::response(status, headers = list("Content-Type" = "application/json"), body = charToRaw(s))
    }
    if (length(sizes) == 1) {
      values <- values[-1]
    }
    if (length(sizes) == 3) {
      return(reply(503L, "{}"))
    }
    rows <- data.frame(
      searchValue = rev(values),
      preferredName = rev(values),
      searchName = "Approved Name",
      rank = 9L,
      dtxsid = paste0("DTXSID", match(rev(values), terms)),
      suggestions = "ignored"
    )
    if (length(sizes) == 2) {
      rows$dtxsid[1] <- "invalid"
    }
    reply(200, jsonlite::toJSON(rows))
  }
  run <- function() httr2::with_mocked_responses(mock, stage_curate(state)$resolution_state)
  out <- suppressWarnings(run())
  expect_identical(out$dtxsid, paste0("DTXSID", c(1:405, 1)))
  expect_identical(out$preferredName, c(terms, terms[1]))
  expect_true(all(sizes <= 200))
  expect_equal(sum(sizes), 412)
  expect_identical(run()$dtxsid, out$dtxsid)
  expect_equal(sum(sizes), 412)
})

test_that("changing CTX endpoint isolates both batch snapshots and per-query evidence", {
  batch <- withr::local_tempdir()
  df <- tibble::tibble(term = "Example name")
  state <- list(cleaning_result = list(cleaned_data = df), clean_data = df, merged_chemical_tags = list(term = "Name"))
  requests <- 0L
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      requests <<- requests + 1L
      tibble::tibble(searchValue = query, dtxsid = paste0("DTXSID", requests), preferredName = query, rank = 9L)
    },
    .package = "ComptoxR"
  )
  run <- function(url) {
    withr::local_options(ComptoxR.ctx_burl = url)
    stage_curate(state, cache_dir = batch)$resolution_state$dtxsid
  }
  expect_identical(run("https://one.example.org/"), "DTXSID1")
  expect_identical(run("https://two.example.org/"), "DTXSID2")
  expect_identical(run("https://one.example.org/"), "DTXSID1")
  expect_equal(requests, 2)
})

test_that("an isolated forbidden batch keeps successful answers and retries only the failed names", {
  withr::local_options(
    concert.chemical_cache = FALSE,
    ComptoxR.ctx_burl = "https://example.org/",
    concert.ctx_concurrency = 2L
  )
  withr::local_envvar(ctx_api_key = "fixture", batch_limit = "200")
  batch <- withr::local_tempdir()
  terms <- sprintf("Compound %04d", 1:201)
  df <- tibble::tibble(term = terms)
  state <- list(cleaning_result = list(cleaned_data = df), clean_data = df, merged_chemical_tags = list(term = "Name"))
  local_mocked_bindings(
    load_wqx_dictionary = function(...) {
      tibble::tibble(name = character(), canonical_name = character(), type = character())
    },
    add_resolver_candidates = function(df, ...) df
  )
  sizes <- integer()
  mock <- function(req) {
    values <- strsplit(rawToChar(req$body$data), "\n", fixed = TRUE)[[1]]
    sizes <<- c(sizes, length(values))
    if (length(values) == 1 && length(sizes) <= 3) {
      return(httr2::response(403L))
    }
    rows <- data.frame(
      searchValue = values,
      preferredName = values,
      searchName = "Approved Name",
      rank = 9L,
      dtxsid = paste0("DTXSID", match(values, terms))
    )
    httr2::response(200L, headers = list("Content-Type" = "application/json"), body = charToRaw(jsonlite::toJSON(rows)))
  }
  run <- function() suppressWarnings(httr2::with_mocked_responses(mock, stage_curate(state, cache_dir = batch)))
  partial <- run()
  expect_identical(partial$search_failures$lookup, "exact_name")
  expect_equal(partial$search_failures$n, 1)
  expect_identical(partial$resolution_state$dtxsid, c(paste0("DTXSID", 1:200), NA_character_))
  expect_identical(run()$resolution_state$dtxsid, paste0("DTXSID", 1:201))
  expect_equal(sizes, c(200, 1, 1, 1))
})

test_that("a single CompTox POST can fail twice without aborting or caching a miss", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  df <- tibble::tibble(term = "Qualifier name")
  state <- list(cleaning_result = list(cleaned_data = df), clean_data = df, merged_chemical_tags = list(term = "Name"))
  attempts <- 0L
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      attempts <<- attempts + 1L
      if (attempts <= 2L) {
        stop(errorCondition("HTTP 503 response", status = 503L, class = "comptoxr_http_result_error"))
      }
      tibble::tibble(searchValue = query, dtxsid = "DTXSID12", preferredName = query, rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  local_mocked_bindings(
    load_wqx_dictionary = function(...) {
      tibble::tibble(name = character(), canonical_name = character(), type = character())
    }
  )
  batch <- withr::local_tempdir()
  run <- function() suppressWarnings(stage_curate(state, cache_dir = batch))
  first <- run()
  expect_identical(first$search_failures$lookup, "exact_name")
  expect_equal(first$search_failures$n, 1)
  expect_equal(attempts, 2L)
  expect_identical(run()$resolution_state$dtxsid, "DTXSID12")
  expect_identical(run()$resolution_state$dtxsid, "DTXSID12")
  expect_equal(attempts, 3L)
})

test_that("a partial small POST retries omitted names without replaying explicit misses", {
  asked <- list()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked[[length(asked) + 1L]] <<- query
      if (length(asked) == 1L) {
        query <- query[1:2]
      }
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(query == "Missing", NA_character_, "DTXSID1"),
        rank = ifelse(query == "Missing", NA_integer_, 9L),
        preferredName = query
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  terms <- c("Water", "Missing", "Omitted")
  data <- tibble::tibble(term = terms)
  result <- suppressWarnings(run_curation_pipeline(data, list(term = "Name")))
  expect_identical(asked, list(terms, "Omitted"))
  expect_identical(result$results$dtxsid[3], "DTXSID1")
})

test_that("long CompTox backoff defers unanswered names without an immediate retry", {
  withr::local_options(ComptoxR.ctx_burl = "https://example.org/", concert.ctx_concurrency = 1L)
  withr::local_envvar(ctx_api_key = "fixture", batch_limit = "2")
  terms <- paste("Term", 1:3)
  requests <- 0L
  reply <- function(req) {
    requests <<- requests + 1L
    httr2::response(429L, headers = list("Retry-After" = "6"))
  }
  local_mocked_bindings(
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  result <- suppressWarnings(httr2::with_mocked_responses(
    reply,
    run_curation_pipeline(tibble::tibble(term = terms), list(term = "Name"))
  ))
  expect_equal(requests, 1L)
  expect_equal(result$search_failures$n_queries[result$search_failures$lookup == "exact_name"], 3L)
})
