shadow_run <- function(rows, dir, shadow = TRUE) {
  input <- file.path(dir, "input.csv")
  readr::write_csv(rows, input, na = "")
  decisions <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical = "Name", registry = "CASRN")',
      "header_row <- 1L"
    ),
    decisions
  )
  withr::local_options(concert.cas_evidence = if (shadow) "shadow" else FALSE)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      found <- query %in% c("Water", "7732-18-5", "104-71-2", "15-98-5", "135-52-4")
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(found, "DTXSID1", NA_character_),
        preferredName = ifelse(found, "Water", NA_character_),
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    .package = "ComptoxR"
  )
  curate_iterate(decisions, verbose = FALSE)
}

test_that("CAS shadow keeps raw provenance and distinguishes repairs from unsupported reconstructions", {
  rows <- tibble::tibble(
    chemical = c(
      "Water (CAS 7732-18-5)",
      "Water7732-18-5",
      "FDP-S1047-12",
      "CI 15985",
      "1,3-Bis(hydroxymethyl)-5,5-dimethylimidazolidine-2,4-dione",
      "Water",
      "Water"
    ),
    registry = c("7732-18-*5", NA, "FDP-S1047-12", NA, NA, "7732185", "CAS No. 7732-18-5")
  )
  dir <- withr::local_tempdir()
  run <- shadow_run(rows, dir)
  evidence <- run$state$cas_evidence
  expect_true(file.exists(file.path(dir, "cas_evidence.csv")))
  cas <- evidence[!is.na(evidence$casrn), ]
  field <- cas[cas$lookup_column == "registry", ]
  expect_identical(field$confidence, c("repaired", "ambiguous", "repaired", "high"))
  expect_identical(field$original_value, rows$registry[c(1, 3, 6, 7)])
  expect_identical(cas$confidence[cas$row_index == 5], "rejected")
  expect_true(all(cas$confidence[cas$row_index == 4] == "ambiguous"))
  expect_true(any(cas$row_index == 2 & cas$confidence == "high" & cas$method == "name_fallback"))
  expect_true(any(cas$row_index == 1 & cas$source_column == "chemical" & cas$method == "extracted"))
})
