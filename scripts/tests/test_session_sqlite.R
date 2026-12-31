source("scripts/session-benchmark/sqlite.R")

testthat::test_that("initialization preserves orphan journals and another creator's reservation", {
  root <- withr::local_tempdir()
  path <- file.path(root, "project.sqlite")
  create <- function() {
    db <- open_trial_db(path, "project", TRUE)
    DBI::dbDisconnect(db)
  }
  marker <- charToRaw("preserve for recovery")
  for (suffix in c("-wal", "-shm", "-journal")) {
    part <- paste0(path, suffix)
    writeBin(marker, part)
    testthat::expect_error(create(), "fresh path")
    testthat::expect_false(file.exists(path))
    testthat::expect_identical(readBin(part, "raw", n = length(marker)), marker)
    unlink(part)
  }
  lock <- paste0(path, ".creating")
  stopifnot(dir.create(lock))
  testthat::expect_error(create(), "reserved")
  testthat::expect_true(dir.exists(lock))
  testthat::expect_false(file.exists(path))
  unlink(lock, recursive = TRUE)
  create()
  testthat::expect_false(dir.exists(lock))
  testthat::expect_error(create(), "fresh path")
  testthat::expect_false(dir.exists(lock))
})

testthat::test_that("SQLite refuses linked database names and journals before opening a file", {
  root <- withr::local_tempdir()
  path <- file.path(root, "project.sqlite")
  open <- function(file, create = FALSE) {
    db <- open_trial_db(file, "project", create)
    DBI::dbDisconnect(db)
  }
  target <- file.path(root, "missing")
  for (suffix in c("", "-wal", "-shm", "-journal")) {
    alias <- paste0(path, suffix)
    stopifnot(file.symlink(target, alias))
    testthat::expect_error(open(path, TRUE), "linked")
    testthat::expect_false(file.exists(path))
    testthat::expect_false(file.exists(target))
    testthat::expect_identical(Sys.readlink(alias), target)
    unlink(alias)
  }
  open(path, TRUE)
  alias <- file.path(root, "other.sqlite")
  stopifnot(file.symlink(path, alias))
  testthat::expect_error(open(alias), "linked")
  unlink(alias)
  stopifnot(file.link(path, alias))
  testthat::expect_error(open(path), "linked")
  testthat::expect_error(open(alias), "linked")
  unlink(alias)
  testthat::expect_silent(open(path))
})

testthat::test_that("cache hits, confirmed misses and failed refreshes stay scoped across restarts", {
  path <- withr::local_tempfile(fileext = ".sqlite")
  first <- open_trial_db(path, "cache", create = TRUE)
  data <- tibble::tibble(.query = c("B", "A", "B"), id = 1:3, nested = list("a", "b", c("c", "d")))
  cache_write(first, "service-v1", c("A", "B", "missing"), data)
  DBI::dbDisconnect(first)
  next_read <- open_trial_db(path, "cache")
  withr::defer(DBI::dbDisconnect(next_read))
  response <- cache_read(next_read, "service-v1", c("A", "B", "missing", "retry"))
  testthat::expect_identical(response$queried, c("A", "B", "missing"))
  testthat::expect_identical(response$rows, data)
  testthat::expect_length(cache_read(next_read, "service-v2", "B")$queried, 0L)
  testthat::expect_length(cache_read(next_read, NULL, "B")$queried, 0L)
  testthat::expect_length(cache_read(next_read, "service-v1", "B", refresh = TRUE)$queried, 0L)
  testthat::expect_identical(cache_read(next_read, "service-v1", c("B", "A"))$rows, data[2, ])
  cache_write(next_read, "service-v1", "B", data[3, ])
  testthat::expect_identical(cache_read(next_read, "service-v1", "B")$rows, data[3, ])
})

testthat::test_that("multiple batches keep interleaved candidates ordered and isolate new answers", {
  db <- open_trial_db(withr::local_tempfile(), "cache", create = TRUE)
  withr::defer(DBI::dbDisconnect(db))
  keys <- sprintf("name-%04d", seq_len(700))
  data <- tibble::tibble(.query = c(keys, rev(keys)), rank = rep(1:2, each = 700))
  cache_write(db, "names", keys, data)
  testthat::expect_identical(cache_read(db, "names", keys)$rows, data)
  cache_write(db, "names", "name-0001", data[1, ])
  testthat::expect_identical(cache_read(db, "names", keys)$rows, rbind(data[2:1399, ], data[1, ]))
  cache_write(db, "names", "confirmed miss", NULL)
  testthat::expect_identical(cache_read(db, "names", "confirmed miss"), list(queried = "confirmed miss", rows = NULL))
  cache_write(db, "names", character(), NULL, invalidate = keys)
  testthat::expect_length(cache_read(db, "names", keys)$queried, 0L)
})

