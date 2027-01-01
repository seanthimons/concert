checkpoint_run <- function(path, expr, n = 2L) {
  withr::local_options(list(
    concert.chemical_cache = FALSE,
    concert.checkpoint_rows = n,
    concert.lookup_session = lookup_session(FALSE, TRUE)
  ))
  state <- open_curation_checkpoint("fixed", 5L, directory = path)
  withr::local_options(list(concert.curation_checkpoint = state))
  value <- force(expr)
  check_curation_checkpoint()
  list(value = value, progress = state$last, recovery = recovery_queue(list()))
}

test_that("confirmed CAS hits and misses are kept across a later interrupted batch", {
  path <- withr::local_tempdir()
  queries <- letters[1:5]
  seen <- character()
  interrupted <- TRUE
  lookup <- function(keys) {
    if (interrupted && length(seen)) {
      stop("interrupted")
    }
    seen <<- c(seen, keys)
    hits <- setdiff(keys, "b")
    tibble::tibble(searchValue = hits, dtxsid = paste0("id-", hits))
  }
  run <- function() checkpoint_run(path, cached_lookup("search_equal_bulk", queries, lookup, "cas"))
  expect_error(run(), "interrupted")
  expect_identical(seen, c("a", "b"))
  interrupted <- FALSE
  seen <- character()
  resumed <- run()
  expect_identical(seen, queries[3:5])
  expect_identical(resumed$value$searchValue, c("a", "c", "d", "e"))
  expect_equal(resumed$progress$confirmed, 5L)
  expect_equal(resumed$progress$total, 5L)
})

test_that("enrichment and synonym batches retry only missing IDs after timeouts", {
  path <- withr::local_tempdir()
  ids <- paste0("DTXSID9000000", 1:5)
  asked <- list()
  replies <- function(query, ...) {
    asked <<- c(asked, list(query))
    if (identical(query, ids[3:4]) && length(asked) <= 3L) {
      stop("timed out")
    }
    tibble::tibble(dtxsid = query, preferredName = paste("Name", query), rank = 9L)
  }
  testthat::local_mocked_bindings(
    ct_chemical_detail_search_by_dtxsid_bulk = replies,
    ct_chemical_synonym_search_by_dtxsid_bulk = replies,
    .package = "ComptoxR"
  )
  first <- checkpoint_run(path, enrich_candidates(ids))
  expect_identical(first$value$failed_dtxsids, ids[3:4])
  expect_identical(lengths(asked), c(2L, 2L, 1L))
  second <- checkpoint_run(path, enrich_candidates(ids))
  expect_identical(asked[[4]], ids[3:4])
  expect_length(asked, 4L)
  expect_identical(second$value$cache$dtxsid, ids)
  expect_length(second$value$failed_dtxsids, 0L)
  synonyms <- checkpoint_run(path, enrich_synonyms(ids))
  expect_length(asked, 7L)
  expect_identical(checkpoint_run(path, enrich_synonyms(ids))$value, synonyms$value)
  expect_length(asked, 7L)
})

test_that("a missing authority chunk is retryable and saved source evidence keeps its validation time", {
  path <- withr::local_tempdir()
  ids <- paste0("DTXSID9000000", 1:5)
  data <- data.frame(src = ids)
  seen <- character()
  lookup <- function(query) {
    seen <<- c(seen, query)
    if (length(seen) == 2L) {
      warning("Request for evidence failed")
      query <- query[1L]
    }
    tibble::tibble(dtxsid = query, preferredName = paste0("chem-", query))
  }
  run <- function(date) checkpoint_run(path, source_identifier_evidence(data, list(src = "DTXSID"), lookup, date))
  first <- suppressWarnings(run("day 1"))
  expect_identical(first$value$validation_status, c("validated", "unavailable", rep("validated", 3)))
  expect_identical(first$recovery$query, ids[2])
  seen <- character()
  second <- run("day 2")
  expect_identical(seen, ids[2])
  expect_identical(second$value$checked_at, c("day 1", "day 2", rep("day 1", 3)))
  expect_true(all(second$value$validation_status == "validated"))
  expect_equal(nrow(second$recovery), 0L)
})

