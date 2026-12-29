context_example <- function(dir, input, enabled = TRUE, headless = FALSE, context = NULL) {
  path <- file.path(dir, "input.csv")
  readr::write_csv(input, path)
  withr::local_options(
    concert.cas_only = if (enabled) "shadow" else FALSE,
    concert.cas_context = context,
    concert.cichem_path = FALSE,
    concert.chemical_cache = FALSE,
    ComptoxR.dsstox_path = file.path(dir, "local.duckdb")
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      i <- match(query, c("50-28-2", "14808-60-7", "7631-86-9", "17beta-Estradiol", "Silica", "Quartz substrate"))
      tibble::tibble(
        searchValue = query,
        dtxsid = c(
          "DTXSID0020573",
          "DTXSID3032040",
          "DTXSID1029677",
          "DTXSID0020573",
          "DTXSID1029677",
          "DTXSID3032040"
        )[i],
        preferredName = c("17beta-Estradiol", "Quartz (SiO2)", "Silica", "17beta-Estradiol", "Silica", "Quartz")[i],
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    dss_connect = function(...) stop("no local data"),
    .package = "ComptoxR"
  )
  if (headless) {
    return(curate_headless(
      path,
      tag_map = list(chemical = "Name", registry = "CASRN"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE
    ))
  }
  decisions <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(path)),
      'tag_map <- list(chemical = "Name", registry = "CASRN")',
      "header_row <- 1L"
    ),
    decisions
  )
  curate_iterate(decisions, group_review = TRUE, verbose = FALSE)
}

test_that("CAS-only diagnostics count distinct identities without changing pending or accepted decisions", {
  dir <- withr::local_tempdir()
  input <- tibble::tibble(
    chemical = c("Silica Substrate", "Silica substrate", "Silica Substrate", "17beta-Estradiol"),
    registry = c("50-28-2", "14808-60-7", "14808-60-7", "50-28-2"),
    seq = 1:4
  )
  live <- context_example(dir, input, FALSE)
  expect_null(live$state$cas_only_shadow)
  expect_false(file.exists(file.path(dir, "cas_only_shadow.csv")))
  shadow <- context_example(dir, input)
  expect_identical(shadow$pending, live$pending)
  expect_identical(shadow$state$accepted_identity_state, live$state$accepted_identity_state)
  report <- shadow$state$cas_only_shadow
  expect_true(file.exists(file.path(dir, "cas_only_shadow.csv")))
  expect_identical(report$original_row_id, 1:3)
  expect_identical(report$distinct_ids, rep(2L, 3))
  expect_identical(report$peer_conflict, c(TRUE, FALSE, FALSE))
  expect_identical(report$original_cas, input$registry[1:3])
  expect_identical(report$dtxsid, c("DTXSID0020573", "DTXSID3032040", "DTXSID3032040"))
})

test_that("original registry composition distinguishes a missing element from other forms and unknowns", {
  dir <- withr::local_tempdir()
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = file.path(dir, "local.duckdb"))
  DBI::dbWriteTable(
    con,
    "dsstox",
    data.frame(
      DTXSID = rep(c("DTXSID0020573", "DTXSID3032040"), each = 3),
      parent_col = rep(c("CASRN", "MOLECULAR_FORMULA", "SMILES"), 2),
      values = c("50-28-2", "C18H24O2", NA, "14808-60-7", "O2Si", "O=[Si]=O")
    )
  )
  DBI::dbDisconnect(con, shutdown = TRUE)
  result <- context_example(
    dir,
    tibble::tibble(
      chemical = c("Unknown specimen", "Silica Substrate", "Silica substrate", "Silica Substrate", "Proprietary"),
      registry = c("none", "50-28-2", "14808-60-7", "7631-86-9", "50-28-2")
    ),
    headless = FALSE
  )
  expect_identical(
    result$state$accepted_identity_state$accepted_dtxsid[2:4],
    c(NA_character_, "DTXSID3032040", "DTXSID1029677")
  )
  expect_match(result$state$accepted_identity_state$identity_blockers[2], "identity_verification")
  report <- result$state$cas_only_shadow
  expect_identical(report$family_check, c("missing_element", "element_present", "unavailable", "unknown"))
  expect_identical(report$action, c("would_hold", "review_variants", "review_variants", "unassessed"))
  expect_identical(report$expected_element, c("Si", "Si", "Si", NA_character_))
})

