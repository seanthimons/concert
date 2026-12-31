test_that("offline failures are recoverable and strict runs leave diagnostics without locks or exports", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "sample.csv")
  writeLines(c("chemical,id", "Unmatchedname,1", "Unmatchedname,2"), input)
  file <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical="Name")',
      "header_row <- 1L",
      "pubchem <- TRUE",
      "desalt <- TRUE"
    ),
    file
  )
  calls <- 0L
  network <- function(...) {
    calls <<- calls + 1L
    tibble::tibble()
  }
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = network,
    ct_chemical_search_equal = network,
    chemi_resolver_lookup_bulk = network,
    pubchem_search = network,
    ct_chemical_detail_search_by_dtxsid_bulk = network,
    .package = "ComptoxR"
  )
  withr::local_options(list(concert.cichem_path = FALSE, concert.pubchem_path = FALSE))
  run <- function(strict) {
    suppressWarnings(curate_iterate(
      file,
      offline = TRUE,
      strict = strict,
      defer_pubchem = TRUE,
      defer_parents = TRUE,
      verbose = FALSE
    ))
  }
  first <- run(FALSE)
  expect_true(file.exists(file.path(dir, "run_lock.json")))
  expect_true("Unmatchedname" %in% first$recovery$query)
  expect_error(run(TRUE), class = "concert_verification_error")
  expect_false(any(file.exists(file.path(dir, c("run_lock.json", "mapping.csv")))))
  expect_true(all(file.exists(file.path(dir, c("recovery.csv", "pending.csv", "status.md")))))
  err <- expect_error(
    suppressWarnings(curate_headless(
      input,
      tag_map = list(chemical = "Name"),
      header_row = 1L,
      offline = TRUE,
      strict = TRUE,
      write_files = FALSE,
      verbose = FALSE
    )),
    class = "concert_verification_error"
  )
  expect_true("Unmatchedname" %in% err$recovery$query)
  expect_equal(calls, 0)
  expect_null(getOption("concert.lookup_session"))
})

test_that("two failed POST windows defer later requests and a new run can recover", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "sample.csv")
  writeLines(c("chemical,cas,id", "Unmatchedname,64-17-5,1", "Secondname,67-64-1,2"), input)
  file <- file.path(dir, "decisions.R")
  writeLines(
    c(sprintf("input_path <- %s", deparse(input)), 'tag_map <- list(chemical="Name",cas="CASRN")', "header_row <- 1L"),
    file
  )
  attempts <- 0L
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      attempts <<- attempts + 1L
      if (attempts <= 2L) {
        stop(errorCondition("HTTP 503 response", status = 503L, class = "comptoxr_http_result_error"))
      }
      tibble::tibble(searchValue = query, dtxsid = NA_character_, preferredName = NA_character_, rank = NA_integer_)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  withr::local_options(list(concert.cichem_path = FALSE, concert.chemical_cache = file.path(dir, "shared")))
  run <- function() suppressWarnings(curate_iterate(file, verbose = FALSE))
  first <- run()
  expect_equal(attempts, 2)
  expect_setequal(first$recovery$query, c("Unmatchedname", "Secondname", "64-17-5", "67-64-1"))
  second <- run()
  expect_gt(attempts, 2)
  expect_equal(nrow(second$recovery), 0L)
})

test_that("a dropped candidate detail request is retryable even when the client returns an empty table", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "sample.csv")
  writeLines(c("chemical,id", "Exampleone,1", "Exampletwo,2"), input)
  withr::local_options(list(concert.cichem_path = FALSE, concert.chemical_cache = file.path(dir, "shared")))
  attempts <- 0L
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, preferredName = query, dtxsid = paste0("DTXSID", seq_along(query)), rank = 5L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      attempts <<- attempts + 1L
      if (attempts == 1L) {
        warning("API request to details failed with status 503")
        return(tibble::tibble())
      }
      tibble::tibble(dtxsid = ids, preferredName = c("Exampleone", "Exampletwo"))
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    .package = "ComptoxR"
  )
  run <- function() {
    suppressWarnings(curate_headless(
      input,
      tag_map = list(chemical = "Name"),
      header_row = 1L,
      postprocess_candidates = TRUE,
      write_files = FALSE,
      cache_dir = file.path(dir, "run"),
      strict = TRUE,
      verbose = FALSE
    ))
  }
  err <- expect_error(run(), class = "concert_verification_error")
  expect_setequal(err$recovery$query, c("DTXSID1", "DTXSID2"))
  expect_equal(nrow(run()$recovery), 0L)
  expect_equal(attempts, 2L)
})

