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
      found <- query %in% c("Water", "7732-18-5", "104-71-2", "15-98-5", "135-52-4", "305-13-5")
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(query == "305-13-5", "DTXSID2", ifelse(found, "DTXSID1", NA_character_)),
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
  expect_false(any(cas$row_index == 5))
  expect_true(all(cas$confidence[cas$row_index == 4] == "ambiguous"))
  expect_true(any(cas$row_index == 2 & cas$confidence == "high" & cas$method == "name_fallback"))
  expect_true(any(cas$row_index == 1 & cas$source_column == "chemical" & cas$method == "extracted"))
})

test_that("duplicate CAS routes count once and unsafe digits cannot support a shadow assignment", {
  dir <- withr::local_tempdir()
  rows <- tibble::tibble(
    chemical = c("FDP-S1047-12", "Water7732-18-5", "Mystery (7732-18-5)", "Water", "Water", "FDP-S1047-12", "Water"),
    registry = c("FDP-S1047-12", "7732-18-5", "7732-18-5", "7732-18-5", "FDP-S1047-12", NA, "7732185"),
    id = 1:7
  )
  base <- shadow_run(rows, dir, FALSE)
  expect_null(base$state$cas_shadow)
  run <- shadow_run(rows, dir)
  expect_identical(run$state$resolution_state, base$state$resolution_state)
  expect_identical(run$pending, base$pending)
  expect_identical(run$state$accepted_identity_state, base$state$accepted_identity_state)
  audit <- run$state$cas_shadow
  expect_true(file.exists(file.path(dir, "cas_shadow.csv")))
  expect_identical(audit$shadow_status, c("error", "single", "single", "agree", "single", "error", "agree"))
  expect_identical(audit$independent_hits, c(0L, 1L, 1L, 2L, 1L, 0L, 2L))
  expect_identical(audit$would_hold, c(TRUE, FALSE, FALSE, FALSE, FALSE, TRUE, FALSE))
  expect_true(all(is.na(audit$shadow_accepted_dtxsid[c(1, 6)])))
  expect_equal(sum(run$state$cas_evidence$duplicate_cas), 3)
})

test_that("headless shadow does not penalize independent agreement or corroborate a generic alias with a code", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "input.csv")
  rows <- tibble::tibble(
    chemical = c("Water (7732-18-5)", "Fragrance", "Water", "FDP-S1047-12"),
    registry = c("7732-18-5", "FDP-S1047-12", "CAS 7732-18-5", "FDP-S1047-12")
  )
  readr::write_csv(rows, input)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(query == "FDP-S1047-12", NA_character_, "DTXSID1"),
        preferredName = "Water",
        rank = 9L
      )
    },
    .package = "ComptoxR"
  )
  withr::local_options(concert.cas_evidence = "shadow")
  out <- curate_headless(
    input,
    tag_map = list(chemical = "Name", registry = "CASRN"),
    header_row = 1L,
    row_flags = data.frame(name = "FDP-S1047-12", casrn = "104-71-2", flag = "FOLLOW-UP", reason = "check code"),
    write_files = FALSE,
    verbose = FALSE
  )
  expect_identical(out$cas_shadow$shadow_status[1:3], c("agree", "single", "agree"))
  expect_identical(out$cas_shadow$independent_hits[1:3], c(2L, 1L, 2L))
  expect_identical(out$cas_shadow$would_hold, c(FALSE, TRUE, FALSE, FALSE))
  expect_true(out$cas_shadow$protected[4])
  expect_identical(
    out$cas_evidence$casrn[out$cas_evidence$duplicate_cas & out$cas_evidence$row_index == 1],
    "7732-18-5"
  )
})

test_that("CAS-shaped exact queries cannot vote twice even with cleaning disabled", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "input.csv")
  rows <- tibble::tibble(chemical = rep("7732-18-5", 500), registry = "7732-18-5", id = 1:500)
  readr::write_csv(rows, input)
  withr::local_options(concert.cas_evidence = "shadow")
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = "Water", rank = 9L)
    },
    .package = "ComptoxR"
  )
  result <- curate_headless(
    input,
    tag_map = list(chemical = "Name", registry = "CASRN"),
    header_row = 1L,
    cleaning_steps = list(
      unicode = FALSE,
      whitespace = FALSE,
      cas = FALSE,
      names = FALSE,
      synonyms = FALSE,
      isotopes = FALSE,
      multi = FALSE,
      chiral = FALSE,
      truncated = FALSE
    ),
    verbose = FALSE,
    write_files = FALSE
  )
  expect_equal(sum(result$cas_shadow$duplicate_cas), 500)
  expect_equal(sum(result$cas_shadow$shadow_status == "single"), 500)
  expect_identical(result$cas_shadow$shadow_accepted_dtxsid, result$cas_shadow$current_accepted_dtxsid)
})

