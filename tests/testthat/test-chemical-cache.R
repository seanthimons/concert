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

test_that("curate_iterate shares chemical and structure-parent responses but keeps decisions local", {
  root <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = file.path(root, "shared"))
  queried <- structures <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      queried <<- c(queried, query)
      tibble::tibble(searchValue = query, dtxsid = "DTXSID8021482", preferredName = query, rank = 9L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      tibble::tibble(dtxsid = ids, preferredName = "Acetone")
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    chemi_resolver_lookup_bulk = function(ids, ...) {
      structures <<- c(structures, ids)
      lapply(ids, function(id) list(query = id, result = "FOUND", chemical = list(sid = id, smiles = "CC(C)=O")))
    },
    .package = "ComptoxR"
  )
  run <- function(id) {
    dir <- file.path(root, id)
    dir.create(dir)
    input <- file.path(dir, "input.csv")
    readr::write_csv(tibble::tibble(chemical = "Acetone", source_pair_id = id, result = "5"), input)
    decisions <- file.path(dir, "decisions.R")
    writeLines(
      c(
        sprintf("input_path <- %s", deparse(input)),
        'tag_map <- list(chemical = "Name")',
        "header_row <- 1L",
        "desalt <- TRUE",
        if (id == "first") 'row_flags <- data.frame(name="Acetone", flag="FOLLOW-UP", reason="First batch only")'
      ),
      decisions
    )
    curate_iterate(decisions, verbose = FALSE)
    utils::read.csv(file.path(dir, "identity_review.csv"), colClasses = "character")
  }
  first <- run("first")
  second <- run("second")
  expect_identical(queried, "Acetone")
  expect_identical(structures, "DTXSID8021482")
  expect_identical(second$parent_status_qsar_ready, "self")
  expect_identical(second$parent_dtxsid_ms_ready, "DTXSID8021482")
  expect_identical(first$source_pair_id, "first")
  expect_identical(first$row_flag, "FOLLOW-UP")
  expect_false("FOLLOW-UP" %in% second$row_flag)
  expect_identical(second$source_pair_id, "second")
  expect_identical(second$consensus_dtxsid, "DTXSID8021482")
})

empty_dictionary <- function(...) tibble::tibble(name = character(), canonical_name = character(), type = character())

test_that("PubChem follows the resolver and retries only failed names across runs", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  asked <- character()
  local_mocked_bindings(load_wqx_dictionary = empty_dictionary)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) {
      asked <<- c(asked, "resolver")
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    pubchem_search = function(query, ...) {
      asked <<- c(asked, query)
      if (query == "Missing") {
        return(tibble::tibble(cid = integer()))
      }
      if (query == "Retry" && sum(asked == "Retry") == 1) {
        stop("unavailable")
      }
      tibble::tibble(cid = 10L)
    },
    pubchem_synonyms = function(...) tibble::tibble(cid = 10L, synonym = "DTXSID123"),
    .package = "ComptoxR"
  )
  run <- function() {
    run_curation_pipeline(
      tibble::tibble(chemical = c("Tested", "Missing", "Retry", "Tested")),
      list(chemical = "Name"),
      pubchem = TRUE
    )$results
  }
  first <- run()
  expect_identical(asked, c("resolver", "Tested", "Missing", "Retry"))
  expect_identical(first$pubchem_lookup_status, c("hit", "no_hit", "error", "hit"))
  expect_lt(match("pubchem_query", names(first)), match("resolver_query", names(first)))
  second <- run()
  expect_identical(asked, c("resolver", "Tested", "Missing", "Retry", "Retry"))
  expect_identical(second$pubchem_dtxsid_candidates, c("10:DTXSID123", NA, "10:DTXSID123", "10:DTXSID123"))
  expect_true(all(is.na(second$consensus_dtxsid)))
  withr::local_options(concert.pubchem_evidence = list())
  expect_true(all(run()$pubchem_lookup_status == "pending"))
})

