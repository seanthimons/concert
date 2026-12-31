# Tests for numeric-only detection classification.

classify_one <- function(
  result = NA_real_,
  rl = NA_real_,
  uncertainty = NA_real_,
  qualifier = NA_character_,
  parser_qualifier = NA_character_,
  raw_result_text = NA_character_,
  unit = NA_character_,
  measurement_type = NA_character_,
  coverage = NA_character_,
  detect_operator = ">"
) {
  df <- tibble::tibble(
    result_value = result,
    reporting_limit_value = rl,
    uncertainty_value = uncertainty,
    qualifier = qualifier,
    result_qualifier = parser_qualifier,
    raw_result_text = raw_result_text,
    result_unit = unit,
    measurement_type = measurement_type,
    uncertainty_coverage = coverage
  )

  classify_detection_events(df, detect_operator = detect_operator)
}

test_that("qualifier codes never change numeric result_flag or class", {
  baseline <- classify_one(result = 5, rl = 1)

  qualifiers <- c(
    "J",
    "U",
    "B",
    "RL",
    "NDJ",
    "BDL",
    "B (<10x blank)",
    "not detected by lab narrative"
  )

  for (qualifier in qualifiers) {
    row <- classify_one(result = 5, rl = 1, qualifier = qualifier)

    expect_identical(row$result_flag, baseline$result_flag, info = qualifier)
    expect_identical(row$detection_event_class, baseline$detection_event_class, info = qualifier)
    expect_true(row$qualifier_followup_flag, info = qualifier)
    expect_true(row$detection_review_flag, info = qualifier)
    expect_equal(row$qualifier_followup_values, qualifier, info = qualifier)
  }
})

test_that("parser qualifiers from raw numeric parsing only raise follow-up context", {
  row <- classify_one(result = 15, rl = 10, parser_qualifier = "<", raw_result_text = "<15")

  expect_true(row$result_flag)
  expect_equal(row$detection_event_class, "robust_reportable_detect")
  expect_true(row$qualifier_followup_flag)
  expect_true(row$detection_review_flag)
  expect_equal(row$qualifier_followup_values, "<")
})

test_that("missing reporting limit with positive result is detect plus review", {
  row <- classify_one(result = 0.5, rl = NA_real_)

  expect_true(row$result_flag)
  expect_equal(row$detection_event_class, "review_required")
  expect_equal(row$detection_basis, "positive_result_missing_reporting_limit")
  expect_true(row$detection_review_flag)
  expect_true(row$numeric_followup_flag)
  expect_match(row$numeric_followup_reason, "positive_result_missing_reporting_limit")
})

test_that("strict default treats result equal to reporting limit as non-detect", {
  row <- classify_one(result = 1, rl = 1)

  expect_false(row$result_flag)
  expect_equal(row$detection_event_class, "non_reportable")
  expect_equal(row$detection_basis, "result_at_or_below_reporting_limit")
})

test_that("detect_operator greater-equal treats result equal to reporting limit as detect", {
  row <- classify_one(result = 1, rl = 1, detect_operator = ">=")

  expect_true(row$result_flag)
  expect_equal(row$detection_event_class, "robust_reportable_detect")
})

test_that("zero and missing numeric results are not detects", {
  zero <- classify_one(result = 0, rl = NA_real_)
  missing <- classify_one(result = NA_real_, rl = 1)

  expect_false(zero$result_flag)
  expect_equal(zero$detection_event_class, "non_reportable")
  expect_false(zero$detection_review_flag)

  expect_false(missing$result_flag)
  expect_equal(missing$detection_event_class, "indeterminate")
  expect_equal(missing$detection_basis, "missing_result")
  expect_true(missing$detection_review_flag)
})

test_that("negative uncertainty is invalid and cannot produce inverted intervals", {
  row <- classify_one(result = 20, rl = 10, uncertainty = -100)

  expect_true(row$result_flag)
  expect_true(row$invalid_uncertainty_flag)
  expect_true(is.na(row$lower_2sigma))
  expect_true(is.na(row$upper_2sigma))
  expect_equal(row$detection_event_class, "review_required")
  expect_equal(row$detection_basis, "invalid_negative_uncertainty")
  expect_true(row$detection_review_flag)
})

test_that("negative radiological and non-radiological results differ", {
  rad <- classify_one(result = -0.04, rl = 0.3, unit = "pCi/L")
  chem <- classify_one(result = -2, rl = 1, unit = "mg/L")

  expect_false(rad$result_flag)
  expect_equal(rad$detection_event_class, "negative_reported_non_detect")
  expect_equal(rad$detection_basis, "negative_background_subtracted_result")
  expect_equal(rad$detection_measurement_type, "radiological_activity")

  expect_false(chem$result_flag)
  expect_equal(chem$detection_event_class, "review_required")
  expect_equal(chem$detection_conflict, "negative_non_radiological_result")
  expect_equal(chem$detection_measurement_type, "chemical_concentration")
  expect_true(chem$detection_review_flag)
})

test_that("uncertainty still enriches event class without changing numeric result_flag", {
  robust <- classify_one(result = 0.84, rl = 0.30, uncertainty = 0.21)
  estimated <- classify_one(result = 0.35, rl = 0.30, uncertainty = 0.10)
  ambiguous <- classify_one(result = 0.20, rl = 0.30, uncertainty = 0.15)

  expect_true(robust$result_flag)
  expect_equal(robust$detection_event_class, "robust_reportable_detect")

  expect_true(estimated$result_flag)
  expect_equal(estimated$detection_event_class, "estimated_reportable_detect")

  expect_false(ambiguous$result_flag)
  expect_equal(ambiguous$detection_event_class, "threshold_ambiguous")
  expect_true(ambiguous$detection_review_flag)
})

