source("scripts/session-benchmark/pushdown.R")

testthat::test_that("an ordered SQL group map preserves filtered indices, tied candidates, NAs and first representatives", {
  db <- analytical_db()
  withr::defer(DBI::dbDisconnect(db, shutdown = TRUE))
  df <- tibble::tibble(
    chemical = c("A", "B", "A", "B", "A", "A", "a"),
    casrn = c(NA, "A", NA, "A", "NA", NA, NA),
    tied_dtxsids = c("A", "A", "A", "A", "A", "B", "A")
  )
  source <- c(23L, 4L, 22L, 20L, 25L, 32L, 99L)
  cols <- c("chemical", "casrn", "missing", "tied_dtxsids")
  baseline <- concert:::deduplicate_review_rows(df, source, cols)
  actual <- sql_review_groups(db, df, source, cols)
  testthat::expect_identical(actual, baseline)
  testthat::expect_identical(actual$rep_indices, c(23L, 4L, 25L, 32L, 99L))
  testthat::expect_identical(
    sql_review_groups(db, df[0, ], integer(), cols),
    concert:::deduplicate_review_rows(df[0, ], integer(), cols)
  )
})

testthat::test_that("CAS projection uses the existing normalizer and returns every parent audit in order", {
  db <- analytical_db()
  withr::defer(DBI::dbDisconnect(db, shutdown = TRUE))
  df <- tibble::tibble(
    original_row_id = 3L * seq_len(90),
    key = sprintf("%06d", 1:90),
    casrn = rep(c(NA, "67641", "0103-02-06", "67-64-1", "67-64-1;71-43-2", "N/A"), 15)
  )
  actual <- sql_cas_projection(db, df)
  expected <- release_cas(df)
  testthat::expect_gt(nrow(expected$audit_trail), 0)
  testthat::expect_identical(actual, expected)
  testthat::expect_identical(actual$cleaned_data$key, df$key)
})
