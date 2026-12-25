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
  curate_iterate(file, defer_pubchem = TRUE, defer_parents = TRUE)
  expect_identical(calls, 0L)
  expect_false(dir.exists(file.path(dir, "early-review")))
  cat("pubchem <- TRUE\n", file = file, append = TRUE)
  curate_iterate(file)
  expect_identical(calls, 1L)
  expect_false(dir.exists(file.path(dir, "early-review")))
})

test_that("parent deferral opts into early review without changing final salt evidence", {
  dir <- withr::local_tempdir()
  file <- file.path(dir, "decisions.R")
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,result", "Knowncompound,5", "Unmatchedname hydrochloride,6"), input)
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical = "Name")',
      "header_row <- 1L",
      "desalt <- TRUE",
      "pubchem <- TRUE"
    ),
    file
  )
  early <- file.path(dir, "early-review")
  ready <- FALSE
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      ids <- c(Knowncompound = "DTXSID11", Unmatchedname = "DTXSID22")
      tibble::tibble(searchValue = query, dtxsid = unname(ids[query]), preferredName = query, rank = 9L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      tibble::tibble(dtxsid = ids, preferredName = "Knowncompound")
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    pubchem_search = function(...) tibble::tibble(cid = 10L),
    pubchem_synonyms = function(...) tibble::tibble(cid = 10L, synonym = "DTXSID123"),
    dss_connect = function(...) NULL,
    chemi_resolver_lookup_bulk = function(ids, ...) {
      if ("DTXSID11" %in% ids) {
        ready <<- file.exists(file.path(early, "pending.csv")) && !file.exists(file.path(dir, "run_lock.json"))
        return(list(list(result = "FOUND", chemical = list(sid = "DTXSID11", smiles = "CCO"))))
      }
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    .package = "ComptoxR"
  )
  default_dir <- file.path(dir, "default")
  default <- curate_iterate(file, out_dir = default_dir, verbose = FALSE)
  expect_false(dir.exists(file.path(default_dir, "early-review")))
  run <- curate_iterate(file, verbose = FALSE, defer_parents = TRUE)
  expect_identical(run$pending, default$pending)
  expect_identical(run$state$resolution_state, default$state$resolution_state)
  expect_true(ready)
  expect_identical(run$pending$parent_dtxsid_candidates, "DTXSID22")
  expect_identical(run$pending$pubchem_lookup_status, "hit")
  expect_identical(readLines(file.path(early, "pending.csv")), readLines(file.path(dir, "pending.csv")))
  expect_false("parent_status_qsar_ready" %in% names(utils::read.csv(file.path(early, "identity_review.csv"))))
  expect_identical(run$state$resolution_state$parent_status_qsar_ready[1], "self")
  expect_false(file.exists(file.path(early, "run_lock.json")))
  expect_true(curate_iterate(file, check_lock = TRUE)$current)

  for (defer in c(FALSE, TRUE)) {
    out <- file.path(dir, if (defer) "both" else "pubchem")
    final <- curate_iterate(file, out_dir = out, verbose = FALSE, defer_pubchem = TRUE, defer_parents = defer)
    preview <- utils::read.csv(file.path(out, "early-review", "identity_review.csv"))
    expect_identical("parent_status_qsar_ready" %in% names(preview), !defer)
    if (!defer) {
      expect_identical(preview$parent_status_qsar_ready[1], "self")
    }
    pending <- utils::read.csv(file.path(out, "early-review", "pending.csv"))
    expect_true(is.na(pending$pubchem_lookup_status))
    expect_identical(pending$parent_dtxsid_candidates, "DTXSID22")
    expect_identical(final$pending, default$pending)
    expect_identical(final$state$resolution_state, default$state$resolution_state)
  }
})

test_that("a degraded primary search stays fixed during deferred review and retries next run", {
  dir <- withr::local_tempdir()
  attempts <- 0L
  file <- review_first_fixture(
    dir,
    search = function(...) tibble::tibble(cid = 10L),
    bulk = function(...) {
      attempts <<- attempts + 1L
      if (attempts <= 2L) {
        stop(errorCondition("HTTP 503 response", status = 503L, class = "comptoxr_http_result_error"))
      }
      tibble::tibble()
    }
  )
  run <- function() suppressWarnings(curate_iterate(file, verbose = FALSE, defer_pubchem = TRUE))
  first <- run()
  expect_true("exact_name" %in% first$state$search_failures$lookup)
  expect_identical(first$pending$pubchem_lookup_status, "hit")
  expect_identical(attempts, 2L)
  next_run <- run()
  expect_false("exact_name" %in% next_run$state$search_failures$lookup)
  expect_identical(attempts, 3L)
})
