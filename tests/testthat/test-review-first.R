review_first_fixture <- function(dir, search, pubchem = TRUE, bulk = bulk_no_hits) {
  file <- file.path(dir, "decisions.R")
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,result", "Unmatchedname,5"), input)
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical = "Name")',
      "header_row <- 1L",
      sprintf("pubchem <- %s", pubchem)
    ),
    file
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk,
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_search = search,
    pubchem_synonyms = function(...) tibble::tibble(cid = 10L, synonym = "DTXSID123"),
    .package = "ComptoxR",
    .env = parent.frame()
  )
  file
}

test_that("curate_iterate can publish an early review while PubChem completes from the same search", {
  dir <- withr::local_tempdir()
  out <- file.path(dir, "trial")
  searches <- 0L
  early <- NULL
  file <- review_first_fixture(
    dir,
    search = function(...) {
      early <<- utils::read.csv(file.path(out, "early-review", "pending.csv"))
      tibble::tibble(cid = 10L)
    },
    bulk = function(...) {
      searches <<- searches + 1L
      bulk_no_hits(...)
    }
  )
  decisions <- readLines(file)
  result <- curate_iterate(file, out_dir = out, defer_pubchem = TRUE)
  expect_identical(early$name, "Unmatchedname")
  expect_true(is.na(early$pubchem_lookup_status))
  expect_identical(result$pending$pubchem_lookup_status, "hit")
  expect_identical(result$pending$pubchem_dtxsid_candidates, "10:DTXSID123")
  expect_identical(searches, 1L)
  expect_identical(readLines(file), decisions)
  expect_true(curate_iterate(file, out_dir = out, check_lock = TRUE)$current)
  expect_setequal(
    list.files(file.path(out, "early-review")),
    c(
      "identity_review.csv",
      "pending.csv",
      "identifier_diagnostics.csv",
      "candidate_review.csv",
      "review_reconciliation.csv"
    )
  )
  expect_false(dir.exists(file.path(dir, "early-review")))
})

test_that("interrupting deferred PubChem leaves the early review available without a final lock", {
  dir <- withr::local_tempdir()
  calls <- 0L
  file <- review_first_fixture(dir, function(...) {
    calls <<- calls + 1L
    if (calls == 1L) {
      signalCondition(structure(list(message = "Cancelled", call = NULL), class = c("interrupt", "condition")))
    }
    tibble::tibble(cid = integer())
  })
  interrupted <- tryCatch(curate_iterate(file, defer_pubchem = TRUE), interrupt = function(e) TRUE)
  expect_true(interrupted)
  early <- file.path(dir, "early-review", "pending.csv")
  expect_identical(utils::read.csv(early)$name, "Unmatchedname")
  expect_false(curate_iterate(file, check_lock = TRUE, defer_pubchem = TRUE)$current)
  expect_false(file.exists(file.path(dir, "mapping.csv")))
  expect_false(file.exists(file.path(dir, "replay.R")))
  expect_identical(calls, 1L)
  resumed <- curate_iterate(file)
  expect_identical(resumed$pending$pubchem_lookup_status, "no_hit")
  expect_identical(calls, 2L)
})

test_that("the default and a disabled PubChem search both skip the early pass", {
  dir <- withr::local_tempdir()
  calls <- 0L
  file <- review_first_fixture(
    dir,
    function(...) {
      calls <<- calls + 1L
      tibble::tibble(cid = integer())
    },
    pubchem = FALSE
  )
  curate_iterate(file, defer_pubchem = TRUE, defer_parents = TRUE)
  expect_identical(calls, 0L)
  expect_false(dir.exists(file.path(dir, "early-review")))
  cat("pubchem <- TRUE\n", file = file, append = TRUE)
  curate_iterate(file)
  expect_identical(calls, 1L)
  expect_false(dir.exists(file.path(dir, "early-review")))
})

