# Exercise the real headless workflow with deterministic remote transports.
chemi_review_fixture <- function(dir, n = 26L) {
  input <- file.path(dir, "inputs.csv")
  terms <- paste("Compound", seq_len(n))
  ids <- paste0("DTXSID", seq_len(n))
  readr::write_csv(tibble::tibble(chemical = terms, result = seq_len(n)), input)
  withr::local_options(
    list(concert.chemical_cache = file.path(dir, "responses"), ComptoxR.chemi_burl = "https://example.org/api"),
    .local_envir = parent.frame()
  )
  local_mocked_bindings(
    dss_connect = function(...) NULL,
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = ids[match(query, terms)], preferredName = query, rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) {
      lapply(ids, function(id) {
        i <- as.integer(sub("DTXSID", "", id))
        list(result = "FOUND", chemical = list(sid = id, smiles = paste0("[Na+].", strrep("C", i), "[O-]")))
      })
    },
    .package = "ComptoxR",
    .env = parent.frame()
  )
  function() {
    curate_headless(
      input,
      NULL,
      list(chemical = "Name"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE,
      desalt = TRUE
    )
  }
}

test_that("headless Chemi requests ramp up after success and slow down after service errors", {
  run <- chemi_review_fixture(withr::local_tempdir())
  width <- 2L
  active <- integer()
  requests <- 0L
  local_mocked_bindings(
    multi_set = function(total_con, host_con, ...) {
      width <<- min(total_con, host_con)
    },
    multi_add = function(handle, done, fail, ...) {
      requests <<- requests + 1L
      if (requests == 17L) {
        return(fail("Operation timed out"))
      }
      status <- if (requests == 33L) 503L else 200L
      done(list(status_code = status, content = charToRaw('[{"sid":"DTXSID99"}]')))
    },
    multi_run = function(pool) active <<- c(active, width),
    .package = "curl"
  )
  expect_warning(result <- run(), "failed for 2 rows")
  expect_equal(active, c(2, 4, 2, 1))
  expect_equal(sum(result$data$parent_status_qsar_ready == "error"), 2)
  expect_true(all(result$data$parent_status_ms_ready == "parent"))
})

test_that("an interrupted Chemi run resumes completed transformations and retries malformed answers", {
  dir <- withr::local_tempdir()
  run <- chemi_review_fixture(dir, 18L)
  calls <- 0L
  local_mocked_bindings(
    multi_add = function(handle, done, ...) {
      calls <<- calls + 1L
      if (calls == 17L) {
        stop("interrupted at second window")
      }
      body <- if (calls == 1L) {
        "{}"
      } else if (calls == 2L) {
        "[]"
      } else {
        '[{"sid":"DTXSID1","smiles":"CO"}]'
      }
      done(list(status_code = 200L, content = charToRaw(body)))
    },
    multi_run = function(...) NULL,
    .package = "curl"
  )
  expect_error(run(), "interrupted at second window")
  calls <- 100L
  resumed <- run()
  expect_equal(calls - 100L, 21L)
  expect_identical(resumed$data$parent_status_ms_ready[1], "no_parent")
  expect_identical(resumed$data$parent_status_qsar_ready[1], "self")
  expect_true(all(resumed$data$parent_status_qsar_ready[-1] == "parent"))
  expect_equal(nrow(resumed$recovery), 0L)
})

test_that("small Chemi calls checkpoint only complete components and distinguish empty arrays", {
  run <- chemi_review_fixture(withr::local_tempdir(), 2L)
  calls <- 0L
  local_mocked_bindings(
    chemi_stdizer = function(...) {
      calls <<- calls + 1L
      switch(as.character(calls), "1" = list(list(name = "Incomplete")), "2" = list(), list(list(sid = "DTXSID77")))
    },
    .package = "ComptoxR"
  )
  expect_warning(first <- run(), "failed for 1 rows")
  expect_identical(first$data$parent_status_qsar_ready, c("error", "parent"))
  expect_identical(first$data$parent_status_ms_ready, c("no_parent", "parent"))
  expect_identical(run()$data$parent_dtxsid_qsar_ready, rep("DTXSID77", 2L))
  expect_equal(calls, 5)
})

test_that("a long Chemi retry interval leaves unstarted requests retryable", {
  run <- chemi_review_fixture(withr::local_tempdir(), 18L)
  requests <- 0L
  local_mocked_bindings(
    multi_add = function(handle, done, ...) {
      requests <<- requests + 1L
      if (requests == 1L) {
        return(done(list(
          status_code = 429L,
          headers = charToRaw("HTTP/1.1 429 Too Many Requests\r\nRetry-After: 120\r\n\r\n")
        )))
      }
      done(list(status_code = 200L, content = charToRaw("[]")))
    },
    multi_run = function(...) NULL,
    .package = "curl"
  )
  expect_warning(first <- run(), "failed for 11 rows")
  expect_equal(requests, 16L)
  expect_equal(nrow(first$recovery), 21L)
  expect_equal(nrow(run()$recovery), 0L)
  expect_equal(requests, 37L)
})

test_that("a window of rejected structures does not starve later workflows", {
  run <- chemi_review_fixture(withr::local_tempdir(), 10L)
  requests <- 0L
  local_mocked_bindings(
    multi_add = function(handle, done, ...) {
      requests <<- requests + 1L
      done(list(status_code = if (requests <= 16L) 422L else 200L, content = charToRaw("[]")))
    },
    multi_run = function(...) NULL,
    .package = "curl"
  )
  out <- suppressWarnings(run())
  expect_equal(nrow(out$recovery), 16L)
  expect_equal(sum(out$data$parent_status_ms_ready == "no_parent"), 2L)
})

test_that("missing optional Chemi fields preserve a valid component but cannot identify one", {
  run <- chemi_review_fixture(withr::local_tempdir(), 1L)
  calls <- 0L
  local_mocked_bindings(
    chemi_stdizer = function(...) {
      calls <<- calls + 1L
      list(list(sid = if (calls == 1L) "DTXSID77" else NA, name = NA, casrn = NA, smiles = NA))
    },
    .package = "ComptoxR"
  )
  result <- suppressWarnings(run())
  expect_identical(result$data$parent_dtxsid_qsar_ready, "DTXSID77")
  expect_identical(result$data$parent_status_ms_ready, "error")
  expect_equal(nrow(result$recovery), 1L)
})
