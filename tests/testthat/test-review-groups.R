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
    ct_chemical_search_equal_bulk = bulk_no_hits,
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

test_that("grouped rejections survive harmonization and stale keys block completion", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "sample.csv")
  writeLines(
    c(
      "chemical,id,site,sampled",
      "Aliaslabel,1,A,2020-01-01",
      "Aliaslabel,2,A,2020-01-01",
      "Aliaslabel,3,B,2020-01-01"
    ),
    input
  )
  file <- file.path(dir, "decisions.R")
  settings <- c(
    sprintf("input_path <- %s", deparse(input)),
    'tag_map <- list(chemical="Name", sampled="StudyDate")',
    "header_row <- 1L",
    "harmonize <- TRUE",
    'format <- "csv"'
  )
  writeLines(settings, file)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID3041790", preferredName = "Citronellal", rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    .package = "ComptoxR"
  )
  run <- function() curate_iterate(file, group_review = TRUE, verbose = FALSE)
  expect_true(run()$done)
  groups <- utils::read.csv(file.path(dir, "similarity_groups.csv"))
  reject <- function(key) {
    writeLines(
      c(settings, sprintf('row_flags <- data.frame(name="Aliaslabel", review_group="%s", flag="BAD")', key)),
      file
    )
    run()
  }
  result <- reject(groups$review_group[1])
  expect_identical(result$state$resolution_state$row_flag, c("BAD", "BAD", NA_character_))
  expect_equal(result$state$review_reconciliation$row_index, 1:2)
  expect_length(result$state$unmatched_decisions, 0)
  expect_true(result$done)
  stale <- reject("stale")
  expect_false(stale$done)
  expect_false(stale$state$completion$review_complete)
  expect_false(file.exists(file.path(dir, "mapping.csv")))
  expect_false(curate_iterate(file, group_review = TRUE, check_lock = TRUE)$done)
})

test_that("grouped flags keep their scope across batch boundaries, duplicates and reordered inputs", {
  dir <- withr::local_tempdir()
  file <- file.path(dir, "decisions.R")
  input <- file.path(dir, "input.csv")
  sites <- c(sprintf("site%03d", seq_len(520)), "site256", "site257")
  write_input <- function(values) writeLines(c("chemical,site", paste0("Unmatchedname,", values)), input)
  write_input(sites)
  writeLines(
    c(sprintf("input_path <- %s", deparse(input)), 'tag_map <- list(chemical = "Name")', "header_row <- 1L"),
    file
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  run <- function() curate_iterate(file, group_review = TRUE, verbose = FALSE)
  keys <- run()$pending$review_group
  expect_length(unique(keys), 520L)
  expect_identical(keys[521:522], keys[256:257])
  write_input(rev(sites))
  cat(
    sprintf(
      '\nrow_flags <- data.frame(name="Unmatchedname", review_group="%s", flag="BAD", reason="wrong site")\n',
      keys[257]
    ),
    file = file,
    append = TRUE
  )
  replay <- run()
  expect_identical(which(replay$state$resolution_state$row_flag == "BAD"), which(rev(sites) == "site257"))
  expect_identical(replay$pending$review_group, rev(keys)[rev(sites) != "site257"])
})
