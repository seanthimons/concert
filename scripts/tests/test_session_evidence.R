source("scripts/session-benchmark/sqlite.R")

# The first batch can use a local agreement. A second session then checks
# the name remotely and learns that two identities are tied.
replay_late_evidence <- function() {
  root <- withr::local_tempdir()
  withr::local_options(
    concert.local_name_ties = TRUE,
    concert.chemical_cache = root,
    concert.dsstox_install = FALSE,
    ComptoxR.ctx_burl = "https://example.org/ctx-api/"
  )
  version <- "snapshot-v1"
  searched <- character()
  testthat::local_mocked_bindings(
    cichem_path = function() "fixture",
    cichem_version = function(...) version,
    cipher_lookup = function(query, path) {
      searched <<- c(searched, version)
      tibble::tibble(
        query,
        cichem_id = "CICHEM000201822",
        matched_by = "synonym",
        preferred_name = query,
        dtxsids = list("DTXSID7020182")
      )
    },
    .package = "concert"
  )
  asked <- character()
  testthat::local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID7020182", rank = 10L, searchName = "Synonym")
    },
    ct_chemical_search_equal = function(query) {
      asked <<- c(asked, query)
      tibble::tibble(searchValue = query, dtxsid = c("DTXSID7020182", "DTXSID9"), rank = 10L, preferredName = "Other")
    },
    dss_connect = function() TRUE,
    dss_resolve = function(query, ...) {
      tibble::tibble(input = query, DTXSID = "DTXSID7020182", PREFERRED_NAME = query, matched_on = "IDENTIFIER")
    },
    .package = "ComptoxR"
  )
  df <- tibble::tibble(term = "Bisphenol A")
  state <- list(cleaning_result = list(cleaned_data = df), clean_data = df, merged_chemical_tags = list(term = "Other"))
  batch <- file.path(root, "batch")
  curate <- function(dir = batch) concert::stage_curate(state, cache_dir = dir)$resolution_state
  first <- curate()
  # Establish a warm checkpoint after lookups.rds is first written.
  stopifnot(identical(first, curate()), identical(first, curate()), !length(asked))
  other <- withr::with_options(list(concert.local_name_ties = FALSE), curate(NULL))
  last <- curate()
  version <- "snapshot-v2"
  upgraded <- curate()
  list(first = first, other = other, last = last, upgraded = upgraded, queried = asked, searched = searched)
}

testthat::test_that("a later remote conflict supersedes a warm local checkpoint for both lookup stores", {
  db <- open_trial_db(withr::local_tempfile(), "cache", TRUE)
  withr::defer(DBI::dbDisconnect(db))
  httr2::with_mocked_responses(function(req) stop("Unexpected request"), {
    control <- replay_late_evidence()
    testthat::expect_identical(control$first$consensus_dtxsid, "DTXSID7020182")
    testthat::expect_true(is.na(control$other$consensus_dtxsid))
    testthat::expect_true(is.na(control$last$consensus_dtxsid))
    testthat::expect_true(is.na(control$upgraded$consensus_dtxsid))
    testthat::expect_identical(control$queried, "Bisphenol A")
    testthat::expect_identical(control$searched, c("snapshot-v1", "snapshot-v2"))
    if (exists("search_evidence_checksums", asNamespace("concert"), inherits = FALSE)) {
      testthat::expect_identical(with_cache_trial(db, replay_late_evidence()), control)
    } else {
      testthat::expect_error(with_cache_trial(db, replay_late_evidence()), "requires the candidate build")
    }
  })
})

testthat::test_that("only matching individual answers and the batch store affect local evidence checks", {
  root <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = root, ComptoxR.ctx_burl = "https://example.org/ctx-api/")
  db <- open_trial_db(withr::local_tempfile(), "cache", TRUE)
  withr::defer(DBI::dbDisconnect(db))
  checksum <- function() trial_search_checksums(db, root)
  before <- checksum()
  rows <- tibble::tibble(.query = "sample", dtxsid = "DTXSID1")
  cache_write(db, concert:::chemical_cache_path("search_equal_bulk"), "sample", rows)
  testthat::expect_identical(checksum(), before)
  cache_write(db, concert:::chemical_cache_path("search_equal_by_query"), "sample", rows)
  shared <- checksum()
  testthat::expect_false(identical(shared, before))
  alternate <- withr::with_options(list(ComptoxR.ctx_burl = "https://example.org/other/"), checksum())
  testthat::expect_identical(alternate, before)
  batch <- file.path(root, "lookups.rds")
  saveRDS(rows, batch)
  testthat::expect_identical(checksum(), c(shared[1], unname(tools::md5sum(batch))))
  disabled <- withr::with_options(list(concert.chemical_cache = FALSE), checksum())
  testthat::expect_identical(disabled, unname(tools::md5sum(batch)))
  DBI::dbExecute(db, "UPDATE blocks SET payload = zeroblob(length(payload))")
  testthat::expect_error(checksum(), "checksum")
})
