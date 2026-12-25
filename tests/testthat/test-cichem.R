cichem_fixture <- function(dir) {
  path <- file.path(dir, "cichem.duckdb")
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = path)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbExecute(con, "CREATE SCHEMA cichem_views")
  DBI::dbExecute(
    con,
    "
    CREATE TABLE cichem_views.mv_chemical_compounds AS
    SELECT * FROM (VALUES
      (1, 'CICHEM000201822', 'Bisphenol A'),
      (2, 'CICHEM000000002', 'Other compound')
    ) AS t(chemical_id, cichem_id, primary_name),
    (SELECT NULL::VARCHAR AS systematic_name, NULL::VARCHAR AS inchikey, NULL::VARCHAR AS cicomp_id)"
  )
  DBI::dbExecute(
    con,
    "
    CREATE TABLE cichem_views.mv_chemical_identifiers AS
    SELECT * FROM (VALUES
      (1, 'dtxsid', 'DTXSID7020182', TRUE),
      (1, 'cas_rn', '80-05-7', TRUE),
      (1, 'synonym', 'BPA', TRUE),
      (1, 'synonym', 'Shared', TRUE),
      (2, 'synonym', 'Shared', TRUE),
      (2, 'dtxsid', 'DTXSID2', TRUE),
      (2, 'dtxsid', 'DTXSID3', TRUE)
    ) AS t(chemical_id, type_name, value, active)"
  )
  path
}

test_that("CICHEM cross-checks unique names and validated CAS with CompTox, preserving duplicate rows", {
  withr::local_options(concert.cichem_path = cichem_fixture(withr::local_tempdir()))
  asked <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      ids <- ifelse(query %in% c("BPA", "Bisphenol A", "80-05-7"), "DTXSID7020182", "DTXSID9")
      tibble::tibble(searchValue = query, dtxsid = ids, preferredName = query, rank = 9L)
    },
    .package = "ComptoxR"
  )
  data <- tibble::tibble(
    name = c("BPA", "Bisphenol A", "Shared", "Other compound", "Absent", "BPA"),
    cas = c("0080-05-7", "80-05-7", NA, NA, NA, NA)
  )
  result <- run_curation_pipeline(data, list(name = "Name", cas = "CASRN"))
  expect_setequal(asked, c("BPA", "Bisphenol A", "80-05-7", "Shared", "Other compound", "Absent"))
  expect_identical(result$results$dtxsid_name, rep(c("DTXSID7020182", "DTXSID9", "DTXSID7020182"), c(2, 3, 1)))
  expect_identical(result$results$dtxsid_cas[1:2], rep("DTXSID7020182", 2))
  expect_match(result$results$searchName_name[1], "CICHEM000201822")
  expect_match(result$results$searchName_cas[1], "CICHEM000201822")
  expect_equal(result$search_summary$n_cas_valid, 2)
})

test_that("stage_curate separates CICHEM snapshots from cached CompTox searches", {
  dir <- withr::local_tempdir()
  data <- tibble::tibble(chemical = "BPA")
  state <- list(
    cleaning_result = list(cleaned_data = data),
    clean_data = data,
    merged_chemical_tags = list(chemical = "Name")
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID7020182", preferredName = "Bisphenol A", rank = 9L)
    },
    .package = "ComptoxR"
  )
  run <- function() stage_curate(state, cache_dir = dir)$resolution_state
  expect_true(is.na(run()$searchName))
  withr::local_options(concert.cichem_path = cichem_fixture(dir))
  expect_match(run()$searchName, "CICHEM000201822")
  withr::local_options(concert.cichem_path = FALSE)
  expect_true(is.na(run()$searchName))
})

test_that("CICHEM does not silently replace conflicting cached CompTox evidence", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = dir)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID9", preferredName = "Different", rank = 9L)
    },
    .package = "ComptoxR"
  )
  run <- function() run_curation_pipeline(tibble::tibble(name = "BPA"), list(name = "Other"))$results
  expect_identical(run()$consensus_dtxsid, "DTXSID9")
  withr::local_options(concert.cichem_path = cichem_fixture(dir))
  result <- run()
  expect_identical(result$source_tier, "exact_tied")
  expect_true(is.na(result$consensus_dtxsid))
  expect_setequal(strsplit(result$tied_dtxsids, "; ", fixed = TRUE)[[1]], c("DTXSID7020182", "DTXSID9"))
})

