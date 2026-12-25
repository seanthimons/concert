review_first_fixture <- function(dir, search, pubchem = TRUE, bulk = function(...) tibble::tibble()) {
  file <- file.path(dir, "decisions.R")
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,result", "Unmatchedname,5"), input)
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical = "Name")',
      "header_row <- 1L",
      sprintf("pubchem <- %s", pubchem)
    ),
    file
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk,
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_search = search,
    pubchem_synonyms = function(...) tibble::tibble(cid = 10L, synonym = "DTXSID123"),
    .package = "ComptoxR",
    .env = parent.frame()
  )
  file
}

test_that("curate_iterate can publish an early review while PubChem completes from the same search", {
  dir <- withr::local_tempdir()
  out <- file.path(dir, "trial")
  searches <- 0L
  early <- NULL
  file <- review_first_fixture(
    dir,
    search = function(...) {
      early <<- utils::read.csv(file.path(out, "early-review", "pending.csv"))
      tibble::tibble(cid = 10L)
    },
    bulk = function(...) {
      searches <<- searches + 1L
      tibble::tibble()
    }
  )
  decisions <- readLines(file)
  result <- curate_iterate(file, out_dir = out, defer_pubchem = TRUE)
  expect_identical(early$name, "Unmatchedname")
  expect_true(is.na(early$pubchem_lookup_status))
  expect_identical(result$pending$pubchem_lookup_status, "hit")
  expect_identical(result$pending$pubchem_dtxsid_candidates, "10:DTXSID123")
  expect_identical(searches, 1L)
  expect_identical(readLines(file), decisions)
  expect_true(curate_iterate(file, out_dir = out, check_lock = TRUE)$current)
  expect_setequal(
    list.files(file.path(out, "early-review")),
    c(
      "identity_review.csv",
      "pending.csv",
      "identifier_diagnostics.csv",
      "candidate_review.csv",
      "review_reconciliation.csv"
    )
  )
  expect_false(dir.exists(file.path(dir, "early-review")))
})

test_that("interrupting deferred PubChem leaves the early review available without a final lock", {
  dir <- withr::local_tempdir()
  calls <- 0L
  file <- review_first_fixture(dir, function(...) {
    calls <<- calls + 1L
    if (calls == 1L) {
      signalCondition(structure(list(message = "Cancelled", call = NULL), class = c("interrupt", "condition")))
    }
    tibble::tibble(cid = integer())
  })
  interrupted <- tryCatch(curate_iterate(file, defer_pubchem = TRUE), interrupt = function(e) TRUE)
  expect_true(interrupted)
  early <- file.path(dir, "early-review", "pending.csv")
  expect_identical(utils::read.csv(early)$name, "Unmatchedname")
  expect_false(curate_iterate(file, check_lock = TRUE, defer_pubchem = TRUE)$current)
  expect_false(file.exists(file.path(dir, "mapping.csv")))
  expect_false(file.exists(file.path(dir, "replay.R")))
  expect_identical(calls, 1L)
  resumed <- curate_iterate(file)
  expect_identical(resumed$pending$pubchem_lookup_status, "no_hit")
  expect_identical(calls, 2L)
})

test_that("the default and a disabled PubChem search both skip the early pass", {
  dir <- withr::local_tempdir()
  calls <- 0L
  file <- review_first_fixture(
    dir,
    function(...) {
      calls <<- calls + 1L
      tibble::tibble(cid = integer())
    },
    pubchem = FALSE
  )
  curate_iterate(file, defer_pubchem = TRUE)
  expect_identical(calls, 0L)
  expect_false(dir.exists(file.path(dir, "early-review")))
  cat("pubchem <- TRUE\n", file = file, append = TRUE)
  curate_iterate(file)
  expect_identical(calls, 1L)
  expect_false(dir.exists(file.path(dir, "early-review")))
})