test_that("curate_headless can add PubChem later and recover failed evidence without repeating WQX", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = file.path(dir, "shared"))
  input <- file.path(dir, "sample.csv")
  readr::write_csv(tibble::tibble(chemical = c("Unmatchedone", "Unmatchedtwo"), result = 1:2, unit = "mg/L"), input)
  wqx <- 0L
  calls <- character()
  local_mocked_bindings(load_wqx_dictionary = function(...) {
    wqx <<- wqx + 1L
    empty_dictionary()
  })
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_search = function(query, ...) {
      calls <<- c(calls, query)
      if (length(calls) == 2L) {
        warning("PubChem request failed with HTTP 503")
      }
      tibble::tibble(cid = integer())
    },
    .package = "ComptoxR"
  )
  run <- function(pubchem) {
    curate_headless(
      input,
      NULL,
      list(chemical = "Name"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE,
      cache_dir = file.path(dir, "batch"),
      pubchem = pubchem
    )
  }
  run(FALSE)
  expect_length(calls, 0L)
  expect_warning(run(TRUE), "pubchem 1 rows")
  recovered <- run(TRUE)
  expect_identical(recovered$data$pubchem_lookup_status, c("no_hit", "no_hit"))
  fields <- names(recovered$data)
  expect_lt(match("pubchem_query", fields), match("resolver_query", fields))
  expect_identical(names(run(TRUE)$data), fields)
  expect_identical(calls, c("Unmatchedone", "Unmatchedtwo", "Unmatchedtwo"))
  expect_equal(wqx, 1L)
})

test_that("repeated resolver outages stop further chunks and leave skipped queries retryable", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  local_mocked_bindings(
    load_wqx_dictionary = empty_dictionary,
    dsstox_name_hits = function(...) NULL,
    ctx_batch_post = bulk_no_hits
  )
  attempts <- 0L
  online <- FALSE
  local_mocked_bindings(
    chemi_resolver_lookup_bulk = function(ids, ...) {
      attempts <<- attempts + 1L
      if (!online) {
        stop("connection failed")
      }
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    .package = "ComptoxR"
  )
  # A slash precludes a CTX fallback. All rows must remain visible.
  data <- chemical_state(sprintf("batch/%04d", seq_len(2001)))
  dir <- withr::local_tempdir()
  expect_warning(first <- stage_curate(data, cache_dir = dir), "resolver")
  expect_equal(attempts, 4L)
  expect_true(all(first$resolution_state$resolver_lookup_status == "error"))
  online <- TRUE
  second <- stage_curate(data, cache_dir = dir)
  expect_equal(attempts, 7L)
  expect_true(all(second$resolution_state$resolver_lookup_status == "no_hit"))
  expect_equal(nrow(second$search_failures), 0)
})

parent_run <- function(dir, workflows = c("qsar-ready", "ms-ready"), ...) {
  input <- file.path(dir, "parents.csv")
  if (!file.exists(input)) {
    readr::write_csv(tibble::tibble(chemical = "Test compound", result = 1, unit = "mg/L"), input)
  }
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID123", preferredName = query, rank = 9L)
    },
    .package = "ComptoxR"
  )
  curate_headless(
    input,
    NULL,
    list(chemical = "Name"),
    header_row = 1L,
    write_files = FALSE,
    verbose = FALSE,
    desalt = TRUE,
    desalt_workflows = workflows,
    ...
  )$data
}

test_that("curate_headless refreshes parents and keeps Chemi endpoints and opted-out runs separate", {
  root <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = root)
  current <- "first"
  local_mocked_bindings(
    chemi_resolver_lookup_bulk = function(ids, ...) {
      lapply(ids, function(id) {
        list(query = id, result = "FOUND", chemical = list(sid = id, smiles = "CCO", name = current))
      })
    },
    .package = "ComptoxR"
  )
  run <- function(...) parent_run(root, cache_dir = file.path(root, "batch"), ...)$parent_name_qsar_ready
  expect_identical(run(), "first")
  current <- "fresh"
  expect_identical(run(), "first")
  expect_identical(run(refresh_cache = TRUE), "fresh")
  current <- "private"
  expect_identical(run(), "fresh")
  withr::local_options(ComptoxR.chemi_burl = "https://example.invalid")
  expect_identical(run(), "private")
  current <- "disabled"
  withr::local_options(concert.chemical_cache = FALSE)
  expect_identical(parent_run(root)$parent_name_qsar_ready, "disabled")
})

