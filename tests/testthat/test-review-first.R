test_that("curate_iterate can publish an early review while PubChem completes from the same search", {
  dir <- withr::local_tempdir()
  example <- new.env()
  sys.source(test_path("../../inst/examples/review-first.R"), envir = example)
  file <- file.path(dir, "decisions.R")
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,result", "Unmatchedname,5"), input)
  decisions <- c(
    sprintf("input_path <- %s", deparse(input)),
    'tag_map <- list(chemical = "Name")',
    "header_row <- 1L",
    "pubchem <- TRUE"
  )
  writeLines(decisions, file)
  searches <- 0L
  early <- NULL
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(...) {
      searches <<- searches + 1L
      tibble::tibble()
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_search = function(...) {
      early <<- utils::read.csv(file.path(dir, "early-review", "pending.csv"))
      tibble::tibble(cid = 10L)
    },
    pubchem_synonyms = function(...) tibble::tibble(cid = 10L, synonym = "DTXSID123"),
    .package = "ComptoxR"
  )
  result <- example$review_first(file)
  expect_identical(early$name, "Unmatchedname")
  expect_true(is.na(early$pubchem_lookup_status))
  expect_identical(result$pending$pubchem_lookup_status, "hit")
  expect_identical(result$pending$pubchem_dtxsid_candidates, "10:DTXSID123")
  expect_identical(searches, 1L)
  expect_identical(readLines(file), decisions)
  expect_true(curate_iterate(file, check_lock = TRUE)$current)
  expect_false(file.exists(file.path(dir, "early-review", "run_lock.json")))
})
