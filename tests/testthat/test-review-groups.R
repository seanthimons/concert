test_that("review groups preserve source scope and apply a decision only to equivalent records", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "sample.csv")
  writeLines(c("chemical,id,datagroup_id", "Unmatchedname,1,A", "Unmatchedname,2,A", "Unmatchedname,3,B"), input)
  file <- file.path(dir, "decisions.R")
  writeLines(
    c(sprintf("input_path <- %s", deparse(input)), 'tag_map <- list(chemical="Name")', "header_row <- 1L"),
    file
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(...) tibble::tibble(),
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  run <- function() curate_iterate(file, group_review = TRUE, verbose = FALSE)
  first <- run()
  groups <- utils::read.csv(file.path(dir, "review_groups.csv"))
  expect_equal(groups$n_rows, c(2, 1))
  expect_identical(groups$source_rows[1], "1; 2")
  expect_equal(nrow(first$pending), 3)
  expect_true(any(grepl("<details>", readLines(file.path(dir, "review_groups.html")), fixed = TRUE)))
  cat(
    sprintf(
      '\nrow_flags <- data.frame(name="Unmatchedname", review_group="%s", flag="FOLLOW-UP", reason="Later")\n',
      groups$review_group[1]
    ),
    file = file,
    append = TRUE
  )
  second <- run()
  expect_identical(second$pending$row_index, 3L)
  expect_identical(second$state$resolution_state$row_flag, c("FOLLOW-UP", "FOLLOW-UP", NA_character_))
  expect_true(any(grepl(groups$review_group[1], readLines(file.path(dir, "replay.R")), fixed = TRUE)))
  replay <- function(key) {
    curate_headless(
      input,
      tag_map = list(chemical = "Name"),
      header_row = 1L,
      write_files = FALSE,
      postprocess_candidates = TRUE,
      verbose = FALSE,
      row_flags = data.frame(name = "Unmatchedname", review_group = key, flag = "FOLLOW-UP", reason = "Later")
    )
  }
  expect_identical(replay(groups$review_group[1])$data$row_flag, second$state$resolution_state$row_flag)
  expect_error(replay(""), "Missing review_group")
  writeLines(c("chemical,id,datagroup_id", "Unmatchedname,1,C", "Unmatchedname,2,C", "Unmatchedname,3,B"), input)
  expect_true(all(is.na(replay(groups$review_group[1])$data$row_flag)))
})
