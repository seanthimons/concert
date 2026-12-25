test_that("curation requests distinct CIDs together and keeps evidence under the original name", {
  requests <- list()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(...) tibble::tibble(),
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_search = function(query, ...) tibble::tibble(cid = if (query == "First") c(1L, 2L) else 2L),
    pubchem_synonyms = function(cid, ...) {
      requests <<- c(requests, list(cid))
      tibble::tibble(cid = rev(cid), synonym = paste0("DTXSID", cid))
    },
    .package = "ComptoxR"
  )
  df <- tibble::tibble(term = c("First", "Second", "Second"))
  out <- run_curation_pipeline(df, list(term = "Name"), pubchem = TRUE)$results
  expect_identical(requests, list(c(1L, 2L)))
  expect_identical(out$pubchem_dtxsid_candidates, c("2:DTXSID2; 1:DTXSID1", "2:DTXSID2", "2:DTXSID2"))
  expect_true(all(is.na(out$consensus_dtxsid)))
})

test_that("curate_headless retries omitted synonym answers without losing successful CID evidence", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = file.path(dir, "shared"))
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,result", "Unmatchedone,1", "Unmatchedtwo,2"), input)
  calls <- list()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(...) tibble::tibble(),
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_search = function(query, ...) tibble::tibble(cid = if (query == "Unmatchedone") 11L else 12L),
    pubchem_synonyms = function(cid, ...) {
      calls <<- c(calls, list(cid))
      if (length(calls) == 1L) {
        return(tibble::tibble(cid = 11L, synonym = "DTXSID11"))
      }
      if (length(calls) == 2L) {
        return(tibble::tibble(cid = integer(), synonym = character()))
      }
      tibble::tibble(cid = 12L, synonym = "DTXSID12")
    },
    .package = "ComptoxR"
  )
  run <- function() {
    curate_headless(
      input,
      NULL,
      list(chemical = "Name"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE,
      cache_dir = file.path(dir, "batch"),
      pubchem = TRUE
    )$data
  }
  expect_warning(first <- run(), "pubchem 1 rows")
  expect_identical(first$pubchem_lookup_status, c("hit", "synonyms_error"))
  expect_warning(run(), "pubchem 1 rows")
  expect_identical(run()$pubchem_dtxsid_candidates, c("11:DTXSID11", "12:DTXSID12"))
  expect_identical(calls, list(11:12, 12L, 12L))
})
