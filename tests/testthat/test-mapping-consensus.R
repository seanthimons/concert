test_that("mapping keeps the last matching key and its WQX evidence in input order", {
  df <- tibble::tibble(name = c("a", "b", "c"))
  keys <- tibble::tibble(
    row_idx = c(2L, 1L, 2L, 2L, 3L),
    column_name = "name",
    tag_type = "Name",
    dedup_key = c("a", "a", "b", "absent", "absent")
  )
  lookup <- tibble::tibble(
    searchValue = c("a", "b"),
    dtxsid = c("DTXSID1", NA),
    preferredName = c("Alpha", "Beta"),
    searchName = searchValue,
    rank = c(1L, 0L),
    source_tier = c("exact", "wqx_fuzzy"),
    wqx_match_distance = c(NA, 0.1),
    wqx_name = c(NA, "Beta")
  )
  result <- map_results_to_rows(df, keys, lookup)
  expect_identical(result$name, df$name)
  expect_identical(result$dtxsid, c("DTXSID1", NA, NA))
  expect_identical(result$preferredName, c("Alpha", "Beta", NA))
  expect_identical(result$wqx_match_distance, c(NA, 0.1, NA))
  expect_identical(result$wqx_name, c(NA, "Beta", NA))
})

test_that("mapping projects WQX fields without a per-hit slowdown on large batches", {
  skip_on_cran()
  n <- 50000L
  df <- tibble::tibble(name = rep(c("a", "b"), n / 2))
  keys <- tibble::tibble(row_idx = seq_len(n), column_name = "name", dedup_key = df$name)
  lookup <- tibble::tibble(
    searchValue = c("a", "b"),
    dtxsid = NA_character_,
    preferredName = c("Alpha", "Beta"),
    searchName = searchValue,
    rank = 0L,
    source_tier = "wqx_exact",
    wqx_name = preferredName,
    wqx_input_name = searchValue,
    wqx_match_tier = "exact",
    wqx_match_distance = 0,
    wqx_cas_status = "not_found"
  )
  elapsed <- system.time(result <- map_results_to_rows(df, keys, lookup))[["elapsed"]]
  expect_identical(result$wqx_name, rep(c("Alpha", "Beta"), n / 2))
  expect_lt(elapsed, 2)
})
