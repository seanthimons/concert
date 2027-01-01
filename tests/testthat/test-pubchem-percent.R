test_that("percent and slash names use form data and cache only confirmed PubChem answers", {
  withr::local_options(
    concert.chemical_cache = withr::local_tempdir(),
    ComptoxR.pubchem_burl = "https://example.org/pug/"
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_synonyms = function(...) tibble::tibble(cid = 10L, synonym = "DTXSID123"),
    .package = "ComptoxR"
  )
  names <- c("2% test", "ethylene/propylene", "10% retry", "2% test")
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
  # A previous release cached a path-based 404 for this name.
  root <- file.path(getOption("concert.chemical_cache"), "chemicals-v1")
  dir.create(root)
  key <- digest::digest(getOption("ComptoxR.pubchem_burl"))
  old <- tibble::tibble(.query = names[2], status = "no_hit", cids = list(NULL), candidates = list(NULL))
  saveRDS(list(queried = old$.query, rows = old), file.path(root, paste0("pubchem-", key, ".rds")))
  first <- run()
  expect_identical(first$pubchem_lookup_status, c("no_hit", "hit", "error", "no_hit"))
  expect_identical(first$pubchem_query, names)
  expect_identical(run()$pubchem_dtxsid_candidates, c(NA, "10:DTXSID123", "10:DTXSID123", NA))
  expect_identical(asked, names[c(1, 2, 3, 3)])
})

test_that("a corrected PubChem response survives eviction of the shared cache", {
  root <- withr::local_tempdir()
  withr::local_options(list(
    concert.chemical_cache = file.path(root, "shared"),
    concert.pubchem_path = FALSE,
    ComptoxR.pubchem_burl = "https://example.org/pug/"
  ))
  query <- "ethylene/propylene"
  old <- tibble::tibble(.query = query, status = "no_hit", cids = list(NULL), candidates = list(NULL))
  path <- chemical_cache_path("pubchem", pubchem_snapshot())
  checkpoint_chemicals(path, query, old)
  seen <- character()
  run <- function() {
    withr::local_options(list(concert.curation_checkpoint = open_curation_checkpoint("legacy", 1L, directory = root)))
    add_pubchem_candidates(
      tibble::tibble(name = query, consensus_status = "error", consensus_dtxsid = NA_character_),
      "name",
      search_fn = function(name, ...) {
        seen <<- c(seen, name)
        tibble::tibble(cid = 10L)
      },
      synonyms_fn = function(...) tibble::tibble(cid = 10L, synonym = "DTXSID123")
    )
  }
  expect_identical(run()$pubchem_lookup_status, "hit")
  unlink(path)
  expect_identical(run()$pubchem_lookup_status, "hit")
  expect_identical(seen, query)
})
