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
