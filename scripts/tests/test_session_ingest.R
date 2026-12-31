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

testthat::test_that("a file allowed by transport can exceed the worksheet row limit", {
  # One header and a column of ten-byte CSV records are well under 50 MiB.
  limit <- 1048576L
  input <- list(name = "narrow.csv", size = 11 + limit * 10)
  testthat::expect_true(concert::validate_file(input)$success)
  testthat::expect_true(concert::validate_excel_size(data.frame(key = seq_len(limit - 1L)), "Raw"))
  oversized <- data.frame(key = seq_len(limit))
  testthat::expect_error(concert::validate_excel_size(oversized, "Raw"), "row limit")
  path <- file.path(withr::local_tempdir(), "too-tall.xlsx")
  testthat::expect_error(concert::write_curation_output(path, "xlsx", sheets = list(Raw = oversized)), "rows")
  testthat::expect_false(file.exists(path))
})

testthat::test_that("a rejected wide sheet leaves the prior workbook and its last column intact", {
  # A single row exercises the width limits without allocating a tall frame.
  width <- 16384L
  sheet <- function(n) as.data.frame(matrix(seq_len(n), nrow = 1L))
  path <- file.path(withr::local_tempdir(), "wide.xlsx")
  concert::write_curation_output(path, "xlsx", sheets = list(Raw = sheet(width)))
  last <- readxl::read_xlsx(path, range = "XFD2:XFD2", col_names = FALSE, .name_repair = "minimal")
  testthat::expect_equal(last[[1]], width)
  before <- file_sha256(path)
  oversized <- sheet(width + 1L)
  testthat::expect_error(concert::validate_excel_size(oversized, "Raw"), "Sheet 'Raw' exceeds Excel column limit")
  testthat::expect_error(concert::write_curation_output(path, "xlsx", sheets = list(Raw = oversized)), "columns")
  testthat::expect_identical(file_sha256(path), before)
})