testthat::test_that("the release retries only unanswered names and can refresh or opt out", {
  path <- withr::local_tempfile()
  db <- open_trial_db(path, "cache", create = TRUE)
  withr::defer(DBI::dbDisconnect(db))
  calls <- list()
  fetch <- function(query) {
    calls[[length(calls) + 1L]] <<- query
    if (length(calls) == 1L) {
      query <- setdiff(query, "retry")
    }
    tibble::tibble(searchValue = query, dtxsid = ifelse(query == "missing", NA_character_, "DTXSID1"), rank = 9L)
  }
  testthat::local_mocked_bindings(ct_chemical_search_equal_bulk = fetch, .package = "ComptoxR")
  withr::local_options(list(concert.chemical_cache = withr::local_tempdir()))
  with_cache_trial(db, {
    terms <- c("found", "missing", "retry")
    first <- concert:::search_exact(terms)
    testthat::expect_identical(calls, list(terms, "retry"))
    testthat::expect_identical(concert:::search_exact(terms), first)
    testthat::expect_length(calls, 2L)
    cache_read(db, concert:::chemical_cache_path("search_equal_bulk"), "found", refresh = TRUE)
    testthat::expect_identical(concert:::search_exact(terms), first)
    testthat::expect_identical(calls[[3]], "found")
    withr::local_options(list(ComptoxR.ctx_burl = "https://example.org/alternate/"))
    testthat::expect_identical(concert:::search_exact(terms), first)
    testthat::expect_identical(calls[[4]], terms)
    withr::local_options(list(concert.chemical_cache = FALSE))
    testthat::expect_identical(concert:::search_exact(terms), first)
    testthat::expect_identical(calls[[5]], terms)
  })
})

testthat::test_that("a retry cannot duplicate a decision and a stale edit cannot replace it", {
  path <- withr::local_tempfile()
  con <- open_trial_db(path, "project", TRUE)
  withr::defer(DBI::dbDisconnect(con))
  row <- tibble::tibble(
    original_row_id = 7L,
    chemical = "Test mixture",
    consensus_status = "single",
    consensus_dtxsid = "DTXSID7",
    dtxsid_chemical = "DTXSID7"
  )
  choice <- list(
    selector = list(original_row_id = 7L, chemical = "Test mixture"),
    action = "retain_unresolved",
    scope = "aggregate",
    conflict = "scope",
    reason = "Scope unclear",
    evidence_reference = "fixture:7",
    evidence_fingerprint = concert::identity_evidence_fingerprint(row, 1L)
  )
  event <- prepare_event(row, choice, "reviewer")
  previous <- trial_state(con)
  testthat::expect_equal(save_choice(con, previous, "once", event), 1L)
  testthat::expect_equal(save_choice(con, previous, "once", event), 1L)
  testthat::expect_error(save_choice(con, previous, "different", event), "Stale")
  other <- choice
  other$reason <- "Another reason"
  testthat::expect_error(save_choice(con, trial_state(con), "once", prepare_event(row, other, "reviewer")), "reused")
  testthat::expect_equal(trial_state(con)$revision, 1L)
  restored <- replay_trial(con, row)
  testthat::expect_false(concert::identity_review_state(restored$resolution_state)$identity_eligible)
  testthat::expect_equal(length(restored$identity_decisions), 1L)
  row$dtxsid_chemical <- "DTXSID77"
  testthat::expect_error(prepare_event(row, choice, "reviewer"), "evidence changed")
  testthat::expect_equal(nrow(replay_trial(con, row)$identity_drift), 1L)
})

testthat::test_that("a full database leaves the checkpoint intact and corrupt lookups do not become misses", {
  db <- open_trial_db(withr::local_tempfile(), "project", TRUE)
  withr::defer(DBI::dbDisconnect(db))
  start <- trial_state(db)
  pages <- scalar_sql(db, "PRAGMA page_count")
  stopifnot(scalar_sql(db, paste0("PRAGMA max_page_count = ", pages)) == pages)
  event <- concert:::ledger_json(list(reason = strrep("too large", 10000L)))
  testthat::expect_error(save_choice(db, start, "overflow", event), "full")
  testthat::expect_identical(trial_state(db), start)
  testthat::expect_length(trial_history(db), 0L)
  cache <- open_trial_db(withr::local_tempfile(), "cache", TRUE)
  withr::defer(DBI::dbDisconnect(cache))
  cache_write(cache, "exact", "A", tibble::tibble(.query = "A", hit = "B"))
  DBI::dbExecute(cache, "UPDATE blocks SET payload = zeroblob(length(payload))")
  testthat::expect_error(cache_read(cache, "exact", "A"), "checksum")
})

