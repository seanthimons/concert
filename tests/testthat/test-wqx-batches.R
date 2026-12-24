test_that("WQX checks synonym bundles only where a fuzzy match could be suppressed", {
  skip_on_cran()
  canonical <- c("Ethyl acetate", "Cyclo(ethyl; acetate)", "Lead; total")
  dictionary <- tibble::tibble(name = canonical, canonical_name = canonical, type = "canonical")
  local_mocked_bindings(load_wqx_dictionary = function(...) dictionary)
  local_mocked_bindings(ct_chemical_search_equal_bulk = function(...) tibble::tibble(), .package = "ComptoxR")
  names <- c("Ethyl; acetat", "Cyclo(ethyl; acetat)", "Lead; total", "Ethyl acetat", paste0("zzzz", seq_len(40000L)))
  elapsed <- system.time({
    result <- run_curation_pipeline(tibble::tibble(chemical = names), list(chemical = "Other"))
  })[["elapsed"]]
  expect_identical(result$results$source_tier[1:4], c("cas_invalid", "wqx_fuzzy", "wqx_exact", "wqx_fuzzy"))
  expect_lt(elapsed, 7)
})
