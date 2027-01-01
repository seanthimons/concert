# Merged ranges and sheet selection (#121, #118). The workbook is synthetic;
# data-raw/merged_cells_fixture.py builds it.

merged_fixture <- function() test_path("fixtures", "merged_cells.xlsx")

read_fixture <- function(sheet) {
  raw <- suppressMessages(safely_read_file(merged_fixture(), "xlsx", sheet))
  detection <- detect_data_start(raw)
  list(raw = raw, detection = detection, clean = suppressMessages(extract_ingested_table(raw, detection)))
}

test_that("merged ranges use the coordinates of the table as read", {
  raw <- suppressMessages(safely_read_file(merged_fixture(), "xlsx", "Site A"))
  merges <- attr(raw, "merges")

  # The table starts at B4, so C4:C5 in Excel is column 2, rows 1 to 2
  expect_equal(dim(raw), c(4L, 6L))
  expect_true(any(merges$r1 == 1 & merges$r2 == 2 & merges$c1 == 2 & merges$c2 == 2))
  expect_true(any(merges$r1 == 1 & merges$r2 == 1 & merges$c1 == 4 & merges$c2 == 5))
  # The raw preview keeps what the file holds
  expect_true(is.na(raw[[6]][[4]]))
})

test_that("a two-row merged header is joined and body merges are filled in any column", {
  x <- read_fixture("Site A")

  expect_equal(x$detection$header_rows, 1:2)
  expect_equal(x$detection$header_row, 2)
  expect_equal(x$detection$data_start_row, 3)
  expect_equal(names(x$clean), c("group", "chemical", "casrn", "result_min", "result_max", "units"))
  expect_equal(x$clean$chemical, c("Lead", "Zinc"))
  expect_equal(x$clean$group, c("Metals", "Metals"))
  expect_equal(x$clean$units, c("ug/L", "ug/L"))
})

test_that("a label merged over two columns of results names both", {
  x <- read_fixture("One tier")
  expect_equal(x$detection$header_rows, 1L)
  expect_equal(names(x$clean), c("chemical", "casrn", "result", "result_2"))
  expect_equal(as.numeric(x$clean$result_2), c(2, 4))
})

test_that("titles, notes and merges across fields do not invent data", {
  x <- read_fixture("Report")

  # Title and "Laboratory | Example Lab" stay out of the header
  expect_equal(x$detection$header_rows, 3L)
  expect_equal(names(x$clean), c("chemical", "casrn", "value", "units", "site"))
  # A name merged across Chemical and CASRN is repeated as a name only
  expect_equal(x$clean$chemical[2:3], rep("Unlisted mixture", 2))
  expect_true(all(is.na(x$clean$casrn[2:3])))
  # A merge running past the last record adds no row
  expect_equal(nrow(x$clean), 5L)
  expect_equal(sum(x$clean$site %in% "East"), 1L)
})

test_that("blank cells that are not merged stay blank", {
  expect_equal(read_fixture("Sparse")$clean$note, c("recheck", NA, NA))
  raw <- suppressMessages(safely_read_file(merged_fixture(), "xlsx", "Sparse"))
  expect_message(extract_ingested_table(raw, detect_data_start(raw)), "not merged in the workbook")

  # CSV files cannot say what was merged, so the first-column guess remains
  csv <- tempfile(fileext = ".csv")
  on.exit(unlink(csv))
  writeLines(c("group,chemical,value", "Metals,Lead,1", ",Zinc,2", ",Iron,3"), csv)
  raw <- safely_read_file(csv, "csv")
  expect_message(clean <- extract_ingested_table(raw, detect_data_start(raw)), "assuming merged cells")
  expect_equal(clean$group, rep("Metals", 3))
})

test_that("header rows given by hand are used exactly", {
  raw <- suppressMessages(safely_read_file(merged_fixture(), "xlsx", "Site A"))
  names_for <- function(rows) {
    names(suppressMessages(extract_ingested_table(raw, detect_data_start(raw, "manual", rows))))
  }
  expect_equal(names_for(1:2), names(read_fixture("Site A")$clean))
  expect_equal(names_for(1L)[4:5], c("result", "result_2"))
  # A label merged down into the chosen row still names its column
  expect_equal(names_for(2L), c("group", "chemical", "casrn", "min", "max", "units"))

  expect_null(manual_header_row_error(1:2, 4))
  expect_match(manual_header_row_error(c(1, 3), 4), "consecutive")
  expect_match(manual_header_row_error(4:5, 4), "exceeds")
})

test_that("a data row under a merged header is not taken as a sub-header", {
  raw <- tibble::tibble(
    V1 = c("Substance", "Acetone", "Benzene"),
    V2 = c(NA, "67-64-1", "71-43-2"),
    V3 = c("Result", "1.5", "2"),
    V4 = c(NA, "mg/L", "mg/L")
  )
  attr(raw, "merges") <- tibble::tibble(r1 = c(1L, 1L), r2 = c(1L, 1L), c1 = c(1L, 3L), c2 = c(2L, 4L))
  expect_equal(resolve_header_block(raw, 1L), 1L)

  # Years are labels; measurements are not
  expect_equal(
    is_label_like(c("Min", "2019", "1.5", "<0.5", "67-64-1", "4-nitrophenol")),
    c(TRUE, TRUE, FALSE, FALSE, FALSE, TRUE)
  )
})