testthat::test_that("cache damage and a busy writer can be isolated without converting hits to misses", {
  root <- withr::local_tempdir()
  path <- file.path(root, "lookup.sqlite")
  db <- open_trial_db(path, "cache", create = TRUE)
  withr::defer(DBI::dbDisconnect(db))
  withr::local_options(list(concert.chemical_cache = root))
  requests <- 0L
  fetch <- function(query) {
    requests <<- requests + length(query)
    tibble::tibble(searchValue = query, dtxsid = "DTXSID1", rank = 9L)
  }
  testthat::local_mocked_bindings(ct_chemical_search_equal_bulk = fetch, .package = "ComptoxR")
  lookup <- function() concert:::search_exact(c("one", "two"))
  original <- with_cache_trial(db, lookup())
  DBI::dbExecute(db, "UPDATE blocks SET checksum = 'bad'")
  testthat::expect_error(with_cache_trial(db, lookup()), "checksum")
  testthat::expect_warning(
    with_cache_trial(
      db,
      {
        testthat::expect_identical(lookup(), original)
        testthat::expect_identical(lookup(), original)
      },
      allow_bypass = TRUE
    ),
    "Lookup cache disabled"
  )
  testthat::expect_equal(requests, 6L)
  testthat::expect_identical(scalar_sql(db, "SELECT checksum FROM blocks"), "bad")

  blocker <- open_trial_db(path, "cache")
  withr::defer(DBI::dbDisconnect(blocker))
  DBI::dbExecute(blocker, "BEGIN IMMEDIATE")
  withr::local_options(list(ComptoxR.ctx_burl = "https://example.org/another-service/"))
  testthat::expect_warning(
    value <- with_cache_trial(db, lookup(), allow_bypass = TRUE),
    "Lookup cache disabled"
  )
  DBI::dbRollback(blocker)
  testthat::expect_identical(value, original)
  testthat::expect_equal(requests, 8L)
  testthat::expect_equal(scalar_sql(db, "SELECT count(*) FROM answers"), 2L)
})

testthat::test_that("saves and retries cannot cover a damaged checkpoint or event", {
  path <- withr::local_tempfile()
  con <- open_trial_db(path, "project", TRUE)
  withr::defer(DBI::dbDisconnect(con))
  base <- trial_state(con)
  event <- '{"reason":"first"}'
  stopifnot(save_choice(con, base, "original", event) == 1L)
  previous <- trial_state(con)
  DBI::dbExecute(con, "UPDATE project SET checkpoint=0")
  testthat::expect_error(save_choice(con, base, "original", event), "Incomplete history")
  testthat::expect_error(save_choice(con, previous, "next", "{}"), "Incomplete history")
  testthat::expect_equal(scalar_sql(con, "SELECT checkpoint FROM project"), 0L)
  testthat::expect_equal(scalar_sql(con, "SELECT count(*) FROM events"), 1L)
  DBI::dbExecute(con, "UPDATE project SET checkpoint=1")
  DBI::dbExecute(con, "UPDATE events SET run='changed' WHERE revision=1")
  testthat::expect_error(save_choice(con, previous, "next", "{}"), "checksum")
  testthat::expect_equal(scalar_sql(con, "SELECT revision FROM project"), 1L)
  DBI::dbExecute(con, "DELETE FROM events")
  testthat::expect_error(save_choice(con, previous, "next", "{}"), "Incomplete history")
  testthat::expect_equal(scalar_sql(con, "SELECT count(*) FROM events"), 0L)
})

testthat::test_that("reopening verifies earlier history and an old request cannot return a changed revision", {
  path <- withr::local_tempfile()
  con <- open_trial_db(path, "project", TRUE)
  base <- trial_state(con)
  stopifnot(save_choice(con, base, "first", "{}") == 1L)
  stopifnot(save_choice(con, trial_state(con), "second", "{}") == 2L)
  testthat::expect_equal(save_choice(con, base, "first", "{}"), 1L)
  DBI::dbExecute(con, "UPDATE events SET revision=0 WHERE revision=1")
  testthat::expect_error(save_choice(con, base, "first", "{}"), "checksum|reused")
  DBI::dbDisconnect(con)
  reopen <- function() {
    db <- open_trial_db(path, "project")
    DBI::dbDisconnect(db)
  }
  testthat::expect_error(reopen(), "Incomplete history")
})
