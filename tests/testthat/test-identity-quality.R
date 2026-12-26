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

test_that("whole registered names keep the cleaning warning without a spurious split", {
  oil <- "Terpenes and Terpenoids, sweet Orange-oil"
  rows <- tibble::tibble(
    chemical = c(oil, "Testosterone and its esters", "Lead and Zinc", oil),
    cas = c("68647-72-3", "58-22-0", "64-17-5", NA),
    id = 1:4
  )
  lookup <- function(query) {
    preferred <- ifelse(
      query %in% c(oil, "68647-72-3"),
      tolower(oil),
      ifelse(query %in% c("58-22-0", "Testosterone and its esters"), "Testosterone", "Lead and Zinc")
    )
    quality_answer(query, preferred)
  }
  out <- quality_run(rows, lookup, withr::local_tempdir())
  expect_identical(out$pending$row_index, 2:4)
  expect_true(all(out$pending$pending_type == "multi_analyte"))
  rs <- out$state$resolution_state
  expect_match(rs$cleaning_flag[1], "potential multi-analyte")
  expect_identical(rs$split_suppression_reason[1], "registered_name_and_cas")
  expect_identical(out$state$accepted_identity_state$identity_eligible, c(TRUE, FALSE, FALSE, FALSE))
})

test_that("failed CAS verification and inconsistent assignments stay provisional on replay", {
  dir <- withr::local_tempdir()
  rows <- tibble::tibble(
    chemical = c("PLA", "Lactide", "Amylase", "Unknownsample"),
    cas = c("615-95-2", "0615-95-2", "9014-71-5", NA),
    id = 1:4
  )
  lookup <- function(query) {
    if (any(grepl("^[0-9]", query))) {
      stop("unavailable")
    }
    quality_answer(
      query,
      query,
      c("DTXSID7031903", "DTXSID7041253", "DTXSID3", NA_character_)[match(query, rows$chemical)]
    )
  }
  run <- function() suppressWarnings(quality_run(rows, lookup, dir))
  first <- run()
  expect_identical(
    first$pending$verification_status,
    c("conflicting_identity", "conflicting_identity", "lookup_failed", "verified_no_match")
  )
  expect_false(any(first$state$accepted_identity_state$identity_eligible))
  expect_true(all(first$state$resolution_state$cas_lookup_failed[1:3]))
  expect_identical(run()$pending$verification_status, first$pending$verification_status)
})

test_that("name-only headless runs separate failed queries from unsupported synonyms", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,id", "Fragrance,1", "Unmatchedname,2"), input)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) quality_answer(query, "Citronellal"),
    .package = "ComptoxR"
  )
  run <- function(offline) {
    suppressWarnings(curate_headless(
      input,
      header_row = 1L,
      tag_map = list(chemical = "Name"),
      write_files = FALSE,
      offline = offline,
      verbose = FALSE
    ))
  }
  expect_identical(run(FALSE)$data$verification_reason[1], "generic_description")
  expect_identical(run(TRUE)$data$verification_status, rep("lookup_failed", 2))
})

test_that("grouped warnings retain equivalent rows and separate held identities from accepted matches", {
  dir <- withr::local_tempdir()
  rows <- tibble::tibble(
    chemical = c("Aliaslabel", "Aliaslabel", "Aliaslabel", "Fragrance", "Acetone; dimethyl ketone"),
    cas = c(NA, NA, NA, NA, "67-64-1"),
    id = 1:5,
    source = c("A", "A", "B", "A", "A")
  )
  lookup <- function(query) {
    quality_answer(
      query,
      ifelse(query == "67-64-1", "Acetone", "Citronellal"),
      ifelse(query == "Acetone; dimethyl ketone", NA_character_, "DTXSID3041790")
    )
  }
  out <- quality_run(rows, lookup, dir)
  pending <- utils::read.csv(file.path(dir, "review_groups.csv"))
  expect_identical(pending$priority, "critical")
  expect_match(pending$candidates, "DTXSID3041790.*Citronellal")
  warnings <- utils::read.csv(file.path(dir, "similarity_groups.csv"))
  expect_equal(warnings$n_rows, c(2, 1, 1))
  expect_identical(warnings$source_rows, c("1; 2", "3", "5"))
  expect_identical(warnings$priority, c("medium", "medium", "low"))
  expect_true(any(grepl(warnings$review_group[1], readLines(file.path(dir, "review_groups.html")), fixed = TRUE)))
})

test_that("short aliases and generic terms are checked on the matched name across search columns", {
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      quality_answer(query, "Citronellal", ifelse(query == "Unknownalias", NA_character_, "DTXSID3041790"))
    },
    .package = "ComptoxR"
  )
  for (tag in c("Name", "Synonym", "Other")) {
    data <- tibble::tibble(term = c("Fragrance", "pla", "pLa", "Citronellal", "pla"), cas = c(rep(NA, 4), "106-23-0"))
    if (tag == "Synonym") {
      data$term[1:2] <- paste("Unknownalias;", data$term[1:2])
    }
    out <- run_curation_pipeline(data, list(term = tag, cas = "CASRN"))$results
    expect_identical(
      out$verification_reason,
      c("generic_description", "ambiguous_abbreviation", "ambiguous_abbreviation", NA, NA),
      info = tag
    )
    expect_true(all(out$consensus_dtxsid == "DTXSID3041790"))
  }
})

test_that("scoring cannot bypass the generic or short alias review hold", {
  data <- data.frame(
    chemical = c("Fragrance", "PLA", "pla", "lead"),
    other = "Xylene",
    consensus_status = "disagree",
    consensus_dtxsid = NA_character_,
    consensus_source = NA_character_,
    dtxsid_chemical = "DTXSID1",
    preferredName_chemical = c(rep("Citronellal", 3), "Lead"),
    rank_chemical = 9L,
    dtxsid_other = "DTXSID2",
    preferredName_other = "Xylene",
    verification_reason = c(NA, NA, "cas_lookup_failed", NA)
  )
  cache <- data.frame(dtxsid = "DTXSID1", synonyms = "Fragrance|PLA|lead")
  out <- classify_auto_resolve(
    data,
    cache,
    c("dtxsid_chemical", "dtxsid_other"),
    list(chemical = "Name", other = "Other")
  )
  expect_identical(out$verification_reason, c("generic_description", "ambiguous_abbreviation", "cas_lookup_failed", NA))
  expect_identical(out$verification_status[1:2], rep("insufficient_evidence", 2))
  expect_identical(out$consensus_dtxsid, rep("DTXSID1", 4))
})