test_that("strict verification blocks exports even with no pending rows, then permits a verified offline replay", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "sample.csv")
  writeLines(c("chemical,id", "Unknownone,1", "Unknowntwo,2"), input)
  file <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical="Name")',
      "header_row <- 1L",
      'row_flags <- data.frame(name=c("Unknownone","Unknowntwo"),flag="FOLLOW-UP",reason="Later")'
    ),
    file
  )
  withr::local_options(list(concert.cichem_path = FALSE, concert.chemical_cache = file.path(dir, "shared")))
  calls <- 0L
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      calls <<- calls + 1L
      tibble::tibble(searchValue = query, dtxsid = NA_character_, preferredName = NA_character_, rank = NA_integer_)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  run <- function(offline) {
    suppressWarnings(curate_iterate(file, offline = offline, strict = TRUE, group_review = TRUE, verbose = FALSE))
  }
  expect_error(run(TRUE), class = "concert_verification_error")
  expect_equal(nrow(utils::read.csv(file.path(dir, "pending.csv"))), 0L)
  expect_false(any(file.exists(file.path(dir, c("curated.xlsx", "mapping.csv", "run_lock.json")))))
  expect_true(run(FALSE)$done)
  expect_true(run(TRUE)$done)
  expect_equal(calls, 1L)
  expect_equal(nrow(utils::read.csv(file.path(dir, "recovery.csv"))), 0L)
  expect_true(all(file.exists(file.path(dir, c("curated.xlsx", "mapping.csv", "run_lock.json")))))
  replay <- readLines(file.path(dir, "replay.R"))
  expect_true(all(vapply(
    c("offline = TRUE", "strict = TRUE"),
    function(x) any(grepl(x, replay, fixed = TRUE)),
    logical(1)
  )))
})

test_that("strict verification queues missing recorded PubChem evidence until supplied", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "sample.csv")
  writeLines(c("chemical,id", "Unknownone,1"), input)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = NA_character_, preferredName = NA_character_, rank = NA_integer_)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  run <- function() {
    suppressWarnings(curate_headless(
      input,
      tag_map = list(chemical = "Name"),
      header_row = 1L,
      pubchem = TRUE,
      strict = TRUE,
      cache_dir = file.path(dir, "run"),
      write_files = FALSE,
      verbose = FALSE
    ))
  }
  withr::local_options(concert.pubchem_evidence = list())
  err <- expect_error(run(), class = "concert_verification_error")
  expect_identical(err$recovery$query, "Unknownone")
  withr::local_options(concert.pubchem_evidence = list(Unknownone = list(status = "no_hit")))
  expect_equal(nrow(run()$recovery), 0L)
})

test_that("a PubChem service outage defers remaining names for recovery", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "sample.csv")
  terms <- paste0("Unknown", letters[1:4])
  readr::write_csv(tibble::tibble(chemical = terms, id = 1:4), input)
  calls <- 0L
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_search = function(...) {
      calls <<- calls + 1L
      stop("HTTP 503 response")
    },
    .package = "ComptoxR"
  )
  out <- suppressWarnings(curate_headless(
    input,
    tag_map = list(chemical = "Name"),
    header_row = 1L,
    pubchem = TRUE,
    write_files = FALSE,
    verbose = FALSE
  ))
  expect_equal(calls, 2L)
  expect_setequal(out$recovery$query[out$recovery$lookup == "pubchem"], terms)
})
