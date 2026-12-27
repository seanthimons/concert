test_that("re-cleaning a model number beside a CAS-only row preserves both identities (#221)", {
  source <- tibble::tibble(name = c("67-56-1", "NFIDB:Model 2-2822"))
  tags <- list(name = "Name")
  first <- run_cleaning_pipeline(source, tags)
  second <- run_cleaning_pipeline(first$cleaned_data, c(tags, first$new_tags))

  expect_identical(first$new_tags$cas_extract_name, "CASRN")
  expect_identical(first$cleaned_data$cas_extract_name, c("67-56-1", NA_character_))
  expect_identical(second$cleaned_data$original_row_id, 1:2)
  expect_identical(second$cleaned_data$name, c("", "NFIDB:Model 2-2822"))
  expect_identical(second$cleaned_data$cas_extract_name, first$cleaned_data$cas_extract_name)
  expect_identical(second$cleaned_data$multi_cas_count, c(1L, 0L))
})

test_that("replaying source data keeps duplicate rows, their CAS evidence and audit in order", {
  source <- tibble::tibble(name = rep(c("  acetone (67-64-1)", "67-56-1", "Water", "Ethanol [64-17-5]"), 3L))
  tags <- list(name = "Name")
  first <- run_cleaning_pipeline(source, tags)

  expect_identical(first$cleaned_data$original_row_id, 1:12)
  expect_identical(first$cleaned_data$name, rep(c("acetone", "", "Water", "Ethanol"), 3L))
  expect_identical(first$cleaned_data$cas_extract_name, rep(c("67-64-1", "67-56-1", NA_character_, "64-17-5"), 3L))
  rescues <- subset(first$audit_trail, step == "rescue_cas")
  expect_identical(rescues$row_id, c(1L, 2L, 4L, 5L, 6L, 8L, 9L, 10L, 12L))
  expect_identical(run_cleaning_pipeline(source, tags), first)
})

test_that("measurement warnings retain the qualifier after CAS rescue and enclosure removal", {
  source <- tibble::tibble(name = c("Copper (total) (7440-50-8)", "Copper", "Nitrate (as N)"))
  result <- run_cleaning_pipeline(source, list(name = "Name"))

  expect_identical(result$cleaned_data$name, c("Copper", "Copper", "Nitrate"))
  expect_identical(result$cleaned_data$cas_extract_name, c("7440-50-8", NA_character_, NA_character_))
  expect_identical(
    result$cleaned_data$cleaning_flag,
    c(
      "WARNING: measurement qualifier [total]",
      NA_character_,
      "WARNING: measurement qualifier [as N]"
    )
  )
  copper <- subset(result$audit_trail, row_id == 1L)
  expect_identical(copper$step, c("rescue_cas", "flag_measurement_qualifier", "strip_terminal_enclosures"))
  expect_identical(copper$original_value, c("Copper (total) (7440-50-8)", "Copper (total)", "Copper (total)"))
})

test_that("cleaning twice preserves stereochemistry, locants, isotope labels and carbon chain lengths", {
  source <- tibble::tibble(
    name = c(
      "(R,S)-methadone (reference)",
      "2,4,6-trichlorophenol (88-06-2)",
      "C14-labelled C12-C16 alkyl alcohol",
      "C-14-2,4-D",
      "Glucose (13C6)"
    )
  )
  tags <- list(name = "Name")
  first <- run_cleaning_pipeline(source, tags)
  second <- run_cleaning_pipeline(first$cleaned_data, c(tags, first$new_tags))

  expect_identical(
    first$cleaned_data$name,
    c(
      "(R,S)-methadone",
      "2,4,6-trichlorophenol",
      "Carbon-14-labelled C12-C16 alkyl alcohol",
      "Carbon-14-2,4-D",
      "Glucose (13C6)"
    )
  )
  expect_identical(first$cleaned_data$cleaning_flag[1], "WARNING: chiral designation")
  expect_identical(first$cleaned_data$cas_extract_name, c(NA, "88-06-2", NA, NA, NA))
  expect_identical(second$cleaned_data$name, first$cleaned_data$name)
  expect_identical(second$cleaned_data$cas_extract_name, first$cleaned_data$cas_extract_name)
})

test_that("stage_clean carries source row IDs and derived CAS tags past a missing identifier", {
  state <- list(
    clean_data = tibble::tibble(
      name = c("Water", NA, "67-56-1", "Water", "acetone (67-64-1)"),
      result = c(8, 5, 9, 2, 3)
    ),
    tag_map = list(name = "Name", result = "Result"),
    reference_lists = list()
  )
  staged <- stage_clean(state)
  cleaned <- staged$cleaning_result$cleaned_data

  expect_identical(cleaned$original_row_id, c(1L, 3L, 4L, 5L))
  expect_identical(cleaned$result, c(8, 9, 2, 3))
  expect_identical(cleaned$cas_extract_name, c(NA, "67-56-1", NA, "67-64-1"))
  expect_identical(staged$cleaning_result$new_tags, list(cas_extract_name = "CASRN"))
  expect_identical(staged$merged_chemical_tags, list(name = "Name", cas_extract_name = "CASRN"))
  expect_identical(staged$merged_tags, list(name = "Name", result = "Result", cas_extract_name = "CASRN"))
})
