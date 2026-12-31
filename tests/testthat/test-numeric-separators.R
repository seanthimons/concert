test_that("numeric separators preserve magnitude, qualifiers and range bounds (#218)", {
  raw <- c("0,05", "<0,05", "1,5", "1.234,56", "1,2,3", "1,234.5", "-2,5e-2", "0..00013", "1..2", "-1,5--0,5")
  expect_warning(out <- parse_numeric_results(raw), "2 values")
  expect_identical(out$orig_result, raw[c(1:10, 10, 10)])
  expect_equal(out$numeric_value, c(0.05, 0.05, 1.5, 1234.56, NA, 1234.5, -0.025, 0.00013, NA, -1.5, -1, -0.5))
  expect_identical(out$qualifier[2], "<")
  expect_identical(which(out$parse_flag == "unparseable"), c(5L, 9L))
})

test_that("only consistent column evidence resolves ambiguous comma groups", {
  expect_warning(single <- parse_numeric_results("<1,234"), "1 value")
  expect_identical(single$qualifier, "<")
  expect_true(is.na(single$numeric_value))
  expect_warning(mixed <- parse_numeric_results(c("1,5", rep("1,234", 3), "2.5")), "3 values")
  expect_equal(mixed$numeric_value, c(1.5, NA, NA, NA, 2.5))
  for (idx in list(1:3, 3:1, c(rep(1L, 10001L), 3, 2))) {
    point <- parse_numeric_results(c("1,234", "0.5", "1,234,567")[idx])
    expect_equal(point$numeric_value, c(1234, 0.5, 1234567)[idx])
    comma <- parse_numeric_results(c("1,234", "0,5", "<2,5 E - 2")[idx])
    expect_equal(comma$numeric_value, c(1.234, 0.5, 0.025)[idx])
  }
})

test_that("headless harmonization shares column evidence across embedded units and preserves review values (#218)", {
  rows <- data.frame(
    chemical = "Acetone",
    result = c("1,234 mg/L", "0,5 mg/L", "1.5 mg/L", "<bad mg/L"),
    limit = c("1,234 mg/L", "0,5", "0,05", "1,2,3"),
    uncertainty = c("0,001 mg/L", "0,05", "0,5", "0,01")
  )
  path <- withr::local_tempfile(fileext = ".csv")
  readr::write_csv(rows, path)
  result <- suppressWarnings(curate_headless(
    path,
    NULL,
    list(chemical = "Name", result = "Result", limit = "ReportingLimit", uncertainty = "Uncertainty"),
    header_row = 1L,
    write_files = FALSE,
    verbose = FALSE,
    offline = TRUE,
    harmonize = TRUE,
    unit_map = data.frame(from_unit = "mg/L", to_unit = "ug/L", multiplier = 1000),
    corrections = data.frame(pattern = "bad", replacement = "0,05")
  ))
  audit <- result$harmonize_audit
  expect_identical(audit$original_value, c(rows$result, rows$limit, rows$uncertainty))
  expect_identical(audit$corrected_value[4], "<0,05")
  expect_identical(audit$qualifier[4], "<")
  expect_identical(which(audit$parse_flag == "unparseable"), c(1L, 8L))
  expect_equal(audit$harmonized_value[c(1, 4, 5, 8, 9)], c(NA, 50, 1234, NA, 1))
  expect_equal(result$data$toxval_numeric, c(NA, 500, 1500, 50))
})

test_that("mixed column evidence cannot turn grouped point values into ordinary decimals", {
  expect_warning(out <- parse_numeric_results(c("1,5", "1.234", "0.5", "1,234")), "2 values")
  expect_equal(out$numeric_value, c(1.5, NA, 0.5, NA))
  expect_equal(parse_numeric_results(c("1.234,56", "2.300"))$numeric_value, c(1234.56, 2300))
  expect_equal(parse_numeric_results("1.234")$numeric_value, 1.234)
})