test_that("curate_headless retries unanswered structures and only the failed parent workflow", {
  root <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = root)
  available <- FALSE
  recovered <- FALSE
  local_mocked_bindings(
    chemi_resolver_lookup_bulk = function(ids, ...) {
      if (!available) {
        return(list())
      }
      list(list(query = ids, result = "FOUND", chemical = list(sid = ids, smiles = "CCO.Cl")))
    },
    chemi_stdizer = function(workflow, smiles) {
      if (workflow == "ms-ready" && !recovered) {
        stop("unavailable")
      }
      list(list(sid = if (recovered) "DTXSID456" else "DTXSID789", smiles = "CCO"))
    },
    .package = "ComptoxR"
  )
  expect_warning(omitted <- parent_run(root), "failed for 1 rows")
  expect_identical(omitted$parent_status_qsar_ready, "error")
  expect_identical(omitted$parent_status_ms_ready, "error")
  available <- TRUE
  expect_warning(partial <- parent_run(root), "failed for 1 rows")
  expect_identical(partial$parent_dtxsid_qsar_ready, "DTXSID789")
  expect_identical(partial$parent_status_ms_ready, "error")
  recovered <- TRUE
  both <- parent_run(root)
  expect_identical(both$parent_dtxsid_qsar_ready, "DTXSID789")
  expect_identical(both$parent_dtxsid_ms_ready, "DTXSID456")
  expect_identical(both$consensus_dtxsid, "DTXSID123")
})

test_that("curate_headless distinguishes legacy no_structure entries from confirmed misses", {
  root <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = file.path(root, "shared"))
  batch <- file.path(root, "batch")
  dir <- file.path(batch, paste0("concert-", utils::packageVersion("concert")))
  dir.create(dir, recursive = TRUE)
  # Before omitted IDs were retryable, these two cases had the same status.
  saveRDS(
    tibble::tibble(
      dtxsid = "DTXSID123",
      workflow = "qsar-ready",
      parent_dtxsid = NA_character_,
      parent_name = NA_character_,
      parent_casrn = NA_character_,
      parent_status = "no_structure"
    ),
    file.path(dir, "desalt_parents.rds")
  )
  response <- list()
  local_mocked_bindings(chemi_resolver_lookup_bulk = function(...) response, .package = "ComptoxR")
  run <- function(cache_dir) parent_run(root, workflows = "qsar-ready", cache_dir = cache_dir)$parent_status_qsar_ready
  expect_warning(status <- run(batch), "failed for 1 rows")
  expect_identical(status, "error")
  response <- list(list(query = "DTXSID123", result = "NOT_RESOLVED"))
  expect_identical(run(batch), "no_structure")
  response <- list()
  expect_identical(run(NULL), "no_structure")
  withr::local_options(concert.chemical_cache = FALSE)
  expect_identical(run(batch), "no_structure")
})

test_that("resolver skips zero placeholders without dropping rows or other numeric queries", {
  asked <- character()
  local_mocked_bindings(load_wqx_dictionary = empty_dictionary)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) {
      asked <<- c(asked, ids)
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    .package = "ComptoxR"
  )
  data <- chemical_state(c("0", "000", "1234", "Compound 0", "0"))
  out <- run_curation_pipeline(data$clean_data, data$merged_chemical_tags)$results
  expect_identical(asked, c("1234", "Compound 0"))
  expect_identical(out$chemical, data$clean_data$chemical)
  expect_identical(out$resolver_query, c(NA, NA, "1234", "Compound 0", NA))
})

