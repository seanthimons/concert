test_that("case variants share one search without changing the spelling of sensitive identifiers", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  asked <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      tibble::tibble(searchValue = query, dtxsid = paste0("DTXSID", seq_along(query)), preferredName = query, rank = 9L)
    },
    .package = "ComptoxR"
  )
  terms <- c("Acetone", "acetone", "ACETONE", "CINNAMALDEHYDE", "Cinnamaldehyde", "Co", "CO", "αTest", "αtest")
  run <- function() run_curation_pipeline(tibble::tibble(term = terms), list(term = "Name"))$results
  out <- run()
  expect_identical(asked, terms[-c(2, 3)])
  expect_identical(out$dtxsid, c(rep("DTXSID1", 3), paste0("DTXSID", 2:7)))
  expect_identical(out$term, terms)
  expect_identical(run()$dtxsid, out$dtxsid)
  expect_length(asked, 7)
})
