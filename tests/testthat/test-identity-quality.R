quality_run <- function(rows, lookup, dir, ...) {
  input <- file.path(dir, "input.csv")
  readr::write_csv(rows, input, na = "")
  file <- file.path(dir, "decisions.R")
  writeLines(
    c(sprintf("input_path <- %s", deparse(input)), 'tag_map <- list(chemical="Name", cas="CASRN")', "header_row <- 1L"),
    file
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = lookup,
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    .package = "ComptoxR"
  )
  curate_iterate(file, group_review = TRUE, verbose = FALSE, ...)
}

quality_answer <- function(query, preferred, id = "DTXSID3041790") {
  tibble::tibble(searchValue = query, dtxsid = id, preferredName = preferred, rank = 9L)
}

test_that("generic descriptions and ambiguous abbreviations retain candidates until corroborated", {
  rows <- tibble::tibble(
    chemical = c("Fragrance", "pigment red", "PLA", "Fragrance", "Citronellal"),
    cas = c(NA, NA, NA, "106-23-0", NA),
    id = 1:5
  )
  out <- quality_run(rows, function(query) quality_answer(query, "Citronellal"), withr::local_tempdir())
  expect_identical(out$pending$row_index, 1:3)
  expect_identical(out$state$accepted_identity_state$identity_eligible, c(FALSE, FALSE, FALSE, TRUE, TRUE))
  expect_true(all(out$state$resolution_state$consensus_dtxsid == "DTXSID3041790"))
  expect_true(all(out$pending$verification_status == "insufficient_evidence"))
})