test_that("resolver caches completed conversions as evidence without assigning an identity", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  asked <- character()
  local_mocked_bindings(load_wqx_dictionary = empty_dictionary)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) {
      asked <<- c(asked, ids)
      lapply(ids, function(id) list(query = id, result = "CONVERTED", chemical = list(smiles = "CC")))
    },
    .package = "ComptoxR"
  )
  data <- chemical_state(c("Compound A", "Compound A"))
  stage_curate(data)
  out <- stage_curate(data)$resolution_state
  expect_identical(asked, "Compound A")
  expect_identical(out$resolver_lookup_status, rep("no_hit", 2))
  expect_true(all(is.na(out$resolver_dtxsid_candidate)))
  expect_true(all(is.na(out$consensus_dtxsid)))
  stage_curate(data, refresh_cache = TRUE)
  expect_identical(asked, c("Compound A", "Compound A"))
})

test_that("resolver isolates an HTTP 500 input and reuses answers from both sides of it", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  asked <- character()
  online <- FALSE
  local_mocked_bindings(load_wqx_dictionary = empty_dictionary, dsstox_name_hits = function(...) NULL)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) {
      asked <<- c(asked, ids)
      if (!online && "bad/query" %in% ids) {
        stop("Chemi API request failed with status 500")
      }
      lapply(rev(ids), function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    .package = "ComptoxR"
  )
  data <- chemical_state(c("good/a", "good/b", "bad/query", "good/c", "bad/query"))
  expect_warning(first <- stage_curate(data), "resolver_service 1 queries")
  expect_identical(first$resolution_state$resolver_lookup_status, c("no_hit", "no_hit", "error", "no_hit", "error"))
  asked <- character()
  online <- TRUE
  next_run <- stage_curate(data)
  expect_identical(asked, "bad/query")
  expect_true(all(next_run$resolution_state$resolver_lookup_status == "no_hit"))
})

test_that("resolver bounds split requests when every Chemi batch returns HTTP 500", {
  calls <- 0L
  local_mocked_bindings(
    load_wqx_dictionary = empty_dictionary,
    dsstox_name_hits = function(...) NULL,
    ctx_batch_post = bulk_no_hits
  )
  local_mocked_bindings(
    chemi_resolver_lookup_bulk = function(...) {
      calls <<- calls + 1L
      stop("HTTP 500")
    },
    .package = "ComptoxR"
  )
  data <- chemical_state(sprintf("outage/%04d", seq_len(2001)))
  expect_warning(out <- stage_curate(data), "resolver_service 2001 queries")
  expect_lte(calls, 6L)
  expect_true(all(out$resolution_state$resolver_lookup_status == "error"))
})

