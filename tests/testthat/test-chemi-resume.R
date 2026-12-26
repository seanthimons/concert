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
