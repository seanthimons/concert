test_that("the pipeline checks public membership locally without freshness requests or synonym expansion", {
  withr::local_options(concert.dsstox_install = FALSE)
  con <- DBI::dbConnect(duckdb::duckdb())
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  # DSSTox repeats each ID across its synonym and property rows.
  DBI::dbWriteTable(con, "dsstox", data.frame(DTXSID = rep("DTXSID1", 100000L)))
  local_mocked_bindings(load_wqx_dictionary = function(...) {
    tibble::tibble(name = character(), canonical_name = character(), type = character())
  })
  hit <- function(q, sid) list(query = q, result = "FOUND", resolvedBy = "Name", chemical = list(sid = sid))
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(...) tibble::tibble(),
    chemi_resolver_lookup_bulk = function(ids, ...) {
      list(hit("First", "DTXSID1"), hit("Second", "DTXSID2"), hit("Tied", "DTXSID1"), hit("Tied", "DTXSID2"))
    },
    dss_diag_freshness = function(...) stop("offline"),
    dss_connect = function(...) con,
    dss_synonyms = function(...) stop("unnecessary synonym expansion"),
    .package = "ComptoxR"
  )
  df <- tibble::tibble(chemical = c("First", "Second", "Tied", "First"))
  out <- run_curation_pipeline(df, list(chemical = "Name"))$results
  expect_identical(out$resolver_lookup_status, c("public", "not_public", "some_public", "public"))
  expect_true(all(is.na(out$consensus_dtxsid)))
})