test_that("one-sigma uncertainty is doubled and negative uncertainty returns NA", {
  expect_equal(normalize_uncertainty_to_two_sigma(0.15, "one_sigma"), 0.30)
  expect_true(is.na(normalize_uncertainty_to_two_sigma(-0.15, "two_sigma")))
})

test_that("source result_flag is rejected", {
  expect_error(
    classify_detection_events(tibble::tibble(result_value = 1, result_flag = TRUE)),
    "result_flag"
  )
})

test_that("classify_detection_events is exported by the package namespace", {
  expect_true("classify_detection_events" %in% getNamespaceExports("concert"))
})

test_that("combine_nonempty_columns trims, keeps first occurrence per row, and never splits on '; '", {
  df <- tibble::tibble(
    a = c(" x ", NA, "", "  ", "a; b", "f", "1"),
    b = c("x", "y", NA, " ", "c", "f", 1),
    c = c("z", "y", "q", NA, "a", "f", "1")
  )
  expect_identical(
    combine_nonempty_columns(df, c("a", "b", "c")),
    c("x; z", "y", "q", NA, "a; b; c; a", "f", "1")
  )
  expect_identical(combine_nonempty_columns(df, character(0)), rep(NA_character_, 7))
  expect_identical(combine_nonempty_columns(df, "a")[1:4], c("x", NA, NA, NA))
  expect_identical(combine_nonempty_columns(df[0, ], c("a", "b")), character(0))
})

test_that("combine_nonempty_columns takes factors, Dates and numerics as element-wise text", {
  df <- tibble::tibble(
    f = factor(c("lvl", NA)),
    d = as.Date(c("2020-01-02", "2020-01-02")),
    n = c(1.5, 1e-20),
    n2 = c(1.5, 1)
  )
  expect_identical(combine_nonempty_columns(df, c("f", "d")), c("lvl; 2020-01-02", "2020-01-02"))
  expect_identical(combine_nonempty_columns(df, c("n", "n2")), c("1.5", "1e-20; 1"))
})

test_that("combine_tagged_values skips missing columns, returns NA for NA or out-of-range row ids, and expands repeats", {
  df <- tibble::tibble(q1 = c("A", NA, "B"), q2 = c("A", "C", NA))
  expect_identical(
    combine_tagged_values(df, c("q1", "q2", "missing"), c(1, 2, NA, 0, 4, 3, 3)),
    c("A", "C", NA, NA, NA, "B", "B")
  )
  expect_identical(combine_tagged_values(df, c("nope", "q2"), 2), "C")
  expect_identical(combine_tagged_values(df, c("q1", "q2"), c(1, 2.7, 3.2)), c("A", "C", NA))
  expect_identical(combine_tagged_values(df, c("nope"), c(1, 2)), c(NA_character_, NA_character_))
  expect_identical(combine_tagged_values(df, character(0), 1:3), rep(NA_character_, 3))
  expect_identical(combine_tagged_values(df, c("q1", "q2"), integer(0)), character(0))
})

test_that("combine_nonempty_columns on 40k rows x 3 columns runs well under the old loop time", {
  skip_on_cran()
  # Old per-row loop: about 6 s on this machine for this input. New: about 0.04 s.
  # Ceiling leaves room for slow CI and is still far below the old time.
  n <- 40000L
  df <- tibble::tibble(
    a = rep(c(NA, " x ", "y; z", "x"), length.out = n),
    b = rep(c("x", "", "w"), length.out = n),
    c = rep(c("q", "x", NA), length.out = n)
  )
  elapsed <- system.time(combine_nonempty_columns(df, c("a", "b", "c")))[["elapsed"]]
  expect_lt(elapsed, 2)
})

test_that("combine_reason_flags joins TRUE reasons per row in flag order and ignores NA and non-logical flags", {
  flags <- list(a = c(TRUE, NA, FALSE, TRUE), b = c(FALSE, TRUE, FALSE, TRUE), c = c(1, 1, 0, 0))
  expect_identical(combine_reason_flags(flags), c("a", "b", NA, "a; b"))
  expect_identical(combine_reason_flags(list()), character(0))
})

test_that("per-row dates, repeated reason names and nonlogical flags keep their meanings", {
  x <- as.POSIXct(c("2025-01-02 00:00:00", "2025-01-02 19:10:00"), tz = "UTC")
  df <- tibble::tibble(date = x, note = "time")
  expect_identical(
    combine_nonempty_columns(df, names(df)),
    c("2025-01-02; time", "2025-01-02 19:10:00; time")
  )
  flags <- stats::setNames(
    list(c(TRUE, NA), c(TRUE, FALSE), c(1L, 1L), c(NA, TRUE)),
    c("a", "a", "b", "c")
  )
  expect_identical(combine_reason_flags(flags), c("a; a", "c"))
})

test_that("a missing qualifier alongside a timestamp keeps source-cell formatting", {
  df <- data.frame(date = as.POSIXct(c("2025-01-02 00:00:00", "2025-01-02 19:10:00"), tz = "UTC"))
  expect_identical(
    combine_tagged_values(df, c("date", "missing"), c(2L, 1L)),
    c("2025-01-02 19:10:00", "2025-01-02")
  )
})