test_that("curate_iterate checks the snapshot used to resolve a batch", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.cichem_path = cichem_fixture(dir))
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(...) tibble::tibble(),
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      tibble::tibble(dtxsid = ids, preferredName = "Bisphenol A")
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    .package = "ComptoxR"
  )
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,result", "Bisphenol A,5"), input)
  decisions <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical = "Name")',
      "header_row <- 1L"
    ),
    decisions
  )
  curate_iterate(decisions, verbose = FALSE)
  check <- function() curate_iterate(decisions, check_lock = TRUE)
  expect_true(check()$current)
  withr::local_options(concert.cichem_path = FALSE)
  expect_identical(check()$changed, "versions.cichem")
})

test_that("curate_headless falls back when a local database is unusable and retries on the next run", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,result", "Bisphenol A,5"), input)
  db <- file.path(dir, "unavailable.duckdb")
  writeLines("invalid database", db)
  withr::local_options(concert.cichem_path = db)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID7020182", preferredName = "Bisphenol A", rank = 9L)
    },
    .package = "ComptoxR"
  )
  run <- function() {
    curate_headless(
      input,
      NULL,
      list(chemical = "Name"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE,
      cache_dir = file.path(dir, "batch")
    )
  }
  expect_warning(first <- run(), "cichem 1 queries")
  expect_identical(first$data$consensus_dtxsid, "DTXSID7020182")
  withr::local_options(concert.cichem_path = cichem_fixture(dir))
  expect_match(run()$data$searchName, "CICHEM000201822")
})

test_that("CICHEM reuses hits, ambiguity and misses by snapshot while rechecking current CompTox evidence", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.cichem_path = cichem_fixture(dir), concert.chemical_cache = dir)
  calls <- list()
  local_mocked_bindings(cipher_lookup = function(query, path) {
    calls <<- c(calls, list(query))
    scytale::cipher_lookup(query, path = path)
  })
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      ids <- ifelse(
        query %in% c("BPA", "Bisphenol A") & !identical(getOption("concert.cichem_path"), FALSE),
        "DTXSID7020182",
        "DTXSID9"
      )
      tibble::tibble(searchValue = query, dtxsid = ids, preferredName = "Other", rank = 9L)
    },
    .package = "ComptoxR"
  )
  run <- function(x, ...) {
    data <- tibble::tibble(chemical = x)
    state <- list(
      cleaning_result = list(cleaned_data = data),
      clean_data = data,
      merged_chemical_tags = list(chemical = "Other")
    )
    stage_curate(state, ...)$resolution_state
  }
  input <- c("BPA", "Shared", "Absent", "Other compound")
  first <- run(input)
  expect_identical(first$consensus_dtxsid, c("DTXSID7020182", rep("DTXSID9", 3)))
  expect_identical(run(rev(input))$consensus_dtxsid, rev(first$consensus_dtxsid))
  expect_length(calls, 1)
  mixed <- run(c("Shared", "Bisphenol A", "BPA", "Absent"))
  expect_identical(calls[[2]], "Bisphenol A")
  expect_identical(mixed$consensus_dtxsid, c("DTXSID9", "DTXSID7020182", "DTXSID7020182", "DTXSID9"))
  run("BPA", refresh_cache = TRUE)
  expect_identical(calls[[3]], "BPA")
  withr::local_options(concert.cichem_path = cichem_fixture(withr::local_tempdir()))
  run("BPA")
  expect_identical(calls[[4]], "BPA")
  path <- getOption("concert.cichem_path")
  withr::local_options(concert.cichem_path = FALSE)
  run("BPA", refresh_cache = TRUE)
  withr::local_options(concert.cichem_path = path)
  expect_identical(run("BPA")$source_tier, "exact_tied")
  expect_length(calls, 4)
  withr::local_options(concert.chemical_cache = FALSE)
  run("BPA")
  expect_identical(calls[[5]], "BPA")
})