test_that("parent deferral opts into early review without changing final salt evidence", {
  dir <- withr::local_tempdir()
  file <- file.path(dir, "decisions.R")
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,result", "Knowncompound,5", "Unmatchedname hydrochloride,6"), input)
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical = "Name")',
      "header_row <- 1L",
      "desalt <- TRUE",
      "pubchem <- TRUE"
    ),
    file
  )
  early <- file.path(dir, "early-review")
  ready <- FALSE
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      ids <- c(Knowncompound = "DTXSID11", Unmatchedname = "DTXSID22")
      tibble::tibble(searchValue = query, dtxsid = unname(ids[query]), preferredName = query, rank = 9L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      tibble::tibble(dtxsid = ids, preferredName = "Knowncompound")
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    pubchem_search = function(...) tibble::tibble(cid = 10L),
    pubchem_synonyms = function(...) tibble::tibble(cid = 10L, synonym = "DTXSID123"),
    dss_connect = function(...) NULL,
    chemi_resolver_lookup_bulk = function(ids, ...) {
      if ("DTXSID11" %in% ids) {
        ready <<- file.exists(file.path(early, "pending.csv")) && !file.exists(file.path(dir, "run_lock.json"))
        return(list(list(result = "FOUND", chemical = list(sid = "DTXSID11", smiles = "CCO"))))
      }
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    .package = "ComptoxR"
  )
  default_dir <- file.path(dir, "default")
  default <- curate_iterate(file, out_dir = default_dir, verbose = FALSE)
  expect_false(dir.exists(file.path(default_dir, "early-review")))
  run <- curate_iterate(file, verbose = FALSE, defer_parents = TRUE)
  expect_identical(run$pending, default$pending)
  expect_identical(run$state$resolution_state, default$state$resolution_state)
  expect_true(ready)
  expect_identical(run$pending$parent_dtxsid_candidates, "DTXSID22")
  expect_identical(run$pending$pubchem_lookup_status, "hit")
  expect_identical(readLines(file.path(early, "pending.csv")), readLines(file.path(dir, "pending.csv")))
  expect_false("parent_status_qsar_ready" %in% names(utils::read.csv(file.path(early, "identity_review.csv"))))
  expect_identical(run$state$resolution_state$parent_status_qsar_ready[1], "self")
  expect_false(file.exists(file.path(early, "run_lock.json")))
  expect_true(curate_iterate(file, check_lock = TRUE)$current)

  for (defer in c(FALSE, TRUE)) {
    out <- file.path(dir, if (defer) "both" else "pubchem")
    final <- curate_iterate(file, out_dir = out, verbose = FALSE, defer_pubchem = TRUE, defer_parents = defer)
    preview <- utils::read.csv(file.path(out, "early-review", "identity_review.csv"))
    expect_identical("parent_status_qsar_ready" %in% names(preview), !defer)
    if (!defer) {
      expect_identical(preview$parent_status_qsar_ready[1], "self")
    }
    pending <- utils::read.csv(file.path(out, "early-review", "pending.csv"))
    expect_true(is.na(pending$pubchem_lookup_status))
    expect_identical(pending$parent_dtxsid_candidates, "DTXSID22")
    expect_identical(final$pending, default$pending)
    expect_identical(final$state$resolution_state, default$state$resolution_state)
  }
})

test_that("a degraded primary search stays fixed during deferred review and retries next run", {
  dir <- withr::local_tempdir()
  attempts <- 0L
  file <- review_first_fixture(
    dir,
    search = function(...) tibble::tibble(cid = 10L),
    bulk = function(...) {
      attempts <<- attempts + 1L
      if (attempts <= 2L) {
        stop(errorCondition("HTTP 503 response", status = 503L, class = "comptoxr_http_result_error"))
      }
      bulk_no_hits(...)
    }
  )
  run <- function() suppressWarnings(curate_iterate(file, verbose = FALSE, defer_pubchem = TRUE))
  first <- run()
  expect_true("exact_name" %in% first$state$search_failures$lookup)
  expect_identical(first$pending$pubchem_lookup_status, "hit")
  expect_identical(attempts, 2L)
  next_run <- run()
  expect_false("exact_name" %in% next_run$state$search_failures$lookup)
  expect_identical(attempts, 3L)
})

