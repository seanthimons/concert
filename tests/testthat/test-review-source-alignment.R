test_that("review fields prefer named sources, then matching IDs, then legacy field order", {
  df <- tibble::tibble(
    consensus_source = c("CAS", "Name", "dtxsid", "consensus", "manual_entry", "CAS", "missing", "", NA, "CAS"),
    consensus_dtxsid = c("A", "B", "B", "B", "B", "A", "A", NA, "A", "A"),
    dtxsid = "A",
    dtxsid_CAS = c(rep("B", 8), "A", "B"),
    preferredName_CAS = c("CAS", "CAS", "CAS", "CAS", "CAS", NA, "CAS", "CAS", "CAS", ""),
    preferredName = c(rep("Name", 7), NA, "Name", "Name")
  )
  expect_identical(
    pick_source_aligned_values(df, "preferredName"),
    c("CAS", "Name", "Name", "CAS", "CAS", "Name", "Name", "CAS", "Name", "")
  )
  expect_identical(pick_source_aligned_values(df[0, ], "preferredName"), character())
  expect_identical(pick_source_aligned_values(df, "absent"), rep(NA_character_, nrow(df)))
})

test_that("registered lookup columns and first nonmissing values control ties", {
  df <- data.frame(
    consensus_dtxsid = c("A", "B", "C", "D", "E"),
    dtxsid_source = c("A", "B", "C", "D", "E"),
    dtxsid_x = c("A", "B", "C", NA, NA),
    dtxsid_y = c("A", "B", "C", NA, NA),
    lookup_evidence_columns = "dtxsid_y;dtxsid_x",
    wqx_confidence_source = c(0, 0, 0, 0.85, NA),
    wqx_confidence_x = c(0.5, 0.6, NaN, NA, NA),
    wqx_confidence_y = c(0.8, NA, NA, NA, NA)
  )
  expect_identical(pick_source_aligned_values(df, "wqx_confidence"), c("0.8", "0.6", "0", "0.85", NA_character_))
  legacy <- tibble::tibble(source_tier_B = factor(c("cas", NA, NA)), source_tier_A = c("exact", "wqx_alias", NA))
  expect_identical(pick_source_aligned_values(legacy, "source_tier"), c("cas", "wqx_alias", NA_character_))
})
