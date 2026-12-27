test_that("CAS rescue fills missing evidence without losing previous extractions or retagging them (#221)", {
  tags <- list(name = "Name", cas_extract_name = "CASRN")
  source <- data.frame(name = c("", "Test 67-64-1"), cas_extract_name = c("67-56-1", NA))
  out <- run_cleaning_pipeline(source, tags)
  expect_identical(out$cleaned_data$original_row_id, 1:2)
  expect_identical(out$cleaned_data$cas_extract_name, c("67-56-1", "67-64-1"))
  expect_identical(out$cleaned_data$multi_cas_count, c(1L, 1L))
  expect_length(out$new_tags, 0L)
  again <- run_cleaning_pipeline(out$cleaned_data, tags)$cleaned_data
  expect_identical(again$cas_extract_name, out$cleaned_data$cas_extract_name)
  expect_identical(again$multi_cas_count, c(1L, 1L))
})

test_that("model numbers never supply CAS evidence or hide a separate embedded CAS (#221)", {
  source <- c("67-56-1", "NFIDB:Model 2-2822", "NFIDB:Model 67-56-1 (67-64-1)", "Model 2-2822 (67-56-1)")
  expected <- c("67-56-1", NA, "67-64-1", "67-56-1")
  tags <- list(name = "Name")
  for (idx in list(1L, 2L, 1:4, rep(4:1, 3))) {
    first <- run_cleaning_pipeline(data.frame(name = source[idx]), tags)
    again <- run_cleaning_pipeline(first$cleaned_data, c(tags, first$new_tags))
    for (out in list(first, again)) {
      clean <- out$cleaned_data
      expect_identical(clean$original_row_id, seq_along(idx))
      expect_identical(clean$name, c("", "NFIDB:Model 2-2822", "NFIDB:Model 67-56-1", "Model 2-2822")[idx])
      expect_identical(clean$multi_cas_count, as.integer(!is.na(expected[idx])))
      if (all(is.na(expected[idx]))) {
        expect_false("cas_extract_name" %in% names(clean))
      } else {
        expect_identical(clean$cas_extract_name, expected[idx])
      }
    }
  }
})
