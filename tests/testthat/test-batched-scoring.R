test_that("repeated IDs retain source-specific ranks, missing scores and pinned decisions across score batches", {
  skip_on_cran()
  n <- 8000L
  data <- data.frame(
    chemical = rep(c("ABCD", "Water", NA, "   "), n / 4),
    consensus_status = "disagree",
    consensus_dtxsid = NA_character_,
    consensus_source = NA_character_,
    dtxsid = "DTXSID1",
    preferredName = "ABCE",
    rank = 3L,
    dtxsid_other = "DTXSID2",
    preferredName_other = "XYZ",
    .pinned = seq_len(n) < n - 3L
  )
  cache <- data.frame(dtxsid = "DTXSID1", synonyms = "Water|Aqua|| ")
  cols <- c("dtxsid", "dtxsid_other")
  tags <- list(chemical = "Name")
  elapsed <- system.time(scored <- compute_similarity_scores(data, cache, cols, tags))[["elapsed"]]
  expect_lt(elapsed, 3)
  # Three of four letters match in order, followed by the 0.05 rank bonus.
  expect_equal(scored$similarity_score, rep(c(5 / 6 + 0.05, 1, NA, NA), n / 4))
  classified <- classify_auto_resolve(scored, cache, cols, tags)
  expect_equal(which(classified$consensus_status == "auto_resolved"), n - 2L)
  expect_identical(classified$.suggested_column[n - 2L], "dtxsid")
})

test_that("repeated tokens cannot push a suggestion across the half-overlap threshold", {
  data <- data.frame(
    chemical = c("silica silica", "silica silica total", NA, "silica"),
    consensus_status = "disagree",
    consensus_dtxsid = NA_character_,
    consensus_source = NA_character_,
    dtxsid_chemical = "DTXSID1",
    preferredName_chemical = "Silica gel",
    dtxsid_other = "DTXSID2",
    preferredName_other = "Sodium chloride"
  )
  scored <- classify_auto_resolve(
    data,
    NULL,
    c("dtxsid_chemical", "dtxsid_other"),
    list(chemical = "Name"),
    auto_threshold = 1,
    suggest_threshold = 0.5
  )
  expect_identical(scored$consensus_status, c("suggested", "disagree", "disagree", "suggested"))
  expect_match(scored$.resolution_reason[2], "similarity=0.33")
})