test_that("resolver retains local and CTX evidence when Chemi recovers, including across batches", {
  dir <- withr::local_tempdir()
  # Start with a run cache only, as in older batches.
  withr::local_options(concert.chemical_cache = FALSE)
  online <- FALSE
  local_mocked_bindings(
    load_wqx_dictionary = empty_dictionary,
    dsstox_public_ids = identity,
    dsstox_name_hits = function(queries) {
      tibble::tibble(searchValue = "Sample A", preferredName = "Local", dtxsid = "DTXSID1", rank = 1L)
    }
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    ct_chemical_search_equal = function(query) {
      tibble::tibble(searchValue = query, preferredName = "Exact", dtxsid = "DTXSID2", rank = 1L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) {
      if (!online) {
        stop("connection failed")
      }
      list(
        list(query = "Sample A", result = "FOUND", resolvedBy = "Name", chemical = list(sid = "DTXSID3", name = "New")),
        list(query = "Sample B", result = "NOT_RESOLVED")
      )
    },
    .package = "ComptoxR"
  )
  data <- chemical_state(c("Sample A", "Sample B"))
  expect_warning(first <- stage_curate(data, cache_dir = dir), "resolver_service")
  expect_identical(first$resolution_state$resolver_dtxsid_candidate, c("DTXSID1", "DTXSID2"))
  online <- TRUE
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  recovered <- stage_curate(data, cache_dir = dir)
  out <- recovered$resolution_state
  expect_equal(nrow(recovered$search_failures), 0)
  expect_identical(out$resolver_dtxsid_candidate, c("DTXSID3; DTXSID1", "DTXSID2"))
  expect_identical(out$resolver_name, c("New; Local", "Exact"))
  expect_identical(out$resolver_lookup_status, c("public; dsstox_public", "ctx_public"))
  expect_true(all(is.na(out$consensus_dtxsid)))
  evidence <- jsonlite::fromJSON(out$resolver_query_details[1])
  expect_identical(evidence$status, c("public", "dsstox_public"))
  expect_identical(unlist(evidence$candidates, use.names = FALSE), c("DTXSID3", "DTXSID1"))
  other <- stage_curate(chemical_state(c("Sample B", "Sample A")))$resolution_state
  expect_identical(other$resolver_dtxsid_candidate, rev(out$resolver_dtxsid_candidate))
})

test_that("resolver preserves a legacy group of tied names containing semicolons", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = FALSE)
  online <- FALSE
  local_mocked_bindings(
    load_wqx_dictionary = empty_dictionary,
    dsstox_name_hits = function(queries) {
      tibble::tibble(
        searchValue = "Group",
        preferredName = c("Local; form", "Other"),
        dtxsid = c("DTXSID1", "DTXSID2"),
        rank = 1L
      )
    }
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) {
      if (!online) {
        stop("connection failed")
      }
      list(list(query = "Group", result = "NOT_RESOLVED"))
    },
    .package = "ComptoxR"
  )
  data <- chemical_state(rep("Group", 2))
  expect_warning(first <- stage_curate(data, cache_dir = dir), "resolver_service")
  online <- TRUE
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  recovered <- stage_curate(data, cache_dir = dir)$resolution_state
  expect_identical(recovered$resolver_name, rep("Local; form; Other", 2))
  expect_identical(stage_curate(data)$resolution_state$resolver_name, first$resolution_state$resolver_name)
})

test_that("literal NA stays for review without name queries or losing an independent CAS", {
  asked <- resolved <- character()
  local_mocked_bindings(load_wqx_dictionary = empty_dictionary)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query, ...) {
      asked <<- c(asked, query)
      if (!"67-64-1" %in% query) {
        return(bulk_no_hits(query))
      }
      tibble::tibble(searchValue = "67-64-1", dtxsid = "DTXSID8021482", preferredName = "Acetone", rank = 1L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) {
      resolved <<- c(resolved, ids)
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    .package = "ComptoxR"
  )
  x <- tibble::tibble(
    original_row_id = c(11L, 3L, 24L, 8L, 15L),
    name = c("NA", "Na", " NA ", "NA", "NAD"),
    cas = c(NA, NA, NA, "67-64-1", NA)
  )
  out <- run_curation_pipeline(x, list(name = "Name", cas = "CASRN"))$results
  expect_identical(out$original_row_id, x$original_row_id)
  expect_identical(out$name, x$name)
  expect_setequal(asked, c("Na", "NAD", "67-64-1"))
  expect_setequal(resolved, c("Na", "NAD"))
  expect_true(all(is.na(out$resolver_query[c(1, 3, 4)])))
  expect_identical(out$consensus_dtxsid, c(NA, NA, NA, "DTXSID8021482", NA))
})

