checkpoint_run <- function(path, expr, n = 2L) {
  withr::local_options(list(
    concert.chemical_cache = FALSE,
    concert.checkpoint_rows = n,
    concert.lookup_session = lookup_session(FALSE, TRUE)
  ))
  state <- open_curation_checkpoint("fixed", 5L, directory = path)
  withr::local_options(list(concert.curation_checkpoint = state))
  value <- force(expr)
  check_curation_checkpoint()
  list(value = value, progress = state$last, recovery = recovery_queue(list()))
}

test_that("confirmed CAS hits and misses are kept across a later interrupted batch", {
  path <- withr::local_tempdir()
  queries <- letters[1:5]
  seen <- character()
  interrupted <- TRUE
  lookup <- function(keys) {
    if (interrupted && length(seen)) {
      stop("interrupted")
    }
    seen <<- c(seen, keys)
    hits <- setdiff(keys, "b")
    tibble::tibble(searchValue = hits, dtxsid = paste0("id-", hits))
  }
  run <- function() checkpoint_run(path, cached_lookup("search_equal_bulk", queries, lookup, "cas"))
  expect_error(run(), "interrupted")
  expect_identical(seen, c("a", "b"))
  interrupted <- FALSE
  seen <- character()
  resumed <- run()
  expect_identical(seen, queries[3:5])
  expect_identical(resumed$value$searchValue, c("a", "c", "d", "e"))
  expect_equal(resumed$progress$confirmed, 5L)
  expect_equal(resumed$progress$total, 5L)
})

test_that("enrichment and synonym batches retry only missing IDs after timeouts", {
  path <- withr::local_tempdir()
  ids <- paste0("DTXSID9000000", 1:5)
  asked <- list()
  replies <- function(query, ...) {
    asked <<- c(asked, list(query))
    if (identical(query, ids[3:4]) && length(asked) <= 3L) {
      stop("timed out")
    }
    tibble::tibble(dtxsid = query, preferredName = paste("Name", query), rank = 9L)
  }
  testthat::local_mocked_bindings(
    ct_chemical_detail_search_by_dtxsid_bulk = replies,
    ct_chemical_synonym_search_by_dtxsid_bulk = replies,
    .package = "ComptoxR"
  )
  first <- checkpoint_run(path, enrich_candidates(ids))
  expect_identical(first$value$failed_dtxsids, ids[3:4])
  expect_identical(lengths(asked), c(2L, 2L, 1L))
  second <- checkpoint_run(path, enrich_candidates(ids))
  expect_identical(asked[[4]], ids[3:4])
  expect_length(asked, 4L)
  expect_identical(second$value$cache$dtxsid, ids)
  expect_length(second$value$failed_dtxsids, 0L)
  synonyms <- checkpoint_run(path, enrich_synonyms(ids))
  expect_length(asked, 7L)
  expect_identical(checkpoint_run(path, enrich_synonyms(ids))$value, synonyms$value)
  expect_length(asked, 7L)
})

test_that("a missing authority chunk is retryable and saved source evidence keeps its validation time", {
  path <- withr::local_tempdir()
  ids <- paste0("DTXSID9000000", 1:5)
  data <- data.frame(src = ids)
  seen <- character()
  lookup <- function(query) {
    seen <<- c(seen, query)
    if (length(seen) == 2L) {
      warning("Request for evidence failed")
      query <- query[1L]
    }
    tibble::tibble(dtxsid = query, preferredName = paste0("chem-", query))
  }
  run <- function(date) checkpoint_run(path, source_identifier_evidence(data, list(src = "DTXSID"), lookup, date))
  first <- suppressWarnings(run("day 1"))
  expect_identical(first$value$validation_status, c("validated", "unavailable", rep("validated", 3)))
  expect_identical(first$recovery$query, ids[2])
  seen <- character()
  second <- run("day 2")
  expect_identical(seen, ids[2])
  expect_identical(second$value$checked_at, c("day 1", "day 2", rep("day 1", 3)))
  expect_true(all(second$value$validation_status == "validated"))
  expect_equal(nrow(second$recovery), 0L)
})
