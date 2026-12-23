salt_input <- function(names) {
  data <- tibble::tibble(chemical = names)
  list(cleaning_result = list(cleaned_data = data), clean_data = data, merged_chemical_tags = list(chemical = "Name"))
}

test_that("stage_curate reuses original and standardized structures across projects", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  online <- TRUE
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID123", preferredName = query, rank = 9L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      if (!online) {
        stop("offline")
      }
      tibble::tibble(
        dtxsid = ids,
        preferredName = "Sodium acetate",
        smiles = "[Na+].CC([O-])=O",
        qsarReadySmiles = "CC(O)=O",
        msReadySmiles = "CC(=O)O"
      )
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    .package = "ComptoxR"
  )
  run <- function() stage_curate(salt_input("Sodium acetate"), postprocess_candidates = TRUE)$enrichment_cache
  run()
  online <- FALSE
  cached <- run()
  expect_identical(cached[["smiles"]], "[Na+].CC([O-])=O")
  expect_identical(cached[["qsarReadySmiles"]], "CC(O)=O")
  expect_identical(cached[["msReadySmiles"]], "CC(=O)O")
})