test_that("Na uses case-sensitive local evidence and skips old folded matches across retries", {
  root <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = root)
  online <- FALSE
  local_mocked_bindings(load_wqx_dictionary = empty_dictionary, ensure_dsstox = function() invisible(NULL))
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) {
      if (!online) {
        stop("offline")
      }
      lapply(ids, function(query) list(query = query, result = "NOT_RESOLVED"))
    },
    dss_resolve = function(query, ignore_case, fields) {
      tibble::tibble(
        input = query,
        DTXSID = ifelse(ignore_case, "DTXSID999", "DTXSID123"),
        PREFERRED_NAME = ifelse(ignore_case, "Placeholder", "Sodium"),
        matched_on = ifelse(ignore_case, "IUPAC_NAME", "IDENTIFIER")
      )
    },
    .package = "ComptoxR"
  )
  path <- chemical_cache_path(
    "resolver_fallback",
    c(chemical_cache_path("resolver"), chemical_cache_path("search_equal_by_query"))
  )
  old <- tibble::tibble(
    .query = c("NA", "Na"),
    query = .query,
    sid = "DTXSID888",
    name = "Stale",
    status = "dsstox_public"
  )
  checkpoint_chemicals(path, old$query, old)
  data <- chemical_state(c("NA", "Na", "Other"))
  dir <- withr::local_tempdir()
  expect_warning(first <- stage_curate(data, cache_dir = dir), "resolver_service")
  expect_identical(first$resolution_state$resolver_dtxsid_candidate, c(NA, "DTXSID123", "DTXSID999"))
  online <- TRUE
  again <- stage_curate(data, cache_dir = dir)
  expect_identical(again$resolution_state$resolver_dtxsid_candidate, c(NA, "DTXSID123", "DTXSID999"))
  expect_identical(stage_curate(data)$resolution_state$resolver_dtxsid_candidate, c(NA, "DTXSID123", "DTXSID999"))
})

test_that("a failed refresh leaves the chemical retryable instead of reviving an old answer", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  answer <- "DTXSID1"
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      if (is.na(answer)) {
        warning("API request to CTX failed: HTTP 503")
        return(tibble::tibble())
      }
      tibble::tibble(searchValue = query, dtxsid = answer, preferredName = query, rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  run <- function(...) stage_curate(chemical_state("Newcompound"), ...)$resolution_state$dtxsid
  expect_identical(run(), "DTXSID1")
  answer <- NA_character_
  expect_true(is.na(suppressWarnings(run(refresh_cache = TRUE))))
  answer <- "DTXSID2"
  expect_identical(run(), "DTXSID2")
})

test_that("a long-abandoned cache writer does not disable new checkpoints", {
  root <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = root)
  asked <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = query, rank = 9L)
    },
    .package = "ComptoxR"
  )
  run <- function(name) stage_curate(chemical_state(name))
  run("Water")
  lock <- paste0(list.files(root, "^search_equal_bulk-.*[.]rds$", recursive = TRUE, full.names = TRUE), ".lock")
  dir.create(lock)
  Sys.setFileTime(lock, Sys.time() - 86400)
  run("Arsenic")
  run("Arsenic")
  expect_identical(asked, c("Water", "Arsenic"))
})

test_that("two rejected resolver names in separate halves leave other candidates available", {
  terms <- paste0("sample/", 1:12)
  bad <- c(2L, 11L)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = NA_character_, preferredName = NA_character_, rank = NA_integer_)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) {
      if (any(ids %in% terms[bad])) {
        stop("HTTP 500")
      }
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    .package = "ComptoxR"
  )
  result <- suppressWarnings(stage_curate(chemical_state(terms)))
  expect_identical(which(result$resolution_state$resolver_lookup_status == "error"), bad)
})

test_that("failed parent refresh retries both the parent and its SMILES transformation", {
  root <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = root)
  reply <- "DTXSID456"
  local_mocked_bindings(
    chemi_resolver_lookup_bulk = function(ids, ...) {
      list(list(query = ids, result = "FOUND", chemical = list(sid = ids, smiles = "CCO.Cl")))
    },
    chemi_stdizer = function(workflow, smiles) {
      if (is.null(reply)) {
        stop("temporarily unavailable")
      }
      list(list(sid = reply, smiles = "CCO"))
    },
    .package = "ComptoxR"
  )
  run <- function(...) parent_run(root, "qsar-ready", ...)$parent_dtxsid_qsar_ready
  expect_identical(run(), "DTXSID456")
  reply <- NULL
  expect_warning(run(refresh_cache = TRUE), "failed for 1 rows")
  reply <- "DTXSID789"
  expect_identical(run(), "DTXSID789")
})