test_that("a failed CICHEM lookup preserves cached CAS hits and retries the missing query", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.cichem_path = cichem_fixture(dir), concert.chemical_cache = dir)
  calls <- list()
  local_mocked_bindings(cipher_lookup = function(query, path) {
    calls <<- c(calls, list(query))
    if (length(calls) == 2L) {
      stop("temporary failure")
    }
    scytale::cipher_lookup(query, path = path)
  })
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID7020182", preferredName = "Bisphenol A", rank = 9L)
    },
    .package = "ComptoxR"
  )
  run <- function(name) {
    run_curation_pipeline(
      tibble::tibble(chemical = name, cas = "0080-05-7"),
      list(chemical = "Name", cas = "CASRN")
    )
  }
  run("BPA")
  partial <- run("Bisphenol A")
  expect_match(partial$results$searchName_cas, "CICHEM000201822")
  expect_identical(partial$search_failures$n_queries, 1L)
  recovered <- run("Bisphenol A")
  expect_identical(calls[2:3], list("Bisphenol A", "Bisphenol A"))
  expect_match(recovered$results$searchName_chemical, "CICHEM000201822")
  expect_equal(nrow(recovered$search_failures), 0)
})

test_that("CICHEM disagreements stay in review with empty, populated or disabled caches", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.cichem_path = cichem_fixture(dir), concert.chemical_cache = dir)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(query == "BPA", "DTXSID7020182", "DTXSID42"),
        preferredName = "Compound",
        rank = ifelse(query == "BPA", 10L, 9L)
      )
    },
    ct_chemical_search_equal = function(query) {
      tibble::tibble(searchValue = query, dtxsid = c("DTXSID7020182", "DTXSID9"), rank = 10L, preferredName = "Other")
    },
    .package = "ComptoxR"
  )
  run <- function() {
    run_curation_pipeline(
      tibble::tibble(chemical = c("BPA", "Bisphenol A", "BPA")),
      list(chemical = "Other")
    )$results
  }
  first <- run()
  expect_identical(first$source_tier, rep("exact_tied", 3))
  expect_identical(first$tied_dtxsids, paste("DTXSID7020182;", c("DTXSID9", "DTXSID42", "DTXSID9")))
  expect_true(all(is.na(first$consensus_dtxsid)))
  expect_identical(run(), first)
  withr::local_options(concert.chemical_cache = FALSE)
  expect_identical(run(), first)
})

test_that("a failed CICHEM cross-check is retried even with only a batch cache", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.cichem_path = cichem_fixture(dir), concert.chemical_cache = FALSE)
  data <- tibble::tibble(term = "BPA")
  state <- list(
    cleaning_result = list(cleaned_data = data),
    clean_data = data,
    merged_chemical_tags = list(term = "Other")
  )
  offline <- TRUE
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      if (offline) {
        stop("unavailable")
      }
      tibble::tibble(searchValue = query, dtxsid = "DTXSID42", preferredName = "Other", rank = 9L)
    },
    .package = "ComptoxR"
  )
  run <- function() stage_curate(state, cache_dir = file.path(dir, "batch"))
  expect_warning(run(), "cichem_conflict 1 queries")
  offline <- FALSE
  recovered <- run()
  expect_identical(recovered$resolution_state$source_tier, "exact_tied")
  expect_true(is.na(recovered$resolution_state$consensus_dtxsid))
  expect_equal(nrow(recovered$search_failures), 0)
})

