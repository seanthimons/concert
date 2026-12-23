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

test_that("salt suggestions batch distinct names, reuse explicit misses and retry only omitted answers", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  calls <- list()
  available <- FALSE
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      if (all(grepl(" chloride$", query))) {
        return(tibble::tibble(searchValue = query, dtxsid = NA_character_))
      }
      calls <<- append(calls, list(query))
      hits <- tibble::tibble(
        searchValue = c("Zzbetabar", "Qzalphafoo", "Qzalphafoo", "Qzgammabaz"),
        dtxsid = c(NA, "DTXSID2", "DTXSID1", "DTXSID3")
      )
      hits[hits$searchValue %in% query & (available | hits$searchValue != "Qzgammabaz"), ]
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "CONVERTED")),
    .package = "ComptoxR"
  )
  state <- salt_input(rep(c("Qzalphafoo chloride", "Zzbetabar chloride", "Qzgammabaz chloride"), 50))
  run <- function() run_curation_pipeline(state$clean_data, state$merged_chemical_tags, desalt = TRUE)$results
  first <- run()
  expect_identical(calls, list(c("Qzalphafoo", "Zzbetabar", "Qzgammabaz"), "Qzgammabaz"))
  expect_identical(first$parent_lookup_status, rep(c("candidate", "no_hit", "error"), 50))
  expect_identical(first$parent_dtxsid_candidates[1], "DTXSID2; DTXSID1")
  available <- TRUE
  second <- run()
  expect_identical(second$parent_dtxsid_candidates[3], "DTXSID3")
  expect_length(calls, 3L)
  expect_identical(calls[[3]], "Qzgammabaz")
  expect_true(all(is.na(second$consensus_dtxsid)))
})

test_that("an empty parent response remains retryable even in a private run cache", {
  withr::local_options(concert.chemical_cache = FALSE)
  available <- FALSE
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      if (query == "Qzalphafoo chloride") {
        return(tibble::tibble(searchValue = query, dtxsid = NA_character_))
      }
      if (!available) {
        return(tibble::tibble())
      }
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1")
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "CONVERTED")),
    .package = "ComptoxR"
  )
  state <- salt_input("Qzalphafoo chloride")
  direct <- run_curation_pipeline(state$clean_data, state$merged_chemical_tags, desalt = TRUE)
  expect_identical(direct$results$parent_lookup_status, "error")
  dir <- withr::local_tempdir()
  run <- function() stage_curate(salt_input("Qzalphafoo chloride"), desalt = TRUE, cache_dir = dir)$resolution_state
  expect_warning(first <- run(), "desalt")
  expect_identical(first$parent_lookup_status, "error")
  available <- TRUE
  expect_identical(run()$parent_dtxsid_candidates, "DTXSID1")
})
