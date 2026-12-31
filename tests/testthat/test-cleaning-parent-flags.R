test_that("qualifier warnings stay with their own rows after names converge", {
  for (name in c("u234", "nitrate + nitrite")) {
    for (qualified_first in c(FALSE, TRUE)) {
      qualified <- rep(c(qualified_first, !qualified_first), 3L)
      df <- tibble::tibble(name = ifelse(qualified, paste(name, "(total)"), name))
      result <- run_cleaning_pipeline(df, list(name = "Name"))
      expect_identical(grepl("measurement qualifier", result$cleaned_data$cleaning_flag), qualified)
      expect_identical(
        result$cleaned_data,
        run_cleaning_pipeline(df, list(name = "Name"), use_dedup = FALSE)$cleaned_data
      )
    }
  }
})

test_that("bulk audit expansion preserves step order and every parent ID", {
  df <- tibble::tibble(name = rep(c(" u234 ", " C12 fatty alcohol ", " u234 "), 1000L))
  lookup <- tibble::tibble(symbol = "U", mass = "234", element_name = "Uranium", canonical = "Uranium-234")
  result <- run_cleaning_pipeline(df, list(name = "Name"), list(isotope_lookup = lookup))
  isotope_ids <- which(df$name == " u234 ")
  expect_identical(result$cleaned_data$name, rep(c("Uranium-234", "C12 fatty alcohol", "Uranium-234"), 1000L))
  expect_identical(result$audit_trail$row_id, c(isotope_ids, which(df$name != " u234 "), isotope_ids))
  expect_identical(
    result$audit_trail$step,
    rep(c("trim_whitespace_punctuation", "expand_isotope_shortcodes"), c(3000, 2000))
  )
})
