source("scripts/session-benchmark/ingest.R")

testthat::test_that("import comparison catches changed source keys and short preambles", {
  root <- withr::local_tempdir()
  con <- analytical_db()
  withr::defer(DBI::dbDisconnect(con, shutdown = TRUE))
  inputs <- ingestion_edges(root)
  csv <- compare_readers(con, inputs[["comma"]])
  testthat::expect_true(csv$exact[csv$reader == "release"])
  testthat::expect_true(csv$exact[csv$reader == "duckdb_text"])
  testthat::expect_true(csv$exact[csv$reader == "duckdb_handle"])
  testthat::expect_false(csv$exact[csv$reader == "duckdb_auto"])
  preamble <- compare_readers(con, inputs[["title"]])
  testthat::expect_false(preamble$exact[preamble$reader == "duckdb_auto"])
  cp <- compare_readers(con, inputs[["windows"]])
  testthat::expect_false(cp$exact[cp$reader == "duckdb_text"])
  testthat::expect_true(cp$exact[cp$reader == "release"])
})

testthat::test_that("upload threshold is independent of parsing", {
  sizes <- 50 * 1024^2 + c(-1, 0, 1)
  testthat::expect_identical(
    vapply(
      sizes,
      function(size) {
        concert::validate_file(list(name = "file.csv", size = size))$success
      },
      logical(1)
    ),
    c(TRUE, TRUE, FALSE)
  )
})
