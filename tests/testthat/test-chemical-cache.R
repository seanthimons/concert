chemical_state <- function(names, note = "private") {
  data <- tibble::tibble(chemical = names, note = note)
  list(cleaning_result = list(cleaned_data = data), clean_data = data, merged_chemical_tags = list(chemical = "Name"))
}

test_that("chemical searches survive separate runs and upgrades without sharing source rows", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  asked <- character()
  version <- "1"
  local_mocked_bindings(comptoxr_cache_version = function() version)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = query, rank = 9L)
    },
    .package = "ComptoxR"
  )
  run <- function(names, ...) {
    stage_curate(chemical_state(names, version), ...)$resolution_state
  }
  run(c("Arsenic", "Water"), cache_dir = withr::local_tempdir())
  version <- "2"
  asked <- character()
  second <- run(c("Water", "Lead"), cache_dir = withr::local_tempdir())
  expect_identical(asked, "Lead")
  expect_identical(second$note, c("2", "2"))
  expect_identical(second$consensus_dtxsid, rep("DTXSID1", 2))
  asked <- character()
  run("Water", refresh_cache = TRUE)
  run(c("Lead", "Arsenic", "Water"))
  expect_identical(asked, "Water")
  withr::local_options(concert.chemical_cache = FALSE)
  run("Lead")
  expect_identical(asked, c("Water", "Lead"))
})

test_that("details and synonyms are reused only for the requested candidate IDs", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  details <- synonyms <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = paste0("DTXSID", match(query, c("Water", "Lead"))),
        preferredName = query,
        rank = 9L
      )
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      details <<- c(details, ids)
      tibble::tibble(dtxsid = ids, preferredName = ids)
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) {
      synonyms <<- c(synonyms, ids)
      tibble::tibble(dtxsid = ids)
    },
    .package = "ComptoxR"
  )
  stage_curate(chemical_state(c("Water", "Lead")), postprocess_candidates = TRUE)
  out <- stage_curate(chemical_state("Lead"), postprocess_candidates = TRUE)
  expect_identical(out$enrichment_cache$dtxsid, "DTXSID2")
  expect_identical(details, c("DTXSID1", "DTXSID2"))
  expect_identical(synonyms, details)
})

test_that("curate_iterate reuses chemical responses across batches and keeps decisions local", {
  root <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = file.path(root, "shared"))
  queried <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      queried <<- c(queried, query)
      tibble::tibble(searchValue = query, dtxsid = "DTXSID8021482", preferredName = query, rank = 9L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      tibble::tibble(dtxsid = ids, preferredName = "Acetone")
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    .package = "ComptoxR"
  )
  run <- function(id) {
    dir <- file.path(root, id)
    dir.create(dir)
    input <- file.path(dir, "input.csv")
    readr::write_csv(tibble::tibble(chemical = "Acetone", source_pair_id = id, result = "5"), input)
    decisions <- file.path(dir, "decisions.R")
    writeLines(
      c(sprintf("input_path <- %s", deparse(input)), 'tag_map <- list(chemical = "Name")', "header_row <- 1L"),
      decisions
    )
    curate_iterate(decisions, verbose = FALSE)
    utils::read.csv(file.path(dir, "identity_review.csv"), colClasses = "character")
  }
  first <- run("first")
  second <- run("second")
  expect_identical(queried, "Acetone")
  expect_identical(first$source_pair_id, "first")
  expect_identical(second$source_pair_id, "second")
  expect_identical(second$consensus_dtxsid, "DTXSID8021482")
})
