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