test_that("merge refs are found across read chunks and namespace prefixes", {
  dir <- tempfile()
  dir.create(dir)
  on.exit(unlink(dir, recursive = TRUE))
  xml <- paste0(
    "<x:worksheet><x:sheetData>",
    strrep("<x:row/>", 50),
    "</x:sheetData><x:mergeCells count=\"2\"><x:mergeCell ref=\"A1:B1\"/><x:mergeCell ref=\"AA3:AB9\"/>",
    "</x:mergeCells></x:worksheet>"
  )
  writeLines(xml, file.path(dir, "sheet1.xml"))
  zipped <- file.path(dir, "book.zip")
  withr::with_dir(dir, utils::zip("book.zip", "sheet1.xml", flags = "-q"))
  skip_if_not(file.exists(zipped), "no zip program")

  for (size in c(7, 64, 1e6)) {
    expect_equal(read_merge_refs(zipped, "sheet1.xml", chunk_size = size), c("A1:B1", "AA3:AB9"))
  }
  expect_equal(excel_col_number(c("A", "Z", "AA", "XFD")), c(1L, 26L, 27L, 16384L))
})

# --- Sheets ---

test_that("sheets are listed, and a hidden first sheet is not the default", {
  info <- excel_sheet_info(merged_fixture())
  expect_equal(info$name[1:3], c("Archive", "Site A", "Site B"))
  expect_equal(which(info$hidden), 1L)

  expect_warning(
    expect_message(raw <- safely_read_file(merged_fixture(), "xlsx"), "reading 'Site A'"),
    "hidden first sheet 'Archive'"
  )
  expect_equal(attr(raw, "sheet"), "Site A")
  expect_equal(attr(safely_read_file(merged_fixture(), "xlsx", "Archive"), "sheet"), "Archive")
  expect_error(safely_read_file(merged_fixture(), "xlsx", "Nope"), "Available sheets: Archive, Site A")
})

test_that("date cells are recovered from the selected sheet", {
  skip_if_not_installed("writexl")
  path <- tempfile(fileext = ".xlsx")
  on.exit(unlink(path))
  writexl::write_xlsx(
    list(
      First = data.frame(cas = "67-64-1", name = "acetone"),
      Second = data.frame(cas = as.POSIXct("1975-09-02", tz = "UTC"), name = "dichloromethane")
    ),
    path
  )
  expect_equal(suppressMessages(read_excel_robust(path, "Second"))$V1, c("cas", "1975-09-02"))
})

test_that("headless, template and replay read the same sheet and rows", {
  tags <- list(chemical = "Name", casrn = "CASRN", result_min = "Result", units = "Unit")
  for (case in list(list("Site A", c("Lead", "Zinc")), list("Site B", c("Benzene", "Toluene")))) {
    state <- suppressMessages(stage_ingest(merged_fixture(), tags, sheet = case[[1]]))
    expect_equal(state$clean_data$chemical, case[[2]])
    expect_equal(state$detection$sheet, case[[1]])

    out_dir <- withr::local_tempdir()
    env <- new.env()
    sys.source(suppressMessages(curate_decisions_template(merged_fixture(), out_dir, sheet = case[[1]])), envir = env)
    expect_equal(env$sheet, case[[1]])
    expect_equal(env$header_row, 1:2)

    script <- generate_concert_script(
      "in.xlsx",
      "out.xlsx",
      tags,
      state$detection$header_rows,
      sheet = state$detection$sheet
    )
    expect_match(script, sprintf('sheet = "%s"', case[[1]]), fixed = TRUE)
    expect_match(script, "header_row = 1:2", fixed = TRUE)
    replayed <- suppressMessages(stage_ingest(merged_fixture(), tags, header_row = 1:2, sheet = case[[1]]))
    expect_equal(replayed$clean_data, state$clean_data)
  }
})

test_that("an exported session restores its sheet and header rows", {
  config <- tibble::tibble(key = c("header_row", "header_rows", "sheet"), value = c("2", "1,2", "Site B"))
  restored <- hydrate_detection(config)
  expect_equal(restored$header_rows, 1:2)
  expect_equal(restored$data_start_row, 3)
  expect_equal(restored$sheet, "Site B")

  # Exports made before sheets were recorded
  old <- hydrate_detection(config[1, ])
  expect_equal(old$header_rows, 2L)
  expect_equal(old$metadata_rows, 1L)
  expect_null(old$sheet)

  # A malformed range must not produce a negative number of metadata rows.
  config$value[2] <- "0,1,2"
  expect_identical(hydrate_detection(config)$header_rows, 2L)
  config$value[1:2] <- c("0", "0")
  expect_identical(hydrate_detection(config)$header_rows, 1L)
})