test_that("shadow totals omit conflicts already prevented during live lookup", {
  dir <- withr::local_tempdir()
  rows <- tibble::tibble(chemical = c("T-305a tracer : 1,3,5", "FDP-S1047-12"), registry = c("7732-18-5", NA))
  out <- shadow_run(rows, dir)
  report <- readLines(file.path(dir, "status.md"))
  expect_true(any(grepl("CAS evidence in shadow mode", report, fixed = TRUE)))
  expect_true(any(grepl("Would hold 1", report, fixed = TRUE)))
  expect_true(any(grepl("cas_shadow.csv", report, fixed = TRUE)))
  expect_identical(out$state$cas_shadow$current_status[1], "single")
  expect_equal(sum(out$state$cas_shadow$would_accept), 0)
})

test_that("source-only inputs have an empty CAS evidence table and unchanged decisions", {
  input <- withr::local_tempfile(fileext = ".csv")
  writeLines(c("source,other", "unassigned,x", "unknown,y"), input)
  withr::local_options(concert.cas_evidence = "shadow")
  out <- curate_headless(
    input,
    tag_map = list(source = "DTXSID"),
    header_row = 1L,
    offline = TRUE,
    write_files = FALSE,
    verbose = FALSE
  )
  expect_equal(nrow(out$cas_evidence), 0L)
  expect_identical(out$cas_evidence$casrn, character())
  expect_identical(out$cas_shadow$independent_hits, c(0L, 0L))
  expect_identical(out$cas_shadow$current_status, out$cas_shadow$shadow_status)
})

test_that("live name fallback never combines a tracer code with separate locants", {
  dir <- withr::local_tempdir()
  rows <- tibble::tibble(
    chemical = c(
      "T-305a tracer : 1,3,5 - Naphthalenetris ulfonic acis sodium salt",
      "305,135",
      "305 135",
      "Water7732185",
      "Water7732-18-5"
    ),
    registry = "7732-18-5"
  )
  run <- shadow_run(rows, dir, shadow = FALSE)
  rs <- run$state$resolution_state
  expect_true(all(is.na(rs$dtxsid_chemical[1:3])))
  expect_identical(rs$dtxsid_chemical[4:5], c("DTXSID1", "DTXSID1"))
  expect_identical(rs$consensus_status[1:3], rep("single", 3))
})

test_that("cleaning keeps CAS field repairs separate from numbers scattered through text", {
  rows <- tibble::tibble(
    chemical = c("T-305a tracer : 1,3,5", "Water (CAS 7732-18-5)", rep("Water", 6)),
    registry = c(
      "T-305a tracer : 1,3,5",
      "305 135",
      "305,135",
      "7732-18-*5",
      "773 2-18-5",
      "7732.18.5",
      "7732 - 18 - 5",
      "grade 2 (CAS 7732-18-5)"
    )
  )
  clean <- run_cleaning_pipeline(rows, list(chemical = "Name", registry = "CASRN"))$cleaned_data
  expect_identical(clean$registry, c(rep(NA_character_, 3), rep("7732-18-5", 5)))
  expect_identical(clean$cas_extract_chemical[1:2], c(NA_character_, "7732-18-5"))
})

test_that("repeating one CAS in any number of fields cannot raise live consensus confidence", {
  withr::local_options(concert.cas_evidence = FALSE)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = "Water", rank = 9L)
    },
    .package = "ComptoxR"
  )
  for (count in c(1L, 2L, 16L)) {
    fields <- paste0("registry_", seq_len(count))
    rows <- tibble::as_tibble(stats::setNames(rep(list(c("7732-18-5", "7732185")), count), fields))
    tags <- stats::setNames(rep(list("CASRN"), count), fields)
    result <- run_curation_pipeline(rows, tags)
    rs <- result$results
    expect_identical(rs$consensus_status, c("single", "single"))
    expect_identical(rs$qc_tier, c(1L, 1L))
    expect_identical(rs$consensus_dtxsid, c("DTXSID1", "DTXSID1"))
    expect_length(find_dtxsid_cols(rs), count)
    expect_true(all(unlist(rs[find_dtxsid_cols(rs)]) == "DTXSID1"))
  }
})

test_that("a CAS returned as a synonym part cannot corroborate the same registered number", {
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = "Water", rank = 9L)
    },
    .package = "ComptoxR"
  )
  rows <- tibble::tibble(registry = "7732-18-5", aliases = c("7732-18-5; 7732185", "Water; Aqua"))
  result <- run_curation_pipeline(rows, list(registry = "CASRN", aliases = "Synonym"))
  expect_identical(result$results$consensus_status, c("single", "agree"))
  expect_identical(result$results$dtxsid_aliases, rep("DTXSID1", 2))
})

test_that("CAS vote suppression retains conflicting identities and independent name evidence", {
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(query == "7732185", "DTXSID2", "DTXSID1"),
        preferredName = "Water",
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  rows <- tibble::tibble(chemical = c("Water", "7732185"), registry = "7732-18-5", backup = "7732-18-5")
  tags <- list(chemical = "Name", registry = "CASRN", backup = "CASRN")
  result <- run_curation_pipeline(rows, tags)$results
  expect_identical(result$consensus_status, c("agree", "disagree"))
  expect_identical(result$qc_tier, c(1L, 3L))
  expect_identical(result$dtxsid_backup, result$dtxsid_registry)
  expect_identical(result$dtxsid_chemical, c("DTXSID1", "DTXSID2"))
})
