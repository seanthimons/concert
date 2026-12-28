tie_tags <- list(ingredient = "Name", registry = "CASRN")
tie_cols <- c("dtxsid_ingredient", "dtxsid_registry")

# Three capitalization variants of one shared synonym and a petroleum synonym.
stratum_ties <- function() {
  data.frame(
    original_row_id = c(1600L, 9977L, 14253L, 23153L),
    ingredient = c(
      "Nonylphenol Ethoxylate",
      "Nonylphenol ethoxylate",
      "NONYLPHENOL ETHOXYLATE",
      "Petroleum Distillate"
    ),
    registry = c(rep("9016-45-9", 3), "6742-47-8"),
    dtxsid_ingredient = NA_character_,
    tied_dtxsids_ingredient = c(rep("DTXSID60872588; DTXSID7049714", 3), "DTXSID30105875; DTXSID3028219"),
    preferredName_ingredient = c(
      rep("Phosphate sodium salt; Branched phosphates", 3),
      "Petroleum fraction; Heavy paraffinic"
    ),
    rank_ingredient = 10L,
    source_tier_ingredient = "exact_tied",
    dtxsid_registry = c(rep("DTXSID1027718", 3), "DTXSID5051236"),
    preferredName_registry = c(rep("Nonylphenoxypolyethoxyethanol", 3), "Petroleum distillate hydrotreated light"),
    source_tier_registry = "cas",
    consensus_status = "disagree",
    consensus_dtxsid = NA_character_
  )
}

test_that("separately stored tied identities contribute aliases and aligned labels to similarity", {
  rows <- stratum_ties()
  cache <- data.frame(dtxsid = "DTXSID7049714", synonyms = "Nonylphenol ethoxylate")
  rows$preferredName_ingredient[4] <- "Kerosine; Petroleum Distillate"
  expect_equal(compute_similarity_scores(rows, cache, tie_cols, tie_tags)$similarity_score, rep(1, 4))
})

test_that("an absent runner-up or an unscored competitor cannot supply an automatic margin", {
  df <- data.frame(
    ingredient = "Benzene",
    consensus_status = "disagree",
    dtxsid_a = "DTXSID1",
    preferredName_a = "Benzene",
    dtxsid_b = c(NA, "DTXSID2", "DTXSID2", "DTXSID1", "DTXSID1"),
    preferredName_b = c(NA, NA, "Water", "Benzene", "Benzene"),
    dtxsid_c = c(NA, NA, "DTXSID3", NA, "DTXSID3"),
    preferredName_c = c(NA, NA, NA, NA, "Water")
  )
  result <- classify_auto_resolve(df, NULL, find_dtxsid_cols(df), list(ingredient = "Name"))
  expect_equal(result$consensus_status, c(rep("disagree", 4), "auto_resolved"))
  expect_true(all(is.na(result$.suggested_column[1:4])))
  expect_equal(result$consensus_dtxsid[5], "DTXSID1")
})

test_that("a CAS outside the exact name tie remains unresolved even with an exact synonym", {
  rows <- stratum_ties()
  cache <- data.frame(dtxsid = "DTXSID1027718", synonyms = "NONYLPHENOL ETHOXYLATE")
  for (cols in list(tie_cols, rev(tie_cols))) {
    result <- classify_auto_resolve(rows, cache, cols, tie_tags)
    expect_equal(result$consensus_status, rep("disagree", 4))
    expect_match(result$.resolution_reason, "^held: .*CAS", all = TRUE)
    expect_true(all(is.na(result$.suggested_column)))
    expect_identical(result$tied_dtxsids_ingredient, rows$tied_dtxsids_ingredient)
    expect_identical(result$dtxsid_registry, rows$dtxsid_registry)
  }

  rows$dtxsid_registry[1] <- "DTXSID7049714"
  control <- classify_auto_resolve(classify_consensus(rows, tie_cols), cache, tie_cols, tie_tags)
  expect_equal(control$consensus_status[1], "agree")
  expect_equal(control$consensus_dtxsid[1], "DTXSID7049714")
})