test_that("deferred PubChem runs while independent structure requests are in flight", {
  skip_if_not_installed("callr")
  dir <- withr::local_tempdir()
  compounds <- paste("Compound", letters[1:8])
  ids <- paste0("DTXSID", seq_along(compounds))
  in_flight <- overlap <- interrupt <- unavailable <- enriched <- FALSE
  file <- review_first_fixture(
    dir,
    search = function(...) {
      if (interrupt) {
        signalCondition(structure(list(message = "Cancelled", call = NULL), class = c("interrupt", "condition")))
      }
      overlap <<- in_flight && file.exists(file.path(dir, "early-review", "pending.csv"))
      tibble::tibble(cid = 10L)
    },
    bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = ids[match(query, compounds)], preferredName = query, rank = 9L)
    }
  )
  cat("desalt <- TRUE\n", file = file, append = TRUE)
  readr::write_csv(tibble::tibble(chemical = c(compounds, "Unmatchedname"), result = 1:9), file.path(dir, "input.csv"))
  local_mocked_bindings(
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      tibble::tibble(dtxsid = ids, preferredName = compounds)
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    dss_connect = function(...) NULL,
    chemi_resolver_lookup_bulk = function(ids, ...) {
      lapply(ids, function(id) {
        if (!startsWith(id, "DTXSID")) {
          return(list(result = "NOT_RESOLVED", query = id))
        }
        n <- as.integer(sub("DTXSID", "", id))
        list(result = "FOUND", chemical = list(sid = id, smiles = paste0("[Na+].", strrep("C", n), "[O-]")))
      })
    },
    .package = "ComptoxR"
  )
  local_mocked_bindings(
    multi_add = function(handle, done, ...) done(list(status_code = 200L, content = charToRaw('[{"sid":"DTXSID99"}]'))),
    multi_run = function(...) NULL,
    .package = "curl"
  )
  local_mocked_bindings(
    r_bg = function(func, args, ...) {
      if (unavailable) {
        stop("Cannot start worker")
      }
      in_flight <<- TRUE
      list(
        wait = function(...) {
          path <- file.path(dir, "pubchem-review", "pending.csv")
          enriched <<- file.exists(path) && identical(utils::read.csv(path)$pubchem_lookup_status, "hit")
          in_flight <<- FALSE
        },
        is_alive = function() in_flight,
        kill = function() in_flight <<- FALSE,
        get_result = function() do.call(func, args)
      )
    },
    .package = "callr"
  )
  out <- curate_iterate(file, defer_pubchem = TRUE, defer_parents = TRUE, verbose = FALSE)
  expect_true(overlap)
  expect_true(enriched)
  pub <- file.path(dir, "pubchem-review")
  expect_identical(readLines(file.path(pub, "pending.csv")), readLines(file.path(dir, "pending.csv")))
  expect_false("parent_status_qsar_ready" %in% names(utils::read.csv(file.path(pub, "identity_review.csv"))))
  expect_false(any(file.exists(file.path(pub, c("run_lock.json", "mapping.csv", "curated.xlsx")))))
  expect_false(in_flight)
  expect_identical(out$pending$pubchem_lookup_status, "hit")
  expect_identical(out$state$resolution_state$parent_dtxsid_ms_ready, c(rep("DTXSID99", 8), NA_character_))
  expect_identical(out$state$resolution_state$consensus_dtxsid, c(ids, NA_character_))

  retry <- function(path) {
    curate_iterate(file, out_dir = path, defer_pubchem = TRUE, defer_parents = TRUE, verbose = FALSE)
  }
  interrupted <- file.path(dir, "interrupted")
  interrupt <- TRUE
  expect_true(tryCatch(retry(interrupted), interrupt = function(e) TRUE))
  expect_false(in_flight)
  expect_false(file.exists(file.path(interrupted, "run_lock.json")))
  expect_true(file.exists(file.path(interrupted, "early-review", "pending.csv")))

  interrupt <- FALSE
  unavailable <- TRUE
  serial <- retry(file.path(dir, "serial"))
  expect_identical(serial$state$resolution_state, out$state$resolution_state)
  expect_identical(serial$pending, out$pending)
})

test_that("a complete early pending CSV is available before grouped reports and PubChem", {
  dir <- withr::local_tempdir()
  path <- file.path(dir, "early-review")
  csv <- file.path(path, "pending.csv")
  file <- review_first_fixture(dir, function(...) tibble::tibble(cid = 10L))
  preview <- NULL
  grouped <- FALSE
  result <- withCallingHandlers(
    curate_iterate(file, group_review = TRUE, defer_pubchem = TRUE),
    message = function(m) {
      if (startsWith(conditionMessage(m), "[iterate] Pending CSV available")) {
        preview <<- readLines(csv)
        grouped <<- file.exists(file.path(path, "review_groups.csv"))
      }
    }
  )
  expect_identical(preview, readLines(csv))
  expect_false(grouped)
  expect_false("review_group" %in% names(utils::read.csv(csv)))
  early <- utils::read.csv(file.path(path, "review_groups.csv"))
  expect_false(identical(early$review_group, result$pending$review_group))
  expect_identical(result$pending$pubchem_lookup_status, "hit")
})

test_that("final grouped review reuses the enriched queue only when downstream inputs are unchanged", {
  dir <- withr::local_tempdir()
  file <- review_first_fixture(dir, function(...) tibble::tibble(cid = 10L))
  writeLines(c("chemical,sampled,medium", "Unmatchedname,2020-01-01,water"), file.path(dir, "input.csv"))
  settings <- readLines(file)
  run <- function(tag, folder) {
    writeLines(c(settings, "desalt <- TRUE", "harmonize <- TRUE", tag), file)
    curate_iterate(
      file,
      out_dir = file.path(dir, folder),
      group_review = TRUE,
      defer_pubchem = TRUE,
      defer_parents = TRUE
    )
  }
  expect_message(dated <- run('tag_map$sampled <- "StudyDate"', "dates"), "Reusing pending")
  read_keys <- function(stage) {
    utils::read.csv(file.path(dir, "dates", stage, "review_groups.csv"))$review_group
  }
  expect_false(identical(read_keys("early-review"), read_keys("pubchem-review")))
  expect_identical(read_keys("pubchem-review"), read_keys("."))
  expect_identical(dated$pending$pubchem_lookup_status, "hit")
  expect_true("year" %in% names(utils::read.csv(file.path(dir, "dates", "identity_review.csv"))))
  messages <- utils::capture.output(media <- run('tag_map$medium <- "Media"', "media"), type = "message")
  expect_false(any(grepl("Reusing pending", messages)))
  expect_true("media_original" %in% names(media$state$resolution_state))
})