test_that("local tie checks need three unique agreeing IDs and preserve earlier GET evidence", {
  dir <- withr::local_tempdir()
  withr::local_options(
    concert.cichem_path = cichem_fixture(dir),
    concert.chemical_cache = dir,
    concert.local_name_ties = TRUE
  )
  asked <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID7020182", rank = 10L, searchName = "Synonym")
    },
    ct_chemical_search_equal = function(query) {
      asked <<- c(asked, query)
      tibble::tibble(
        searchValue = rep(query, each = 2L),
        dtxsid = rep(c("DTXSID7020182", "DTXSID9"), length(query)),
        rank = 10L,
        preferredName = "Other"
      )
    },
    dss_connect = function() TRUE,
    dss_resolve = function(query, ...) {
      tibble::tibble(
        input = c(query, "BPA"),
        DTXSID = c(rep("DTXSID7020182", length(query)), "DTXSID9"),
        PREFERRED_NAME = "Bisphenol A",
        matched_on = "IDENTIFIER"
      )
    },
    .package = "ComptoxR"
  )
  df <- tibble::tibble(term = c("Bisphenol A", "BPA"))
  state <- list(cleaning_result = list(cleaned_data = df), clean_data = df, merged_chemical_tags = list(term = "Other"))
  for (cache in list(dir, FALSE)) {
    withr::local_options(concert.chemical_cache = cache)
    asked <- character()
    batch <- withr::local_tempdir()
    run <- function() stage_curate(state, cache_dir = batch)$resolution_state
    first <- run()
    expect_identical(asked, "BPA")
    expect_identical(first$consensus_dtxsid, c("DTXSID7020182", NA_character_))
    withr::local_options(concert.local_name_ties = FALSE)
    expect_true(all(is.na(run()$consensus_dtxsid)))
    expect_identical(asked, c("BPA", "Bisphenol A"))
    withr::local_options(concert.local_name_ties = TRUE)
    expect_true(all(is.na(run()$consensus_dtxsid)))
    expect_length(asked, 2)
  }
  local_mocked_bindings(dss_resolve = function(...) stop("missing database"), .package = "ComptoxR")
  withr::local_options(concert.chemical_cache = FALSE)
  expect_true(all(is.na(stage_curate(state)$resolution_state$consensus_dtxsid)))
})

test_that("shadow mode distinguishes extra GET results from conflicts without changing curation", {
  withr::local_options(concert.cichem_path = cichem_fixture(withr::local_tempdir()), concert.chemical_cache = FALSE)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID7020182", rank = 10L, searchName = "Synonym")
    },
    ct_chemical_search_equal = function(query) {
      tibble::tibble(
        searchValue = rep(query, each = 2L),
        dtxsid = rep(c("DTXSID7020182", "DTXSID9"), length(query)),
        rank = as.integer(ifelse(searchValue == "BPA" & dtxsid == "DTXSID9", 12, 10)),
        preferredName = "Other"
      )
    },
    dss_connect = function() TRUE,
    dss_resolve = function(query, ...) {
      tibble::tibble(input = query, DTXSID = "DTXSID7020182", PREFERRED_NAME = "Bisphenol A", matched_on = "IDENTIFIER")
    },
    .package = "ComptoxR"
  )
  run <- function() run_curation_pipeline(tibble::tibble(term = c("Bisphenol A", "BPA", "BPA")), list(term = "Other"))
  baseline <- run()
  expect_null(baseline$tie_shadow)
  withr::local_options(concert.local_name_ties = "shadow")
  result <- run()
  expect_identical(result$results, baseline$results)
  expect_identical(result$results$consensus_dtxsid, c(NA_character_, "DTXSID7020182", "DTXSID7020182"))
  audit <- result$tie_shadow
  expect_identical(audit$query, c("Bisphenol A", "BPA"))
  expect_identical(audit$would_skip, c(TRUE, TRUE))
  expect_identical(audit$extra_dtxsids, rep("DTXSID9", 2))
  expect_identical(audit$get_top_dtxsids, c("DTXSID7020182; DTXSID9", "DTXSID7020182"))
  expect_identical(audit$missed_conflict, c(TRUE, FALSE))
})

