source("inst/scripts/curation_project.R", local = TRUE)

testthat::test_that("the optional lookup store never opens a second write path", {
  root <- withr::local_tempdir()
  db <- open_sqlite_store(file.path(root, "chemical_cache.sqlite"), "cache", TRUE)
  withr::defer(DBI::dbDisconnect(db))
  withr::local_options(list(concert.chemical_cache = root))
  path <- concert:::chemical_cache_path("search_equal_by_query")
  rows <- tibble::tibble(.query = c("B", "A", "B"), id = 1:3, nested = list("a", "b", c("c", "d")))
  empty <- list(queried = character(), rows = NULL)
  with_lookup_store(db, {
    concert:::checkpoint_chemicals(path, c("A", "B", "missing"), rows)
    testthat::expect_false(file.exists(path))
    testthat::expect_identical(concert:::read_chemical_cache(path, c("A", "B"))$rows, rows)
    testthat::expect_identical(concert:::read_chemical_cache(path, c("missing", "retry"))$queried, "missing")
    testthat::expect_identical(concert:::search_evidence_checksums(root), lookup_checksums(db, root))
    saved <- concert:::search_evidence_checksums(root)
    testthat::expect_identical(concert:::read_chemical_cache(path, "B", TRUE), empty)
    testthat::expect_false(identical(concert:::search_evidence_checksums(root), saved))
    testthat::expect_identical(concert:::read_chemical_cache(path)$rows, rows[2, ])
    withr::with_options(list(concert.chemical_cache = FALSE), {
      testthat::expect_identical(
        concert:::read_chemical_cache(concert:::chemical_cache_path("search_equal_by_query")),
        empty
      )
    })
  })
  testthat::expect_null(getOption("concert.lookup_store"))
  testthat::expect_identical(concert:::read_chemical_cache(path), empty)
  DBI::dbExecute(db, "UPDATE blocks SET payload = zeroblob(length(payload))")
  testthat::expect_error(with_lookup_store(db, concert:::read_chemical_cache(path), allow_bypass = FALSE), "checksum")
  testthat::expect_warning(
    with_lookup_store(db, {
      testthat::expect_identical(concert:::read_chemical_cache(path), empty)
      testthat::expect_identical(concert:::read_chemical_cache(path), empty)
    }),
    "disabled"
  )
  testthat::expect_null(getOption("concert.lookup_store"))
})

testthat::test_that("a lookup connection cannot be reused by a different process", {
  # Simulate a worker change without actually forking a live SQLite handle.
  store <- new.env()
  sys.source("inst/scripts/curation_project.R", envir = store)
  db <- store$open_sqlite_store(withr::local_tempfile(), "cache", TRUE)
  withr::defer(DBI::dbDisconnect(db))
  rows <- tibble::tibble(.query = "A", id = 1L)
  store$cache_write(db, "service", "A", rows)
  callbacks <- store$lookup_methods(db, allow_bypass = FALSE)
  store$Sys.getpid <- function() -1L
  testthat::expect_error(store$with_lookup_store(db, TRUE), "current process")
  testthat::expect_error(callbacks$read_chemical_cache("service", "A"), "current process")
  testthat::expect_error(callbacks$checkpoint_chemicals("service", "B", NULL), "current process")
  testthat::expect_error(store$cache_read(db, "service", "A", refresh = TRUE), "current process")
  store$Sys.getpid <- Sys.getpid
  testthat::expect_identical(store$cache_read(db, "service"), list(queried = "A", rows = rows))
})