test_that("keyed product context raises priority without multiplying rows or deciding identity", {
  dir <- withr::local_tempdir()
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = file.path(dir, "local.duckdb"))
  DBI::dbWriteTable(
    con,
    "dsstox",
    data.frame(
      DTXSID = "DTXSID0020573",
      parent_col = c("CASRN", "MOLECULAR_FORMULA"),
      values = c("50-28-2", "C18H24O2")
    )
  )
  DBI::dbDisconnect(con, shutdown = TRUE)
  input <- tibble::tibble(
    chemical = c("Silica Substrate", "Silica substrate", "Undisclosed carrier"),
    registry = "50-28-2",
    source_pair_id = c("first", "other", "third")
  )
  context <- tibble::tibble(
    source_pair_id = c("third", "first"),
    trade_name = c("Sand", "Sand (Proppant)"),
    purpose = "Proppant"
  )
  out <- context_example(dir, input, headless = TRUE, context = context)$cas_only_shadow
  expect_identical(out$trade_name, c("Sand (Proppant)", NA, "Sand"))
  expect_identical(out$priority, c("high", "medium", "low"))
  expect_identical(out$action, c("would_hold", "would_hold", "unassessed"))
  expect_identical(out$purpose, c("Proppant", NA, "Proppant"))
})

test_that("a corroborated name and CAS produce a typed empty CAS-only report", {
  out <- context_example(
    withr::local_tempdir(),
    tibble::tibble(chemical = "17beta-Estradiol", registry = "50-28-2"),
    headless = TRUE
  )
  expect_equal(nrow(out$cas_only_shadow), 0)
  expect_type(out$cas_only_shadow$action, "character")
})

test_that("a second element can conflict and possible mixtures go to composition review", {
  dir <- withr::local_tempdir()
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = file.path(dir, "local.duckdb"))
  DBI::dbWriteTable(
    con,
    "dsstox",
    data.frame(DTXSID = "DTXSID3032040", parent_col = c("CASRN", "MOLECULAR_FORMULA"), values = c("14808-60-7", "O2Si"))
  )
  DBI::dbDisconnect(con, shutdown = TRUE)
  input <- tibble::tibble(
    chemical = c("Silicon chloride", "Sodium sulfate solution"),
    registry = "14808-60-7",
    source_pair_id = c("first", "second")
  )
  context <- tibble::tibble(
    source_pair_id = c("first", "first"),
    trade_name = c("Silicon chloride", "Sand"),
    purpose = "Proppant"
  )
  out <- context_example(dir, input, headless = TRUE, context = context)$cas_only_shadow
  expect_identical(out$action, c("would_hold", "review_composition"))
  expect_identical(out$missing_elements, c("Cl", "Na; S"))
  expect_true(all(is.na(out$trade_name)))
})

test_that("substrate is retained and a shorter query supplies review evidence only after a miss", {
  input <- tibble::tibble(
    chemical = c("Silica substrate", "Silica Substrate", "Silica", "Quartz substrate", "Substrate"),
    registry = c("50-28-2", "14808-60-7", "7631-86-9", "14808-60-7", NA_character_)
  )
  out <- context_example(withr::local_tempdir(), input, headless = TRUE)
  expect_identical(out$data$chemical, input$chemical)
  audit <- out$data$name_lookup_audit_chemical
  expect_match(audit[1], "Silica substrate.*Silica.*DTXSID1029677")
  expect_match(audit[2], "Substrate")
  expect_true(all(is.na(audit[c(3, 4, 5)])))
  expect_identical(out$data$dtxsid_chemical[4], "DTXSID3032040")
  expect_identical(out$data$consensus_dtxsid[2], "DTXSID3032040")
  expect_identical(out$data$verification_reason[1], "cas_family_conflict")
})

test_that("product context ranks held groups even when the optional CSV is off", {
  dir <- withr::local_tempdir()
  input <- tibble::tibble(
    chemical = c("Silica Substrate", "Silica substrate", "Silica substrate"),
    registry = c("50-28-2", "50-28-2", "14808-60-7"),
    source_pair_id = c("f1", "f2", "f3")
  )
  context <- tibble::tibble(source_pair_id = "f2", purpose = "Proppant", trade_name = "Sand")
  result <- context_example(dir, input, enabled = FALSE, context = context)
  expect_setequal(result$pending$row_index, 1:2)
  expect_true(all(grepl("DTXSID0020573", result$pending$candidates)))
  groups <- read.csv(file.path(dir, "review_groups.csv"))
  expect_identical(groups$priority, c("high", "medium"))
  expect_identical(groups$source_rows, 2:1)
})

