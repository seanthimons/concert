test_that("large unresolved batches preserve original row evidence and tied candidates", {
  skip_on_cran()
  local_mocked_bindings(
    load_wqx_dictionary = function(...) {
      tibble::tibble(name = character(), canonical_name = character(), type = character())
    },
    dsstox_public_ids = function(ids) ids[1]
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(...) tibble::tibble(),
    chemi_resolver_lookup_bulk = function(ids, ...) {
      list(
        list(query = ids[1], result = "DUPLICATE", resolvedBy = "Name", chemical = list(sid = "DTXSID1")),
        list(query = ids[1], result = "DUPLICATE", resolvedBy = "Name", chemical = list(sid = "DTXSID2")),
        list(query = ids[2], result = "NOT_RESOLVED")
      )
    },
    pubchem_search = function(query, ...) tibble::tibble(cid = if (query == "Other") integer() else 10L),
    pubchem_synonyms = function(...) tibble::tibble(cid = 10L, synonym = "DTXSID1"),
    .package = "ComptoxR"
  )
  data <- tibble::tibble(chemical = rep(c('Alpha "β"', "Other"), 10000), original_row_id = 1:20000)
  elapsed <- system.time(out <- run_curation_pipeline(data, list(chemical = "Name"), pubchem = TRUE)$results)[[
    "elapsed"
  ]]
  expect_lt(elapsed, 7)
  expect_identical(out$pubchem_dtxsid_candidates, rep(c("10:DTXSID1", NA_character_), 10000))
  expect_identical(
    out$pubchem_query_details[19999],
    paste0(
      '[{"query":"Alpha \\"β\\"","role":"original","source_column":"chemical","original_row_id":"19999",',
      '"status":"hit","candidates":"10:DTXSID1","cids":"10"}]'
    )
  )
  expect_identical(out$resolver_lookup_status, rep(c("some_public", "no_hit"), 10000))
  expect_identical(out$resolver_dtxsid_candidate[1], "DTXSID1; DTXSID2")
  record <- jsonlite::fromJSON(out$resolver_query_details[19999])
  expect_identical(record$query, 'Alpha "β"')
  expect_identical(record$original_row_id, "19999")
  expect_identical(record$candidates[[1]], c("DTXSID1", "DTXSID2"))
  expect_identical(
    out$resolver_query_details[20000],
    paste0(
      '[{"query":"Other","role":"original","source_column":"chemical","original_row_id":"20000",',
      '"status":"no_hit","candidates":[],"cids":[]}]'
    )
  )
})
