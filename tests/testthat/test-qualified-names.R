test_that("refining and composition qualifiers survive both cleaning passes", {
  x <- c(
    "Distillates (petroleum, hydrotreated light)",
    "Silicon dioxide (crystalline)",
    "White mineral oil (petroleum)",
    "Potassium (reagent)"
  )
  out <- run_cleaning_pipeline(tibble::tibble(chemical = x), tag_map = list(chemical = "Name"))
  expect_equal(out$cleaned_data$chemical, c(x[1:3], "Potassium"))
})

test_that("qualified matches repair false disagreements and expose false agreements", {
  withr::local_options(concert.cichem_path = FALSE, concert.chemical_cache = FALSE)
  input <- tibble::tibble(
    name = c(
      "Distillates (petroleum, hydrotreated light)",
      "Silicon Dioxide (Crystalline)",
      "White mineral oil (petroleum)",
      "Water (petroleum)"
    ),
    cas = c("64742-47-8", "60676-86-0", "8042-47-5", NA_character_)
  )
  lookup <- c(
    "Distillates (petroleum), hydrotreated light" = "DTXSID1",
    "64742-47-8" = "DTXSID1",
    "Distillates" = "DTXSID9",
    "Silicon Dioxide (Crystalline)" = "DTXSID2",
    "Silicon Dioxide" = "DTXSID3",
    "60676-86-0" = "DTXSID3",
    "White mineral oil (petroleum)" = "DTXSID4",
    "8042-47-5" = "DTXSID4",
    "Water" = "DTXSID5"
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = unname(lookup[query]),
        preferredName = ifelse(is.na(lookup[query]), NA_character_, query),
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    .package = "ComptoxR"
  )
  out <- run_curation_pipeline(input, list(name = "Name", cas = "CASRN"))$results
  expect_identical(out$dtxsid_name, paste0("DTXSID", c(1, 2, 4, 5)))
  expect_identical(out$consensus_status, c("agree", "disagree", "agree", "disagree"))
  expect_identical(out$source_tier_name, c("exact", "exact", "exact", "qualifier_fallback"))
})

test_that("nested descriptive annotations stay in the extraction audit, not in a literal query", {
  detail <- "a refined petroleum fraction boiling from 100 deg c to 120 deg c (212 deg f to 248 deg f)."
  name <- paste0("Distillates (petroleum), hydrotreated light [", detail, "]")
  out <- run_cleaning_pipeline(tibble::tibble(chemical = name), tag_map = list(chemical = "Name"))
  expect_identical(out$cleaned_data$chemical, "Distillates (petroleum), hydrotreated light")
  expect_identical(out$cleaned_data$formula_extract_chemical, detail)
  expect_true(any(out$audit_trail$step == "strip_terminal_enclosures"))
})

test_that("unqualified ethanolamide families cannot imply a specific feedstock", {
  withr::local_options(concert.cichem_path = FALSE, concert.chemical_cache = FALSE)
  input <- tibble::tibble(name = c("Diethanolamide", "DIETHANOLAMIDE", "Coco amides", "Diethanolamides"))
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      skeleton <- query == "DIETHANOLAMIDE"
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(skeleton, "DTXSID1", "DTXSID2"),
        preferredName = ifelse(
          skeleton,
          "Derivative",
          ifelse(query == "Diethanolamides", "Diethanolamide", "Coco amides")
        ),
        searchName = ifelse(skeleton, "InChIKey Skeleton", "Synonym"),
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  out <- run_curation_pipeline(input, list(name = "Name"))$results
  expect_identical(
    out$verification_reason,
    c("generic_description", "generic_description", NA_character_, NA_character_)
  )
})

test_that("existing isomer fallback keys preserve their cached punctuation", {
  withr::local_options(concert.cichem_path = FALSE, concert.chemical_cache = FALSE)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(query == "Sorbitan,", "DTXSID1", NA_character_),
        preferredName = query,
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  rs <- run_curation_pipeline(tibble::tibble(name = "Sorbitan, (Z)"), list(name = "Name"))$results
  expect_identical(rs$searchName, "Sorbitan,")
})
