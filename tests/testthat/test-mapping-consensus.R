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

test_that("each WQX name can agree with any ID-backed name on its own row", {
  df <- tibble::tibble(
    dtxsid_a = c("D1", "D1", NA, "D1", "D1", NA),
    preferredName_a = c("Alpha", "Alpha", NA, NA, "Beta", NA),
    dtxsid_b = c("D1", "D1", NA, NA, NA, NA),
    preferredName_b = c("Beta", "Beta", NA, NA, NA, NA),
    dtxsid_c = NA_character_,
    preferredName_c = c("Be-ta", "Alpha", "First", "Gamma", "Alpha", "  "),
    source_tier_c = c(rep("wqx_alias", 5), NA),
    dtxsid_d = NA_character_,
    preferredName_d = c("ALPHA", "Gamma", "Second", NA, "Beta", NA),
    source_tier_d = "wqx_fuzzy"
  )
  result <- classify_consensus(df, find_dtxsid_cols(df))
  expect_identical(result$consensus_status, c("agree_caveat", "disagree", "wqx", "single", "disagree", "wqx"))
  expect_identical(result$consensus_source, c("consensus", NA, "c", "a", NA, "d"))
  expect_identical(result$consensus_name, c(NA, NA, "First", NA, NA, NA))
  expect_identical(result$consensus_dtxsid, c("D1", NA, NA, "D1", NA, NA))
  expect_identical(result$qc_tier, c(3L, 5L, 4L, 4L, 5L, 4L))
})

test_that("consensus handles empty inputs and rows without any ID columns", {
  empty <- classify_consensus(data.frame(), character())
  expect_identical(empty$consensus_status, character())
  expect_identical(empty$qc_tier, integer())
  missing <- classify_consensus(data.frame(label = "unknown"), character())
  expect_identical(missing$consensus_status, "error")
  expect_identical(missing$qc_tier, 2L)
})

test_that("large batches retain row-local QC tiers and WQX conflicts within budget", {
  skip_on_cran()
  n <- 12000L
  df <- tibble::tibble(
    dtxsid_name = rep(c("D1", NA, NA), n / 3),
    preferredName_name = rep(c("Alpha", "Beta", "Alpha"), n / 3),
    source_tier_name = rep(c("exact", "wqx_exact", "wqx_alias"), n / 3),
    dtxsid_cas = "D1",
    preferredName_cas = "Alpha",
    dtxsid_extra = NA_character_,
    lookup_evidence_columns = rep(
      c("dtxsid_name;dtxsid_cas", "dtxsid_name;dtxsid_cas;dtxsid_extra", "dtxsid_name;dtxsid_cas"),
      n / 3
    )
  )
  elapsed <- system.time(result <- classify_consensus(df, find_dtxsid_cols(df)))[["elapsed"]]
  expect_identical(result$consensus_status, rep(c("agree", "disagree", "single"), n / 3))
  expect_identical(result$qc_tier, rep(c(1L, 4L, 2L), n / 3))
  expect_lt(elapsed, 2)
})
