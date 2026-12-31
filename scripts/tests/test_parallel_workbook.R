# Run from the checkout root against an installed candidate.
testthat::test_that("the optional writer is staged and cannot replace a good workbook after an error", {
  root <- withr::local_tempdir()
  path <- file.path(root, "download.xlsx")
  sheets <- list(ids = data.frame(value = 1:4))
  concert::write_curation_output(path, sheets = sheets)
  original <- readBin(path, "raw", n = file.size(path))
  withr::local_options(list(concert.xlsx_writer = function(x, staged) {
    writeBin(as.raw(1:3), staged)
    stop("deliberately interrupted")
  }))
  testthat::expect_error(concert::write_curation_output(path, sheets = sheets), "deliberately interrupted")
  testthat::expect_identical(readBin(path, "raw", n = file.size(path)), original)
  testthat::expect_identical(list.files(root), "download.xlsx")
})

source("inst/scripts/parallel_workbook.R", local = TRUE)
writer <- parallel_workbook_writer(source = "inst/scripts/parallel_workbook.cpp")

# The original writer streams this many cells with the pinned release.
workbook_fixture <- function(n = 45001L) {
  large <- data.frame(
    key = sprintf("%08d", seq_len(n)),
    value = rep_len(c(NA_real_, 1 / 3, 0.00000123, -78.9, 0), n),
    vote = rep_len(c(FALSE, NA, TRUE), n),
    text = rep_len(c("chemical", "quoted ' c", 'A "B" C', "http://example.org", "", NA, "=2+3"), n),
    count = seq_len(n)
  )
  for (i in 6:28) {
    large[[paste0("id", i)]] <- rep(NA_character_, n)
  }
  large$id27[n] <- "last"
  list(IDs = large, Notes = data.frame(review = "A&B <C>"))
}

sheet_bytes <- function(file) {
  entries <- utils::unzip(file, list = TRUE)
  setNames(
    vapply(
      seq_len(nrow(entries)),
      function(i) {
        input <- unz(file, entries$Name[i], "rb")
        on.exit(close(input))
        bytes <- readBin(input, "raw", entries$Length[i])
        stopifnot(length(bytes) == entries$Length[i])
        if (entries$Name[i] == "docProps/core.xml") {
          bytes <- charToRaw(gsub("[0-9]{4}-[0-9-]{5}T[0-9:]{8}Z", "timestamp", rawToChar(bytes)))
        }
        digest::digest(bytes, "sha256", serialize = FALSE)
      },
      character(1)
    ),
    entries$Name
  )
}

testthat::test_that("ordered blocks reproduce all ordinary workbook entries, including the last partial block", {
  root <- withr::local_tempdir()
  reference <- file.path(root, "reference.xlsx")
  fast <- file.path(root, "fast.xlsx")
  data <- workbook_fixture()
  writexl::write_xlsx(data, reference)
  testthat::expect_true(writer(data, fast))
  testthat::expect_identical(sheet_bytes(fast), sheet_bytes(reference))
  testthat::expect_identical(readxl::excel_sheets(fast), names(data))
  testthat::expect_identical(readxl::read_excel(fast, range = "AA45002:AA45002", col_names = "value")[[1]], "last")
})

testthat::test_that("only plain data frames and tibbles use the parallel writer", {
  sheets <- workbook_fixture()
  testthat::expect_true(streamable_workbook(sheets))
  sheets$IDs <- tibble::as_tibble(sheets$IDs)
  testthat::expect_true(streamable_workbook(sheets))
  class(sheets$IDs) <- c("custom_sheet", class(sheets$IDs))
  testthat::expect_false(streamable_workbook(sheets))
})

testthat::test_that("special values late in a sheet fall back without changing the workbook", {
  root <- withr::local_tempdir()
  data <- workbook_fixture()
  data$IDs$text[45001] <- " <x & y> "
  reference <- file.path(root, "original.xlsx")
  writexl::write_xlsx(data, reference)
  path <- file.path(root, "escaped.xlsx")
  testthat::expect_false(writer(data, path))
  testthat::expect_identical(sheet_bytes(path), sheet_bytes(reference))
  testthat::expect_setequal(list.files(root), c("original.xlsx", "escaped.xlsx"))
  dates <- list(a = data.frame(d = as.Date("2024-01-01")))
  testthat::expect_false(writer(dates, file.path(root, "date.xlsx")))
})

testthat::test_that("ambiguous numeric, empty and decorated cells are delegated without alteration", {
  root <- withr::local_tempdir()
  data <- workbook_fixture()
  for (type in c("negative-zero", "empty", "date", "preserve", "control", "escape")) {
    sheets <- data
    n <- nrow(sheets$IDs)
    if (type == "negative-zero") {
      sheets$IDs$value[n] <- -0.0
    }
    if (type == "empty") {
      sheets$IDs[n, ] <- NA
    }
    if (type == "date") {
      sheets$IDs$day <- as.Date("2025-12-02")
    }
    if (type == "preserve") {
      sheets$IDs$text[n] <- "\u00b5g/L "
    }
    if (type == "control") {
      sheets$IDs$text[n] <- "a\tb"
    }
    if (type == "escape") {
      sheets$IDs$text[n] <- "_x000A_"
    }
    path <- file.path(root, paste0(type, ".xlsx"))
    testthat::expect_false(writer(sheets, path))
    testthat::expect_identical(readxl::excel_sheets(path), names(sheets))
  }
})

testthat::test_that("chemical qualifiers, units and non-ASCII names keep the streaming path and exact cell text", {
  root <- withr::local_tempdir()
  reference <- file.path(root, "reference.xlsx")
  fast <- file.path(root, "fast.xlsx")
  data <- workbook_fixture()
  labels <- c("α-pinene", "<0.005", "A & B", "Arsenic > 2", "≤ 5 µg/L", "C₆H₆", "鉛", "<&> &amp;", "β > α & < γ")
  labels <- c(labels, iconv("Café", from = "UTF-8", to = "latin1"))
  data$IDs$text <- rep_len(labels, nrow(data$IDs))
  data$IDs$text[45001L] <- "\u00b5g/L"
  writexl::write_xlsx(data, reference)
  testthat::expect_true(writer(data, fast))
  testthat::expect_identical(sheet_bytes(fast), sheet_bytes(reference))
  observed <- readxl::read_excel(fast, range = "D2:D11", col_names = "name")[[1]]
  testthat::expect_identical(observed, enc2utf8(labels))
})
