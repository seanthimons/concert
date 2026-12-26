test_that("match_wqx reuses the same fuzzy scores across encodings, duplicates and reordered batches", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  canonical <- c("Caf\u00e9", "Lead")
  dictionary <- tibble::tibble(name = canonical, canonical_name = canonical, type = "canonical")
  typo <- "Caf\u00e9e"
  first <- match_wqx(c(typo, "Leadd"), dictionary, threshold = 1)
  expect_true(all(is.finite(first$match_distance)))
  local_mocked_bindings(stringdist = function(...) stop("Unexpected rescore"), .package = "stringdist")
  latin <- iconv(typo, from = "UTF-8", to = "latin1")
  second <- match_wqx(c("LEADD", latin, typo), dictionary, threshold = 1)
  expect_identical(second$match_distance, first$match_distance[c(2, 1, 1)])
})

test_that("WQX checks synonym bundles only where a fuzzy match could be suppressed", {
  skip_on_cran()
  canonical <- c("Ethyl acetate", "Cyclo(ethyl; acetate)", "Lead; total")
  dictionary <- tibble::tibble(name = canonical, canonical_name = canonical, type = "canonical")
  # The large name pool uses the parallel HTTP transport directly.
  local_mocked_bindings(
    load_wqx_dictionary = function(...) dictionary,
    ctx_batch_post = function(...) tibble::tibble()
  )
  names <- c("Ethyl; acetat", "Cyclo(ethyl; acetat)", "Lead; total", "Ethyl acetat", paste0("zzzz", seq_len(40000L)))
  elapsed <- system.time({
    result <- run_curation_pipeline(tibble::tibble(chemical = names), list(chemical = "Other"))
  })[["elapsed"]]
  expect_equal(result$search_failures$n_queries[result$search_failures$lookup == "exact_name"], length(names))
  expect_identical(result$results$source_tier[1:4], c("cas_invalid", "wqx_fuzzy", "wqx_exact", "wqx_fuzzy"))
  expect_lt(elapsed, 7)
})

test_that("large WQX alias groups keep precedence, canonical equivalence and top-rank ambiguity", {
  skip_on_cran()
  n <- 250000L
  dictionary <- tibble::tibble(
    name = c("Lead", "Copper", paste0("alias-", seq_len(n)), "ALIAS-2", "alias-3", "alias-4", "ALIAS-4"),
    canonical_name = c("Lead", "Copper", rep("Lead", n), " LEAD ", "Copper", "Copper", "Lead"),
    type = c("canonical", "canonical", rep("synonym", n), "synonym", "standardize", "standardize", "standardize")
  )
  local_mocked_bindings(load_wqx_dictionary = function(...) dictionary)
  local_mocked_bindings(ct_chemical_search_equal_bulk = bulk_no_hits, .package = "ComptoxR")
  elapsed <- system.time({
    result <- run_curation_pipeline(
      tibble::tibble(term = c("alias-250000", "alias-2", "alias-3", "alias-4")),
      list(term = "Other")
    )$results
  })[["elapsed"]]
  expect_identical(result$wqx_name, c("Lead", "Lead", "Copper", NA_character_))
  expect_identical(result$wqx_alias_type, c("synonym", "synonym", "standardize", NA_character_))
  expect_lt(elapsed, 2.5)
})
