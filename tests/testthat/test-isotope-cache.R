test_that("isotope lookups reuse enrichment and retry only missing names without losing IDs", {
  root <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = file.path(root, "shared"))
  asked <- list()
  available <- c(DTXSID1 = "Radium-226", DTXSID2 = "Cesium-137")
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = query, rank = 9L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      asked <<- c(asked, list(ids))
      if (length(asked) == 2L) {
        return(tibble::tibble(dtxsid = character(), preferredName = character()))
      }
      tibble::tibble(dtxsid = ids, preferredName = unname(available[ids]))
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    .package = "ComptoxR"
  )
  state <- function(data) {
    list(
      cleaning_result = list(cleaned_data = data),
      clean_data = data,
      merged_chemical_tags = list(chemical = "Name"),
      ignored_identifier_cols = "isotope_dtxsid"
    )
  }
  batch <- file.path(root, "batch")
  input <- state(tibble::tibble(chemical = "Radium-226"))
  input$ignored_identifier_cols <- character()
  stage_curate(input, cache_dir = batch, postprocess_candidates = TRUE)
  data <- tibble::tibble(
    chemical = c("Ra-226", "Cs-137", "Ra-226"),
    cleaning_flag = "isotope_match",
    isotope_dtxsid = c("DTXSID1", "DTXSID2", "DTXSID1")
  )
  other <- file.path(root, "other")
  expect_warning(first <- stage_curate(state(data), cache_dir = other), "isotope_names")
  expect_identical(first$resolution_state$preferredName, c("Radium-226", NA, "Radium-226"))
  expect_identical(first$resolution_state$dtxsid, data$isotope_dtxsid)
  recovered <- stage_curate(state(data), cache_dir = other)
  expect_identical(recovered$resolution_state$preferredName, unname(available[data$isotope_dtxsid]))
  expect_identical(asked, list("DTXSID1", "DTXSID2", "DTXSID2"))
  stage_curate(state(data), refresh_cache = TRUE)
  expect_identical(asked[[4]], names(available))
  withr::local_options(concert.chemical_cache = FALSE)
  stage_curate(state(data), cache_dir = batch)
  expect_identical(asked[[5]], "DTXSID2")
  stage_curate(state(data))
  expect_identical(asked[[6]], names(available))
})
