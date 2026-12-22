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