test_that("row progress counts expanded occurrences once, including aliases in a decoded response", {
  path <- withr::local_tempdir()
  terms <- c("Example A", "example a", "Example B", "Example C", "Example A")
  cleaned <- tibble::tibble(
    name = terms,
    original_row_id = c(1L, 1L, 2L, 3L, 4L),
    multi_analyte_part_index = c(1L, 2L, NA_integer_, NA_integer_, NA_integer_)
  )
  keys <- curation_search_keys(cleaned, list(name = "Name"))
  withr::local_envvar(ctx_api_key = "synthetic")
  sent <- character()
  request <- function(req) {
    query <- strsplit(rawToChar(req$body$data), "\n", fixed = TRUE)[[1]]
    sent <<- c(sent, query)
    rows <- data.frame(
      searchValue = query,
      preferredName = query,
      rank = 9L,
      dtxsid = paste0("DTXSID", match(query, terms))
    )
    httr2::response(200L, headers = list("Content-Type" = "application/json"), body = charToRaw(jsonlite::toJSON(rows)))
  }
  run <- function() {
    checkpoint_run(path, {
      track_checkpoint_rows(keys, cleaned, list(name = "Name"))
      httr2::with_mocked_responses(request, ctx_cached_names(unique(terms), "exact_name"))
    })
  }
  interrupt <- function() {
    decode <- ctx_batch_rows
    count <- 0L
    local_mocked_bindings(ctx_batch_rows = function(...) {
      count <<- count + 1L
      if (count > 1L) {
        stop("interrupted decoder")
      }
      decode(...)
    })
    run()
  }
  expect_error(interrupt(), "interrupted decoder")
  progress <- open_curation_checkpoint("fixed", 5L, directory = path)$last
  expect_equal(progress$covered, 4L)
  sent <- character()
  resumed <- run()
  expect_identical(sent, "Example C")
  expect_identical(resumed$value$searchValue, unique(terms))
  expect_identical(resumed$value$dtxsid, paste0("DTXSID", c(1, 1, 3, 4)))
  expect_identical(resumed$progress$covered, 5L)
})

test_that("large checkpoints preserve sparse responses, duplicate occurrences and batch order", {
  n <- 100000L
  terms <- sprintf("sample-%06d", seq_len(n))
  cleaned <- data.frame(name = c(terms, terms[1L]))
  plan <- list(dedup_key_map = data.frame(row_idx = seq_len(n + 1L), dedup_key = cleaned$name, tag_type = "Name"))
  batches <- 0L
  project <- list(open_search = function(signature, reset) list(append = function(batch) batches <<- batches + 1L))
  withr::local_options(list(concert.checkpoint_rows = 200L))
  state <- open_curation_checkpoint("large", nrow(cleaned), project)
  withr::local_options(list(concert.curation_checkpoint = state))
  track_checkpoint_rows(plan, cleaned, list(name = "Name"))
  source <- "search_equal_bulk-large"
  response <- data.frame(.query = c(terms[n], "unasked", terms[1L], terms[1L], terms[2L]), hit = 1:5)
  checkpoint_answers(source, cleaned$name, response)
  checkpoint_answers(source, terms[1:2], response)
  expect_identical(batches, 500L)
  expect_identical(state$last$confirmed, n)
  expect_identical(state$last$covered, n + 1L)

  requested <- terms[c(n, 500L, 1L)]
  saved <- checkpoint_read(source, c(requested, "unasked", terms[n]))
  expect_identical(saved$queried, requested)
  expect_identical(saved$rows$hit, c(3L, 4L, 1L))
  expect_equal(NROW(checkpoint_read(source, terms[500L])$rows), 0L)
})

test_that("confirmed starts-with hits and empty responses survive a cold process cache", {
  path <- withr::local_tempdir()
  clear_starts_with_cache()
  withr::defer(clear_starts_with_cache())
  seen <- character()
  local_mocked_bindings(
    ct_chemical_search_start_with = function(name) {
      seen <<- c(seen, name)
      if (name == "no match") {
        return(tibble::tibble())
      }
      tibble::tibble(dtxsid = "DTXSID1", preferredName = "Example", rank = 9L)
    },
    .package = "ComptoxR"
  )
  run <- function() checkpoint_run(path, search_starts_with(c("Example", "no match")))
  first <- run()
  clear_starts_with_cache()
  seen <- character()
  expect_identical(run()$value, first$value)
  again <- checkpoint_run(path, search_starts_with(c("no match", "EXAMPLE")))
  expect_identical(again$value$searchValue, "EXAMPLE")
  expect_equal(nrow(checkpoint_run(path, search_starts_with("no match"))$value), 0L)
  expect_length(seen, 0L)
})

