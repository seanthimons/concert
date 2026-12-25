test_that("percent names use form data and cache only confirmed PubChem answers", {
  withr::local_options(
    concert.chemical_cache = withr::local_tempdir(),
    ComptoxR.pubchem_burl = "https://example.org/pug/"
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(...) tibble::tibble(),
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_synonyms = function(...) tibble::tibble(cid = 10L, synonym = "DTXSID123"),
    .package = "ComptoxR"
  )
  names <- c("2% test", "50% sample", "10% retry", "2% test")
  asked <- character()
  mock <- function(req) {
    if (req$url != "https://example.org/pug/compound/name/cids/JSON") {
      stop("Unexpected PubChem URL")
    }
    value <- utils::URLdecode(as.character(req$body$data$name))
    asked <<- c(asked, value)
    reply <- function(status, json) {
      httr2::response(status, headers = list("Content-Type" = "application/json"), body = charToRaw(json))
    }
    if (value == names[1]) {
      return(reply(404, '{"Fault":{"Code":"PUGREST.NotFound"}}'))
    }
    if (value == names[3] && sum(asked == value) == 1L) {
      return(reply(404, '{}'))
    }
    reply(200, '{"IdentifierList":{"CID":[10]}}')
  }
  run <- function() {
    httr2::with_mocked_responses(mock, {
      run_curation_pipeline(tibble::tibble(term = names), list(term = "Name"), pubchem = TRUE)$results
    })
  }
  first <- run()
  expect_identical(first$pubchem_lookup_status, c("no_hit", "hit", "error", "no_hit"))
  expect_identical(first$pubchem_query, names)
  expect_identical(run()$pubchem_dtxsid_candidates, c(NA, "10:DTXSID123", "10:DTXSID123", NA))
  expect_identical(asked, names[c(1, 2, 3, 3)])
})