test_that("shadow checks retain cached alternatives and leave unanswered GETs unverified", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.cichem_path = cichem_fixture(dir), concert.chemical_cache = FALSE)
  online <- FALSE
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID7020182", rank = 10L, searchName = "Synonym")
    },
    ct_chemical_search_equal = function(query) {
      if (!online) {
        stop("unavailable")
      }
      tibble::tibble(searchValue = query, dtxsid = "DTXSID9", rank = 10L, preferredName = "Other")
    },
    dss_connect = function() TRUE,
    dss_resolve = function(query, ...) {
      tibble::tibble(input = query, DTXSID = "DTXSID7020182", PREFERRED_NAME = "Bisphenol A", matched_on = "IDENTIFIER")
    },
    .package = "ComptoxR"
  )
  df <- tibble::tibble(term = "BPA")
  state <- list(cleaning_result = list(cleaned_data = df), clean_data = df, merged_chemical_tags = list(term = "Other"))
  run <- function() stage_curate(state, cache_dir = file.path(dir, "batch"))
  withr::local_options(concert.local_name_ties = TRUE)
  expect_identical(run()$resolution_state$consensus_dtxsid, "DTXSID7020182")
  withr::local_options(concert.local_name_ties = "shadow")
  expect_warning(partial <- run(), "name_ties")
  expect_false(partial$tie_shadow$get_verified)
  expect_identical(partial$tie_shadow$missed_conflict, NA)
  online <- TRUE
  recovered <- run()
  expect_true(recovered$tie_shadow$missed_conflict)
  expect_identical(recovered$resolution_state$source_tier, "exact_tied")
  withr::local_options(concert.local_name_ties = FALSE)
  expect_null(run()$tie_shadow)
  withr::local_options(concert.local_name_ties = "shadow")
  warm <- run()$tie_shadow
  expect_true(warm$get_cached)
  expect_false(warm$would_skip)
  expect_true(warm$eligible)
  expect_true(warm$missed_conflict)
})

test_that("headless shadow mode returns a typed report even when there are no checks", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.cichem_path = FALSE)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID7020182", preferredName = "Bisphenol A", rank = 9L)
    },
    .package = "ComptoxR"
  )
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,result", "Bisphenol A,5"), input)
  run <- function() {
    curate_headless(
      input,
      NULL,
      list(chemical = "Name"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE,
      cache_dir = file.path(dir, "batch")
    )
  }
  baseline <- run()
  expect_null(baseline$tie_shadow)
  withr::local_options(concert.local_name_ties = "shadow")
  shadow <- run()
  expect_identical(shadow$data, baseline$data)
  expect_identical(shadow$tie_shadow$query, character())
  expect_identical(shadow$tie_shadow$missed_conflict, logical())
  expect_identical(list.files(dir), c("batch", "input.csv"))
})

test_that("curate_iterate reports the GET evidence separately from the curated identities", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.cichem_path = cichem_fixture(dir), concert.local_name_ties = "shadow")
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID7020182", rank = 10L, searchName = "Synonym")
    },
    ct_chemical_search_equal = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = c("DTXSID7020182", "DTXSID9"),
        rank = c(10L, 15L),
        preferredName = "Bisphenol A"
      )
    },
    dss_connect = function() TRUE,
    dss_resolve = function(query, ...) {
      tibble::tibble(input = query, DTXSID = "DTXSID7020182", PREFERRED_NAME = "Bisphenol A", matched_on = "IDENTIFIER")
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      tibble::tibble(dtxsid = ids, preferredName = "Bisphenol A")
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    .package = "ComptoxR"
  )
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,result", "Bisphenol A,5"), input)
  decisions <- file.path(dir, "decisions.R")
  writeLines(
    c(sprintf("input_path <- %s", deparse(input)), 'tag_map <- list(chemical = "Name")', "header_row <- 1L"),
    decisions
  )
  out <- curate_iterate(decisions, verbose = FALSE)
  expect_identical(out$state$resolution_state$consensus_dtxsid, "DTXSID7020182")
  expect_false("extra_dtxsids" %in% names(out$state$resolution_state))
  expect_identical(out$state$tie_shadow$post_rows, 1L)
  expect_identical(out$state$tie_shadow$get_rows, 2L)
  report <- utils::read.csv(file.path(dir, "tie_shadow.csv"))
  expect_identical(report$extra_dtxsids, "DTXSID9")
  expect_false(report$missed_conflict)
  expect_match(paste(readLines(file.path(dir, "status.md")), collapse = " "), "1 eligible")
  expect_true(curate_iterate(decisions, check_lock = TRUE)$current)
  withr::local_options(concert.local_name_ties = TRUE)
  expect_false(curate_iterate(decisions, check_lock = TRUE)$current)
})