test_that("a matching verified response wins over a different run's mutable RDS accelerator", {
  path <- withr::local_tempdir()
  on.exit({
    .lookup_cache$enabled <- FALSE
    .lookup_cache$lookups <- list()
  })
  get_answer <- function(query) tibble::tibble(searchValue = query, dtxsid = "DTXSID90000001")
  run <- function() checkpoint_run(path, cached_lookup("search_equal_bulk", "MyChemical", get_answer))
  original <- run()$value
  .lookup_cache$enabled <- TRUE
  .lookup_cache$lookups <- list(
    search_equal_bulk = list(
      queried = c("MyChemical", "Unrelated"),
      rows = tibble::tibble(.query = c("MyChemical", "Unrelated"), searchValue = .query, dtxsid = "DTXSID90000002")
    )
  )
  get_answer <- function(...) stop("unexpected lookup")
  expect_identical(run()$value, original)
  expect_setequal(.lookup_cache$lookups$search_equal_bulk$queried, c("MyChemical", "Unrelated"))
})

test_that("an unacknowledged exact miss in a legacy store cannot hide a later confirmed reply", {
  path <- withr::local_tempdir()
  shared <- withr::local_tempdir()
  key <- "MyChemical"
  withr::local_options(list(concert.chemical_cache = shared))
  cache <- chemical_cache_path("search_equal_bulk")
  checkpoint_chemicals(cache, key, NULL)
  called <- 0L
  get_answer <- function(query) {
    called <<- called + 1L
    tibble::tibble(searchValue = query, dtxsid = "DTXSID90000001")
  }
  run <- function() {
    state <- open_curation_checkpoint("plain", 1L, directory = path)
    withr::local_options(list(concert.curation_checkpoint = state))
    cached_lookup("search_equal_bulk", key, get_answer, require_echo = TRUE)
  }
  expect_identical(run()$dtxsid, "DTXSID90000001")
  unlink(cache)
  expect_identical(run()$dtxsid, "DTXSID90000001")
  expect_identical(called, 1L)
})

test_that("recorded PubChem evidence is part of a worker request and its recovery key", {
  term <- "Unknownone"
  store <- list(clean = data.frame(name = term), column_tags = list(name = "Name"), pubchem = TRUE)
  recorded <- list(Unknownone = list(status = "hit", cids = "10", candidates = "10:DTXSID123"))
  withr::local_options(list(concert.pubchem_evidence = recorded))
  request <- prepare_curation_job(store)
  expect_identical(request$job$options$concert.pubchem_evidence, recorded)
  options(concert.pubchem_evidence = list())
  expect_false(identical(request$job$signature, prepare_curation_job(store)$job$signature))
  options(concert.pubchem_evidence = list(Unknownone = new.env()))
  expect_error(prepare_curation_job(store), "plain")
})

test_that("a timed-out synonym never discards confirmed PubChem CIDs or a sibling link", {
  root <- withr::local_tempdir()
  queries <- character()
  ids <- list()
  run <- function() {
    checkpoint_run(
      root,
      add_pubchem_candidates(
        tibble::tibble(name = "Synthetic name", consensus_status = "error", consensus_dtxsid = NA_character_),
        "name",
        search_fn = function(query, ...) {
          queries <<- c(queries, query)
          tibble::tibble(cid = c(10L, 11L))
        },
        synonyms_fn = function(cid, ...) {
          ids <<- c(ids, list(cid))
          if (length(ids) == 1L) {
            cid <- cid[1L]
          }
          tibble::tibble(cid = cid, synonym = paste0("DTXSID", cid))
        }
      )
    )
  }
  expect_identical(run()$value$pubchem_lookup_status, "synonyms_error")
  second <- run()$value
  expect_identical(second$pubchem_dtxsid_candidates, "10:DTXSID10; 11:DTXSID11")
  expect_identical(queries, "Synthetic name")
  expect_identical(ids, list(10:11, 11L))
  expect_identical(run()$value, second)
})

test_that("a failed parent transformation retries without resolving the same structure again", {
  root <- withr::local_tempdir()
  requests <- list()
  transformations <- 0L
  lookup <- function(ids) {
    requests <<- c(requests, list(ids))
    tibble::tibble(dtxsid = ids, smiles = "CCO.Cl", name = "A", casrn = NA_character_)
  }
  standardize <- function(smiles, workflow) {
    transformations <<- transformations + 1L
    if (transformations == 1L) {
      stop("timeout")
    }
    list(list(sid = "DTXSID90000009", smiles = "CCO"))
  }
  ids <- paste0("DTXSID9000000", 1:3)
  run <- function() {
    checkpoint_run(
      root,
      add_structure_parents(
        tibble::tibble(consensus_dtxsid = ids),
        workflows = "ms-ready",
        lookup_fn = lookup,
        stdize_fn = standardize
      )
    )
  }
  expect_identical(run()$value$data$parent_status_ms_ready, rep("error", 3L))
  expect_identical(run()$value$data$parent_status_ms_ready, rep("parent", 3L))
  expect_identical(requests, list(ids[1:2], ids[3L]))
  expect_identical(transformations, 2L)
})
