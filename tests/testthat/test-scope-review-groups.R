test_that("a new scope hold changes only its own review group", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "input.csv")
  decisions <- file.path(dir, "decisions.R")
  writeLines(
    c(sprintf("input_path <- %s", deparse(input)), 'tag_map <- list(chemical="Name")', "header_row <- 1L"),
    decisions
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  run <- function(name) {
    writeLines(c("chemical,id", "Unmatchedname,1", paste0(name, ",2")), input)
    curate_iterate(decisions, group_review = TRUE, verbose = FALSE)$pending
  }
  old <- run("Othername")
  new <- run("Tungsten (insoluble compounds)")
  expect_identical(new$pending_type, c("no_match", "identity_scope"))
  expect_identical(old$review_group[1], new$review_group[1])
  expect_false(identical(old$review_group[2], new$review_group[2]))
})