test_that("an unanswered primary search preserves prior qualifier evidence and skips descriptor stripping", {
  withr::local_options(concert.chemical_cache = FALSE, concert.cichem_path = FALSE)
  asked <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      if (any(query %in% c("D-Limonene (technical grade)", "Silica Substrate"))) {
        return(tibble::tibble())
      }
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(query == "D-Limonene", "DTXSID1020778", "DTXSID3050496"),
        preferredName = query,
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  df <- data.frame(
    chemical = c("D-Limonene (technical grade)", "Silica Substrate"),
    registry = c("94266-47-4", NA_character_)
  )
  result <- suppressWarnings(run_curation_pipeline(df, list(chemical = "Name", registry = "CASRN")))$results
  expect_true("D-Limonene" %in% asked)
  expect_false("Silica" %in% asked)
  expect_identical(result$dtxsid_chemical[1], "DTXSID1020778")
  expect_true(is.na(result$consensus_dtxsid[1]))
  expect_true(all(result$name_lookup_failed))
})

test_that("disconnected registry structures do not prove a resin is a discrete compound", {
  dir <- withr::local_tempdir()
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = file.path(dir, "local.duckdb"))
  DBI::dbWriteTable(
    con,
    "dsstox",
    data.frame(
      DTXSID = "DTXSID50960064",
      parent_col = c("CASRN", "MOLECULAR_FORMULA", "SMILES"),
      values = c("39382-25-7", "C25H32O8", "OC(=O)C=CC(O)=O.CC(C)(C1=CC=C(OCCCO)C=C1)C1=CC=C(OCCCO)C=C1")
    )
  )
  DBI::dbDisconnect(con, shutdown = TRUE)
  withr::local_options(
    concert.chemical_cache = FALSE,
    concert.cichem_path = FALSE,
    ComptoxR.dsstox_path = file.path(dir, "local.duckdb")
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(query == "39382-25-7", "DTXSID50960064", NA_character_),
        preferredName = "But-2-enedioic acid complex",
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  result <- run_curation_pipeline(
    data.frame(chemical = "Bisphenol A fumarate resin", registry = "39382-25-7"),
    list(chemical = "Name", registry = "CASRN")
  )$results
  expect_false(result$verification_reason %in% "cas_family_conflict")
})

test_that("a clay stabilizer describes a purpose, not a mineral ingredient", {
  dir <- withr::local_tempdir()
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = file.path(dir, "local.duckdb"))
  DBI::dbWriteTable(
    con,
    "dsstox",
    data.frame(
      DTXSID = "DTXSID0020573",
      parent_col = c("CASRN", "MOLECULAR_FORMULA"),
      values = c("50-28-2", "C18H24O2")
    )
  )
  DBI::dbDisconnect(con, shutdown = TRUE)
  input <- tibble::tibble(
    chemical = c("Organophilic Clay", "Green Clay Stabilizer", "Oganophilic Clay"),
    registry = "50-28-2"
  )
  report <- context_example(dir, input, headless = TRUE)$cas_only_shadow
  expect_identical(report$action, c("would_hold", "unassessed", "would_hold"))
})

test_that("a missing comparison remains retryable without contradicting the supplied CAS", {
  withr::local_options(concert.chemical_cache = FALSE, concert.cichem_path = FALSE)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      if ("Crystalline silica" %in% query) {
        return(tibble::tibble())
      }
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(query == "14808-60-7", "DTXSID3032040", NA_character_),
        preferredName = "Quartz",
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  result <- suppressWarnings(run_curation_pipeline(
    data.frame(chemical = "Crystalline silica substrate", registry = "14808-60-7"),
    list(chemical = "Name", registry = "CASRN")
  ))$results
  expect_true(result$name_lookup_failed)
  expect_identical(result$verification_status, "lookup_failed")
  expect_identical(result$verification_reason, "name_check_failed")
  expect_identical(result$consensus_dtxsid, "DTXSID3032040")
})
