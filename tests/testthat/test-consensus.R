# ============================================================================
# Test Group 1: find_dtxsid_cols
# ============================================================================

test_that("find_dtxsid_cols detects dtxsid_ prefixed columns", {
  df <- data.frame(
    Chemical = c("Toluene"),
    CAS = c("108-88-3"),
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID7021360"),
    preferredName_Chemical = c("Toluene"),
    stringsAsFactors = FALSE
  )

  result <- find_dtxsid_cols(df)
  expect_equal(sort(result), c("dtxsid_CAS", "dtxsid_Chemical"))
})

test_that("find_dtxsid_cols returns empty for no dtxsid columns", {
  df <- data.frame(Chemical = c("Toluene"), stringsAsFactors = FALSE)
  result <- find_dtxsid_cols(df)
  expect_length(result, 0)
})

# ============================================================================
# Test Group 2: classify_consensus - status classification
# ============================================================================

test_that("classify_consensus: all columns agree -> agree status", {
  df <- data.frame(
    Chemical = c("Toluene"),
    CAS = c("108-88-3"),
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID7021360"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")

  result <- classify_consensus(df, dtxsid_cols)

  expect_equal(result$consensus_status[1], "agree")
  expect_equal(result$consensus_dtxsid[1], "DTXSID7021360")
  expect_equal(result$consensus_source[1], "consensus")
})

test_that("classify_consensus: some agree, some NA -> agree_caveat", {
  df <- data.frame(
    Chemical = c("Toluene"),
    CAS = c("108-88-3"),
    Formula = c("C7H8"),
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID7021360"),
    dtxsid_Formula = c(NA_character_),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS", "dtxsid_Formula")

  result <- classify_consensus(df, dtxsid_cols)

  expect_equal(result$consensus_status[1], "agree_caveat")
  expect_equal(result$consensus_dtxsid[1], "DTXSID7021360")
  expect_equal(result$consensus_source[1], "consensus")
})

test_that("classify_consensus: different DTXSIDs -> disagree", {
  df <- data.frame(
    Chemical = c("Toluene"),
    CAS = c("67-64-1"),
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID1020001"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")

  result <- classify_consensus(df, dtxsid_cols)

  expect_equal(result$consensus_status[1], "disagree")
  expect_true(is.na(result$consensus_dtxsid[1]))
  expect_true(is.na(result$consensus_source[1]))
})

test_that("classify_consensus: only one column has data -> single", {
  df <- data.frame(
    Chemical = c("Toluene"),
    CAS = c(NA),
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c(NA_character_),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")

  result <- classify_consensus(df, dtxsid_cols)

  expect_equal(result$consensus_status[1], "single")
  expect_equal(result$consensus_dtxsid[1], "DTXSID7021360")
  expect_equal(result$consensus_source[1], "Chemical")
})

test_that("classify_consensus: WQX evidence-only conflict with DTXSID-backed source -> disagree", {
  df <- data.frame(
    Chemical = c("benzo (a) anthracene"),
    CASRN = c("56-55-3"),
    dtxsid_Chemical = c(NA_character_),
    preferredName_Chemical = c("Benzo(a)anthracene-D12"),
    source_tier_Chemical = c("wqx_fuzzy"),
    dtxsid_CASRN = c("DTXSID001"),
    preferredName_CASRN = c("Benz[a]anthracene"),
    source_tier_CASRN = c("cas"),
    stringsAsFactors = FALSE,
    check.names = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CASRN")

  result <- classify_consensus(df, dtxsid_cols)

  expect_equal(result$consensus_status[1], "disagree")
  expect_true(is.na(result$consensus_dtxsid[1]))
  expect_true(is.na(result$consensus_source[1]))
})

test_that("classify_consensus: matching WQX evidence-only name does not force disagree", {
  df <- data.frame(
    Chemical = c("Toluene"),
    CASRN = c("108-88-3"),
    dtxsid_Chemical = c(NA_character_),
    preferredName_Chemical = c("Toluene"),
    source_tier_Chemical = c("wqx_exact"),
    dtxsid_CASRN = c("DTXSID7021360"),
    preferredName_CASRN = c("Toluene"),
    source_tier_CASRN = c("cas"),
    stringsAsFactors = FALSE,
    check.names = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CASRN")

  result <- classify_consensus(df, dtxsid_cols)

  expect_equal(result$consensus_status[1], "single")
  expect_equal(result$consensus_dtxsid[1], "DTXSID7021360")
  expect_equal(result$consensus_source[1], "CASRN")
})

test_that("classify_consensus: all columns NA -> error", {
  df <- data.frame(
    Chemical = c("Unknown"),
    CAS = c("invalid"),
    dtxsid_Chemical = c(NA_character_),
    dtxsid_CAS = c(NA_character_),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")

  result <- classify_consensus(df, dtxsid_cols)

  expect_equal(result$consensus_status[1], "error")
  expect_true(is.na(result$consensus_dtxsid[1]))
  expect_true(is.na(result$consensus_source[1]))
})

# ============================================================================
# Test Group 3: classify_consensus - mixed rows
# ============================================================================

test_that("classify_consensus: mixed rows classified independently", {
  df <- data.frame(
    Chemical = c("Toluene", "Ethanol", "Unknown", "Acetone"),
    CAS = c("108-88-3", "64-17-5", "invalid", NA),
    dtxsid_Chemical = c("DTXSID7021360", "DTXSID9020584", NA_character_, "DTXSID1020001"),
    dtxsid_CAS = c("DTXSID7021360", "DTXSID1020001", NA_character_, NA_character_),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")

  result <- classify_consensus(df, dtxsid_cols)

  expect_equal(result$consensus_status[1], "agree") # Both same DTXSID
  expect_equal(result$consensus_status[2], "disagree") # Different DTXSIDs
  expect_equal(result$consensus_status[3], "error") # Both NA
  expect_equal(result$consensus_status[4], "single") # Only Chemical has data
})

# ============================================================================
# Test Group 4: compute_qc_tier
# ============================================================================

test_that("compute_qc_tier: agree gets tier 1", {
  result <- compute_qc_tier("agree", n_matched = 3, n_total = 3)
  expect_equal(result, 1L)
})

test_that("compute_qc_tier: agree_caveat tier scales with missing", {
  # 2 of 3 matched -> tier 2

  result1 <- compute_qc_tier("agree_caveat", n_matched = 2, n_total = 3)
  expect_equal(result1, 2L)

  # 2 of 4 matched -> tier 3
  result2 <- compute_qc_tier("agree_caveat", n_matched = 2, n_total = 4)
  expect_equal(result2, 3L)
})

test_that("compute_qc_tier: disagree is worse than agree_caveat", {
  tier_caveat <- compute_qc_tier("agree_caveat", n_matched = 2, n_total = 3)
  tier_disagree <- compute_qc_tier("disagree", n_matched = 0, n_total = 3)

  expect_true(tier_disagree > tier_caveat)
})

test_that("compute_qc_tier: error is worst tier", {
  tier_disagree <- compute_qc_tier("disagree", n_matched = 0, n_total = 3)
  tier_error <- compute_qc_tier("error", n_matched = 0, n_total = 3)

  expect_true(tier_error > tier_disagree)
})

test_that("compute_qc_tier: tier ordering correct for all statuses", {
  n_total <- 3
  tier_agree <- compute_qc_tier("agree", 3, n_total)
  tier_caveat <- compute_qc_tier("agree_caveat", 2, n_total)
  tier_single <- compute_qc_tier("single", 1, n_total)
  tier_disagree <- compute_qc_tier("disagree", 0, n_total)
  tier_error <- compute_qc_tier("error", 0, n_total)

  expect_true(tier_agree < tier_caveat)
  expect_true(tier_caveat < tier_single)
  expect_true(tier_single < tier_disagree)
  expect_true(tier_disagree < tier_error)
})

# ============================================================================
# Test Group 5: classify_consensus - QC tier integration
# ============================================================================

test_that("classify_consensus assigns correct QC tiers", {
  df <- data.frame(
    Chemical = c("Toluene", "Ethanol", "Unknown"),
    CAS = c("108-88-3", NA, "invalid"),
    dtxsid_Chemical = c("DTXSID7021360", "DTXSID9020584", NA_character_),
    dtxsid_CAS = c("DTXSID7021360", NA_character_, NA_character_),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")

  result <- classify_consensus(df, dtxsid_cols)

  expect_true("qc_tier" %in% names(result))
  # agree -> tier 1, single -> tier K-1=1... for K=2: single=1, but let's check ordering
  expect_equal(result$qc_tier[1], 1L) # agree
  expect_true(result$qc_tier[3] > result$qc_tier[1]) # error > agree
})

# ============================================================================
# Test Group 6: classify_consensus - output columns present
# ============================================================================

test_that("classify_consensus adds all expected columns", {
  df <- data.frame(
    Chemical = c("Toluene"),
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID7021360"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")

  result <- classify_consensus(df, dtxsid_cols)

  expect_true("consensus_status" %in% names(result))
  expect_true("consensus_dtxsid" %in% names(result))
  expect_true("consensus_source" %in% names(result))
  expect_true("qc_tier" %in% names(result))
  # Original columns preserved
  expect_true("Chemical" %in% names(result))
  expect_true("dtxsid_Chemical" %in% names(result))
})

# ============================================================================
# Test Group 7: Edge cases
# ============================================================================

test_that("classify_consensus handles single dtxsid column gracefully", {
  df <- data.frame(
    Chemical = c("Toluene", "Unknown"),
    dtxsid_Chemical = c("DTXSID7021360", NA_character_),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical")

  # With only 1 column, all non-NA are "single", all NA are "error"
  result <- classify_consensus(df, dtxsid_cols)

  expect_equal(result$consensus_status[1], "single")
  expect_equal(result$consensus_status[2], "error")
})

test_that("classify_consensus works with 4 tagged columns", {
  df <- data.frame(
    dtxsid_A = c("DTXSID7021360"),
    dtxsid_B = c("DTXSID7021360"),
    dtxsid_C = c("DTXSID7021360"),
    dtxsid_D = c("DTXSID7021360"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_A", "dtxsid_B", "dtxsid_C", "dtxsid_D")

  result <- classify_consensus(df, dtxsid_cols)

  expect_equal(result$consensus_status[1], "agree")
  expect_equal(result$qc_tier[1], 1L)
})

# ============================================================================
# Test Group 8: init_resolution_state
# ============================================================================

test_that("init_resolution_state adds .pinned column", {
  df <- data.frame(Chemical = c("Toluene"), stringsAsFactors = FALSE)
  result <- init_resolution_state(df)

  expect_true(".pinned" %in% names(result))
  expect_false(result$.pinned[1])
})

test_that("init_resolution_state preserves existing .pinned", {
  df <- data.frame(Chemical = c("Toluene"), .pinned = TRUE, stringsAsFactors = FALSE)
  result <- init_resolution_state(df)

  expect_true(result$.pinned[1])
})

test_that("init_resolution_state adds public row_flag column", {
  df <- data.frame(Chemical = c("Toluene"), stringsAsFactors = FALSE)
  result <- init_resolution_state(df)

  expect_true("row_flag" %in% names(result))
  expect_true("row_flag_reason" %in% names(result))
  expect_false(".row_flag" %in% names(result))
  expect_true(is.na(result$row_flag[1]))
  expect_true(is.na(result$row_flag_reason[1]))
})

test_that("init_resolution_state preserves existing row_flag values and reasons", {
  df <- data.frame(
    Chemical = c("Toluene", "Ethanol"),
    row_flag = c("BAD", "VERIFIED"),
    row_flag_reason = c("No CASRN or name match", NA_character_),
    stringsAsFactors = FALSE
  )
  result <- init_resolution_state(df)

  expect_equal(result$row_flag, c("BAD", "VERIFIED"))
  expect_equal(result$row_flag_reason, c("No CASRN or name match", NA_character_))
})

test_that("set_row_flag validates, sets, clears, and preserves consensus status", {
  df <- data.frame(
    consensus_status = c("agree", "single", "error"),
    consensus_dtxsid = c("DTXSID1", "DTXSID2", NA_character_),
    .pinned = c(FALSE, TRUE, FALSE),
    .resolution_method = c(NA_character_, "manual", NA_character_),
    .resolution_reason = c(NA_character_, "existing", NA_character_),
    stringsAsFactors = FALSE
  )

  result <- set_row_flag(df, 1L, "bad")
  expect_equal(result$row_flag[1], "BAD")
  expect_equal(result$consensus_status, df$consensus_status)
  expect_equal(result$consensus_dtxsid, df$consensus_dtxsid)
  expect_equal(result$.pinned, df$.pinned)
  expect_equal(result$.resolution_method, df$.resolution_method)
  expect_equal(result$.resolution_reason, df$.resolution_reason)

  result <- set_row_flag(result, 2L, "FOLLOW-UP", reason = "needs lab confirmation")
  result <- set_row_flag(result, 3L, "VERIFIED")
  expect_equal(result$row_flag, c("BAD", "FOLLOW-UP", "VERIFIED"))
  expect_equal(result$row_flag_reason, c(NA_character_, "needs lab confirmation", NA_character_))

  result <- set_row_flag(result, 1L, "CLEAR")
  expect_true(is.na(result$row_flag[1]))
  expect_true(is.na(result$row_flag_reason[1]))
})

test_that("set_row_flags updates multiple rows and rejects invalid input", {
  df <- data.frame(consensus_status = rep("agree", 4), stringsAsFactors = FALSE)

  result <- set_row_flags(df, c(2L, 4L), "verified", reason = "audited duplicate group")
  expect_equal(result$row_flag, c(NA_character_, "VERIFIED", NA_character_, "VERIFIED"))
  expect_equal(
    result$row_flag_reason,
    c(NA_character_, "audited duplicate group", NA_character_, "audited duplicate group")
  )

  expect_error(set_row_flag(result, 1L, "MAYBE"), "Valid flags")
  expect_error(set_row_flags(result, 5L, "BAD"), "valid 1-based")
})

test_that("set_row_flags trims and clears row flag reasons", {
  df <- data.frame(
    consensus_status = rep("error", 2),
    row_flag_reason = c("old", "old"),
    stringsAsFactors = FALSE
  )

  result <- set_row_flags(df, 1:2, "BAD", reason = "  no DTXSID or WQX match  ")
  expect_equal(result$row_flag, c("BAD", "BAD"))
  expect_equal(result$row_flag_reason, rep("no DTXSID or WQX match", 2))

  cleared <- set_row_flag(result, 1L, "CLEAR", reason = "ignored")
  expect_true(is.na(cleared$row_flag[1]))
  expect_true(is.na(cleared$row_flag_reason[1]))

  blank_reason <- set_row_flag(result, 2L, "FOLLOW-UP", reason = " ")
  expect_equal(blank_reason$row_flag[2], "FOLLOW-UP")
  expect_true(is.na(blank_reason$row_flag_reason[2]))
})

# ============================================================================
# Test Group 9: get_resolution_options
# ============================================================================

test_that("get_resolution_options returns available columns for disagree row", {
  df <- data.frame(
    Chemical = c("Toluene"),
    CAS = c("67-64-1"),
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID1020001"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  options <- get_resolution_options(df, 1, dtxsid_cols)

  expect_type(options, "list")
  expect_length(options, 2)
  # New return format: each option is a list with dtxsid, preferredName, rank
  expect_equal(options[["dtxsid_Chemical"]]$dtxsid, "DTXSID7021360")
  expect_equal(options[["dtxsid_CAS"]]$dtxsid, "DTXSID1020001")
})

test_that("get_resolution_options returns empty for non-disagree row", {
  df <- data.frame(
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID7021360"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  options <- get_resolution_options(df, 1, dtxsid_cols)

  expect_length(options, 0)
})

test_that("get_resolution_options excludes NA columns", {
  df <- data.frame(
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID1020001"),
    dtxsid_Formula = c(NA_character_),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS", "dtxsid_Formula")
  df <- classify_consensus(df, dtxsid_cols)

  options <- get_resolution_options(df, 1, dtxsid_cols)

  expect_length(options, 2) # Formula excluded (NA)
  expect_null(options[["dtxsid_Formula"]])
  # Verify new return format
  expect_equal(options[["dtxsid_Chemical"]]$dtxsid, "DTXSID7021360")
  expect_equal(options[["dtxsid_CAS"]]$dtxsid, "DTXSID1020001")
})

test_that("get_resolution_options includes WQX evidence-only candidates for disagree rows", {
  df <- data.frame(
    Chemical = c("benzo (a) anthracene"),
    CASRN = c("56-55-3"),
    dtxsid_Chemical = c(NA_character_),
    preferredName_Chemical = c("Benzo(a)anthracene-D12"),
    source_tier_Chemical = c("wqx_fuzzy"),
    dtxsid_CASRN = c("DTXSID001"),
    preferredName_CASRN = c("Benz[a]anthracene"),
    source_tier_CASRN = c("cas"),
    stringsAsFactors = FALSE,
    check.names = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CASRN")
  df <- classify_consensus(df, dtxsid_cols)

  options <- get_resolution_options(df, 1, dtxsid_cols)

  expect_length(options, 2)
  expect_true(is.na(options[["dtxsid_Chemical"]]$dtxsid))
  expect_equal(options[["dtxsid_Chemical"]]$preferredName, "Benzo(a)anthracene-D12")
  expect_equal(options[["dtxsid_Chemical"]]$source_tier, "WQX Fuzzy")
  expect_true(options[["dtxsid_Chemical"]]$evidence_only)
  expect_equal(options[["dtxsid_CASRN"]]$dtxsid, "DTXSID001")
  expect_false(options[["dtxsid_CASRN"]]$evidence_only)
})

# ============================================================================
# Test Group 10: resolve_row
# ============================================================================

test_that("resolve_row fills consensus for disagree row", {
  df <- data.frame(
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID1020001"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  result <- resolve_row(df, 1, "dtxsid_Chemical", dtxsid_cols)

  expect_equal(result$consensus_dtxsid[1], "DTXSID7021360")
  expect_equal(result$consensus_source[1], "Chemical")
  expect_true(result$.pinned[1])
})

test_that("resolve_row accepts a WQX evidence-only candidate", {
  df <- data.frame(
    dtxsid_Chemical = NA_character_,
    preferredName_Chemical = "Benzo(a)anthracene-D12",
    source_tier_Chemical = "wqx_fuzzy",
    dtxsid_CASRN = "DTXSID001",
    preferredName_CASRN = "Benz[a]anthracene",
    source_tier_CASRN = "cas"
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CASRN")
  df <- classify_consensus(df, dtxsid_cols)

  result <- resolve_row(df, 1, "dtxsid_Chemical", dtxsid_cols)

  expect_equal(result$consensus_status, "wqx")
  expect_true(is.na(result$consensus_dtxsid))
  expect_equal(result$consensus_name, "Benzo(a)anthracene-D12")
  expect_equal(result$consensus_source, "Chemical")
  expect_true(result$.pinned)
})

test_that("resolve_row errors on non-disagree row", {
  df <- data.frame(
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID7021360"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  expect_error(resolve_row(df, 1, "dtxsid_Chemical", dtxsid_cols))
})

test_that("resolve_row errors on invalid column", {
  df <- data.frame(
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID1020001"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  expect_error(resolve_row(df, 1, "dtxsid_Formula", dtxsid_cols))
})

# ============================================================================
# Test Group 11: apply_priority_chain
# ============================================================================

test_that("apply_priority_chain resolves all non-pinned disagree rows", {
  df <- data.frame(
    dtxsid_Chemical = c("DTXSID7021360", "DTXSID9020584"),
    dtxsid_CAS = c("DTXSID1020001", "DTXSID1020002"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  priority <- c("dtxsid_CAS", "dtxsid_Chemical")
  result <- apply_priority_chain(df, priority, dtxsid_cols)

  # CAS preferred, so both rows get CAS value
  expect_equal(result$consensus_dtxsid[1], "DTXSID1020001")
  expect_equal(result$consensus_dtxsid[2], "DTXSID1020002")
  expect_equal(result$consensus_source[1], "CAS")
  expect_equal(result$consensus_source[2], "CAS")
})

test_that("apply_priority_chain skips pinned rows", {
  df <- data.frame(
    dtxsid_Chemical = c("DTXSID7021360", "DTXSID9020584"),
    dtxsid_CAS = c("DTXSID1020001", "DTXSID1020002"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  # Pin row 1 to Chemical
  df <- resolve_row(df, 1, "dtxsid_Chemical", dtxsid_cols)

  # Now apply priority chain preferring CAS
  priority <- c("dtxsid_CAS", "dtxsid_Chemical")
  result <- apply_priority_chain(df, priority, dtxsid_cols)

  # Row 1: pinned to Chemical, should NOT change
  expect_equal(result$consensus_dtxsid[1], "DTXSID7021360")
  expect_equal(result$consensus_source[1], "Chemical")
  expect_true(result$.pinned[1])

  # Row 2: not pinned, should get CAS
  expect_equal(result$consensus_dtxsid[2], "DTXSID1020002")
  expect_equal(result$consensus_source[2], "CAS")
})

test_that("apply_priority_chain with no disagree rows returns df unchanged", {
  df <- data.frame(
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID7021360"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  priority <- c("dtxsid_CAS", "dtxsid_Chemical")
  result <- apply_priority_chain(df, priority, dtxsid_cols)

  # agree row unchanged
  expect_equal(result$consensus_dtxsid[1], "DTXSID7021360")
  expect_equal(result$consensus_source[1], "consensus")
})

test_that("apply_priority_chain falls through to next priority column", {
  # Row where first priority column has NA
  df <- data.frame(
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c(NA_character_),
    dtxsid_Formula = c("DTXSID1020001"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS", "dtxsid_Formula")
  df <- classify_consensus(df, dtxsid_cols)

  # This row is disagree (Chemical and Formula differ)
  expect_equal(df$consensus_status[1], "disagree")

  # Priority: CAS first (but it's NA), then Chemical
  priority <- c("dtxsid_CAS", "dtxsid_Chemical", "dtxsid_Formula")
  result <- apply_priority_chain(df, priority, dtxsid_cols)

  # CAS is NA, falls to Chemical
  expect_equal(result$consensus_dtxsid[1], "DTXSID7021360")
  expect_equal(result$consensus_source[1], "Chemical")
})

test_that("re-applying priority chain with different order updates non-pinned rows", {
  df <- data.frame(
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID1020001"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  # First: prefer CAS
  result1 <- apply_priority_chain(df, c("dtxsid_CAS", "dtxsid_Chemical"), dtxsid_cols)
  expect_equal(result1$consensus_dtxsid[1], "DTXSID1020001")

  # Second: prefer Chemical (re-apply on original classified df)
  result2 <- apply_priority_chain(df, c("dtxsid_Chemical", "dtxsid_CAS"), dtxsid_cols)
  expect_equal(result2$consensus_dtxsid[1], "DTXSID7021360")
})

# ============================================================================
# Test Group 11.1: init_resolution_state - manual_entry column
# ============================================================================

test_that("init_resolution_state adds .manual_entry column", {
  df <- data.frame(Chemical = c("Toluene", "Ethanol"), stringsAsFactors = FALSE)
  result <- init_resolution_state(df)

  expect_true(".manual_entry" %in% names(result))
  expect_false(result$.manual_entry[1])
  expect_false(result$.manual_entry[2])
})

test_that("init_resolution_state preserves existing .manual_entry", {
  df <- data.frame(
    Chemical = c("Toluene"),
    .manual_entry = TRUE,
    stringsAsFactors = FALSE
  )
  result <- init_resolution_state(df)

  expect_true(result$.manual_entry[1])
})

# ============================================================================
# Test Group 12: merge_retry_results
# ============================================================================

test_that("merge_retry_results: basic merge updates selected rows only", {
  # Original state: 5 rows, rows 2 and 4 have error status
  original <- data.frame(
    Chemical = c("Toluene", "Unknown1", "Ethanol", "Unknown2", "Acetone"),
    consensus_status = c("agree", "error", "single", "error", "agree_caveat"),
    consensus_dtxsid = c("DTXSID7021360", NA, "DTXSID9020584", NA, "DTXSID1020001"),
    consensus_source = c("consensus", NA, "Chemical", NA, "consensus"),
    qc_tier = c(1L, 4L, 2L, 4L, 2L),
    dtxsid_Chemical = c("DTXSID7021360", NA, "DTXSID9020584", NA, "DTXSID1020001"),
    preferredName_Chemical = c("Toluene", NA, "Ethanol", NA, "Acetone"),
    .pinned = c(FALSE, FALSE, FALSE, FALSE, FALSE),
    stringsAsFactors = FALSE
  )

  # Retry results: 2 rows (for original rows 2 and 4)
  # Row 2: now resolved to "agree"
  # Row 4: still error
  retry <- data.frame(
    Chemical = c("Unknown1", "Unknown2"),
    consensus_status = c("agree", "error"),
    consensus_dtxsid = c("DTXSID1020002", NA),
    consensus_source = c("consensus", NA),
    qc_tier = c(1L, 4L),
    dtxsid_Chemical = c("DTXSID1020002", NA),
    preferredName_Chemical = c("Unknown1_resolved", NA),
    stringsAsFactors = FALSE
  )

  result <- merge_retry_results(original, retry, c(2, 4), tags_changed = FALSE)

  # Rows 1, 3, 5: unchanged
  expect_equal(result$consensus_status[1], "agree")
  expect_equal(result$consensus_dtxsid[1], "DTXSID7021360")
  expect_equal(result$consensus_status[3], "single")
  expect_equal(result$consensus_status[5], "agree_caveat")

  # Row 2: updated from error to agree
  expect_equal(result$consensus_status[2], "agree")
  expect_equal(result$consensus_dtxsid[2], "DTXSID1020002")
  expect_equal(result$dtxsid_Chemical[2], "DTXSID1020002")
  expect_equal(result$preferredName_Chemical[2], "Unknown1_resolved")

  # Row 4: still error, but should be marked unresolvable (error before and after)
  expect_equal(result$consensus_status[4], "unresolvable")
  expect_true(is.na(result$consensus_dtxsid[4]))
})

test_that("merge_retry_results: pin preservation", {
  # Original with row 2 pinned
  original <- data.frame(
    Chemical = c("Toluene", "Ethanol"),
    consensus_status = c("disagree", "disagree"),
    consensus_dtxsid = c(NA, "DTXSID9020584"),
    consensus_source = c(NA, "Chemical"),
    qc_tier = c(3L, 3L),
    dtxsid_Chemical = c("DTXSID7021360", "DTXSID9020584"),
    dtxsid_CAS = c("DTXSID1020001", "DTXSID1020002"),
    .pinned = c(FALSE, TRUE),
    stringsAsFactors = FALSE
  )

  # Retry results for both rows
  retry <- data.frame(
    Chemical = c("Toluene", "Ethanol"),
    consensus_status = c("agree", "agree"),
    consensus_dtxsid = c("DTXSID7021360", "DTXSID1020002"),
    consensus_source = c("consensus", "consensus"),
    qc_tier = c(1L, 1L),
    dtxsid_Chemical = c("DTXSID7021360", "DTXSID1020002"),
    dtxsid_CAS = c("DTXSID7021360", "DTXSID1020002"),
    stringsAsFactors = FALSE
  )

  # Include row 2 in selected indices, but it should be skipped
  result <- merge_retry_results(original, retry, c(1, 2), tags_changed = FALSE)

  # Row 1: should be updated
  expect_equal(result$consensus_status[1], "agree")
  expect_equal(result$consensus_dtxsid[1], "DTXSID7021360")

  # Row 2: should NOT be updated (was pinned)
  expect_equal(result$consensus_status[2], "disagree")
  expect_equal(result$consensus_dtxsid[2], "DTXSID9020584")
  expect_equal(result$consensus_source[2], "Chemical")
  expect_true(result$.pinned[2])
})

test_that("merge_retry_results: row order preservation", {
  # Create original with unique identifier
  original <- data.frame(
    id = 1:5,
    Chemical = c("A", "B", "C", "D", "E"),
    consensus_status = c("error", "error", "error", "error", "error"),
    consensus_dtxsid = rep(NA_character_, 5),
    consensus_source = rep(NA_character_, 5),
    qc_tier = rep(4L, 5),
    .pinned = rep(FALSE, 5),
    stringsAsFactors = FALSE
  )

  # Retry for rows 5, 3, 1 (non-sequential)
  retry <- data.frame(
    id = c(5, 3, 1),
    Chemical = c("E", "C", "A"),
    consensus_status = c("agree", "agree", "agree"),
    consensus_dtxsid = c("DTXSID5", "DTXSID3", "DTXSID1"),
    consensus_source = c("consensus", "consensus", "consensus"),
    qc_tier = c(1L, 1L, 1L),
    stringsAsFactors = FALSE
  )

  result <- merge_retry_results(original, retry, c(5, 3, 1), tags_changed = FALSE)

  # Check row order preserved (by id)
  expect_equal(result$id, 1:5)
  expect_equal(nrow(result), 5)

  # Check updates applied correctly by index
  expect_equal(result$consensus_status[1], "agree")
  expect_equal(result$consensus_dtxsid[1], "DTXSID1")
  expect_equal(result$consensus_status[3], "agree")
  expect_equal(result$consensus_dtxsid[3], "DTXSID3")
  expect_equal(result$consensus_status[5], "agree")
  expect_equal(result$consensus_dtxsid[5], "DTXSID5")

  # Rows 2, 4 unchanged
  expect_equal(result$consensus_status[2], "error")
  expect_equal(result$consensus_status[4], "error")
})

test_that("merge_retry_results: unresolvable marking", {
  # Original with all errors
  original <- data.frame(
    Chemical = c("Unknown1", "Unknown2", "Unknown3"),
    consensus_status = c("error", "error", "error"),
    consensus_dtxsid = rep(NA_character_, 3),
    consensus_source = rep(NA_character_, 3),
    qc_tier = rep(4L, 3),
    .pinned = rep(FALSE, 3),
    stringsAsFactors = FALSE
  )

  # Retry: row 1 resolved, rows 2 and 3 still error
  retry <- data.frame(
    Chemical = c("Unknown1", "Unknown2", "Unknown3"),
    consensus_status = c("agree", "error", "error"),
    consensus_dtxsid = c("DTXSID1020001", NA, NA),
    consensus_source = c("consensus", NA, NA),
    qc_tier = c(1L, 4L, 4L),
    stringsAsFactors = FALSE
  )

  result <- merge_retry_results(original, retry, c(1, 2, 3), tags_changed = FALSE)

  # Row 1: error → agree (not unresolvable)
  expect_equal(result$consensus_status[1], "agree")

  # Rows 2, 3: error → error (should be marked unresolvable)
  expect_equal(result$consensus_status[2], "unresolvable")
  expect_equal(result$consensus_status[3], "unresolvable")
})

test_that("merge_retry_results: new column handling with tags_changed", {
  # Original: only dtxsid_Chemical column
  original <- data.frame(
    Chemical = c("Toluene", "Ethanol"),
    consensus_status = c("error", "error"),
    consensus_dtxsid = rep(NA_character_, 2),
    consensus_source = rep(NA_character_, 2),
    qc_tier = rep(4L, 2),
    dtxsid_Chemical = rep(NA_character_, 2),
    preferredName_Chemical = rep(NA_character_, 2),
    .pinned = rep(FALSE, 2),
    stringsAsFactors = FALSE
  )

  # Retry: now has dtxsid_Other column (new tag added)
  retry <- data.frame(
    Chemical = c("Toluene"),
    consensus_status = c("agree"),
    consensus_dtxsid = c("DTXSID7021360"),
    consensus_source = c("consensus"),
    qc_tier = c(1L),
    dtxsid_Chemical = c("DTXSID7021360"),
    preferredName_Chemical = c("Toluene"),
    dtxsid_Other = c("DTXSID7021360"),
    preferredName_Other = c("Toluene_other"),
    rank_Other = c(1L),
    source_tier_Other = c("exact"),
    stringsAsFactors = FALSE
  )

  result <- merge_retry_results(original, retry, c(1), tags_changed = TRUE)

  # New columns should exist
  expect_true("dtxsid_Other" %in% names(result))
  expect_true("preferredName_Other" %in% names(result))
  expect_true("rank_Other" %in% names(result))
  expect_true("source_tier_Other" %in% names(result))

  # Row 1: updated with new column data
  expect_equal(result$dtxsid_Other[1], "DTXSID7021360")
  expect_equal(result$preferredName_Other[1], "Toluene_other")

  # Row 2: new columns are NA (not selected for retry)
  expect_true(is.na(result$dtxsid_Other[2]))
  expect_true(is.na(result$preferredName_Other[2]))
})

# ============================================================================
# Test Group 13: End-to-end resolution flow
# ============================================================================

test_that("full flow: classify -> resolve_row -> apply_priority_chain", {
  df <- data.frame(
    Chemical = c("Toluene", "Ethanol", "Acetone"),
    CAS = c("67-64-1", "64-17-5", NA),
    dtxsid_Chemical = c("DTXSID7021360", "DTXSID9020584", "DTXSID1020001"),
    dtxsid_CAS = c("DTXSID1020001", "DTXSID1020002", NA_character_),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")

  # Step 1: Classify
  df <- classify_consensus(df, dtxsid_cols)
  expect_equal(df$consensus_status[1], "disagree")
  expect_equal(df$consensus_status[2], "disagree")
  expect_equal(df$consensus_status[3], "single")

  # Step 2: Manually resolve row 1
  df <- resolve_row(df, 1, "dtxsid_Chemical", dtxsid_cols)
  expect_equal(df$consensus_dtxsid[1], "DTXSID7021360")
  expect_true(df$.pinned[1])

  # Step 3: Apply priority chain (CAS preferred)
  df <- apply_priority_chain(df, c("dtxsid_CAS", "dtxsid_Chemical"), dtxsid_cols)

  # Row 1: pinned, unchanged
  expect_equal(df$consensus_dtxsid[1], "DTXSID7021360")
  expect_equal(df$consensus_source[1], "Chemical")

  # Row 2: not pinned, gets CAS value
  expect_equal(df$consensus_dtxsid[2], "DTXSID1020002")
  expect_equal(df$consensus_source[2], "CAS")

  # Row 3: single, was already resolved during classification
  expect_equal(df$consensus_dtxsid[3], "DTXSID1020001")
})

# ============================================================================
# Test Group 14: score_one_candidate - single candidate scoring
# ============================================================================

test_that("score_one_candidate: exact synonym match scores near 1.0", {
  # "Silica" is in synonyms_str, so JW("silica", "silica") = 1.0, +0.05 rank bonus clamped to 1.0
  result <- score_one_candidate(
    input_name = "Silica",
    preferred_name = "Silicon Dioxide",
    synonyms_str = "Silica gel|Silica|Quartz",
    rank = 1
  )
  expect_true(is.numeric(result))
  expect_true(result >= 0.95)
  expect_true(result <= 1.0)
})

test_that("score_one_candidate: dissimilar name scores low", {
  # "Silica" vs "Testosterone" has JW similarity ~0.42 -- verified against stringdist runtime
  result <- score_one_candidate(
    input_name = "Silica",
    preferred_name = "Testosterone",
    synonyms_str = NA_character_,
    rank = 5
  )
  expect_true(is.numeric(result))
  expect_true(result < 0.5)
})

test_that("score_one_candidate: rank bonus adds 0.05 for rank <= 3 vs rank > 3", {
  # Same inputs except rank -- difference should be exactly 0.05
  # Use a name pair with low base score so clamping doesn't interfere
  score_rank2 <- score_one_candidate(
    input_name = "Toluene",
    preferred_name = "Benzene",
    synonyms_str = NA_character_,
    rank = 2
  )
  score_rank5 <- score_one_candidate(
    input_name = "Toluene",
    preferred_name = "Benzene",
    synonyms_str = NA_character_,
    rank = 5
  )
  expect_equal(score_rank2 - score_rank5, 0.05, tolerance = 1e-9)
})

test_that("score_one_candidate: clamped to 1.0 when base + bonus exceeds 1", {
  # JW("toluene", "toluene") = 1.0 similarity, + 0.05 rank bonus = 1.05 -> clamped to 1.0
  result <- score_one_candidate(
    input_name = "Toluene",
    preferred_name = "Toluene",
    synonyms_str = NA_character_,
    rank = 1
  )
  expect_equal(result, 1.0)
})

test_that("score_one_candidate: NA input_name returns NA_real_", {
  result <- score_one_candidate(
    input_name = NA_character_,
    preferred_name = "Toluene",
    synonyms_str = NA_character_,
    rank = 1
  )
  expect_true(is.na(result))
})

test_that("score_one_candidate: no valid names returns NA_real_", {
  result <- score_one_candidate(
    input_name = "Silica",
    preferred_name = NA_character_,
    synonyms_str = NA_character_,
    rank = 1
  )
  expect_true(is.na(result))
})

# ============================================================================
# Test Group 15: compute_similarity_scores - batch scoring
# ============================================================================

test_that("compute_similarity_scores: disagree rows get numeric score, others NA", {
  # Build 3-row resolution_state: agree, disagree, single
  df <- data.frame(
    Chemical = c("Toluene", "Silica", "Ethanol"),
    dtxsid_Chemical = c("DTXSID7021360", "DTXSID5000001", "DTXSID9020584"),
    dtxsid_CAS = c("DTXSID7021360", "DTXSID5000002", NA_character_),
    preferredName_Chemical = c("Toluene", "Silicon Dioxide", "Ethanol"),
    preferredName_CAS = c("Toluene", "Quartz", NA_character_),
    rank_Chemical = c(1L, 1L, 1L),
    rank_CAS = c(1L, 2L, NA_integer_),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)
  # Row 1: agree, row 2: disagree, row 3: single

  enrichment_cache <- tibble::tibble(
    dtxsid = c("DTXSID5000001", "DTXSID5000002"),
    synonyms = c("Silica gel|Silica|Quartz", "Quartzite|Silica")
  )
  column_tags <- list(Chemical = "Name", CAS = "CASRN")

  result <- compute_similarity_scores(df, enrichment_cache, dtxsid_cols, column_tags)

  expect_true("similarity_score" %in% names(result))
  expect_true(is.na(result$similarity_score[1])) # agree -> NA
  expect_true(!is.na(result$similarity_score[2])) # disagree -> numeric
  expect_true(is.numeric(result$similarity_score[2]))
  expect_true(is.na(result$similarity_score[3])) # single -> NA
})

test_that("compute_similarity_scores: best candidate score is selected", {
  # 1 disagree row with 2 candidates: Chemical = high similarity, CAS = low similarity
  df <- data.frame(
    Chemical = c("Silica"),
    dtxsid_Chemical = c("DTXSID5000001"), # has "Silica" in synonyms -> high score
    dtxsid_CAS = c("DTXSID9000001"), # maps to "Estradiol" -> low score
    preferredName_Chemical = c("Silicon Dioxide"),
    preferredName_CAS = c("Estradiol"),
    rank_Chemical = c(5L), # no rank bonus for either
    rank_CAS = c(5L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  enrichment_cache <- tibble::tibble(
    dtxsid = c("DTXSID5000001", "DTXSID9000001"),
    synonyms = c("Silica gel|Silica|Quartz", NA_character_)
  )
  column_tags <- list(Chemical = "Name")

  result <- compute_similarity_scores(df, enrichment_cache, dtxsid_cols, column_tags)

  score <- result$similarity_score[1]
  expect_true(!is.na(score))

  # The high-similarity candidate (Silica synonym) should dominate
  # Score should be high (Silica vs Silica is 1.0), not the low Estradiol score
  expect_true(score > 0.8)
})

test_that("compute_similarity_scores: missing synonyms column falls back to preferredName-only", {
  df <- data.frame(
    Chemical = c("Toluene"),
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID1020001"),
    preferredName_Chemical = c("Toluene"),
    preferredName_CAS = c("Acetone"),
    rank_Chemical = c(1L),
    rank_CAS = c(2L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  # enrichment_cache WITHOUT synonyms column
  enrichment_cache <- tibble::tibble(
    dtxsid = c("DTXSID7021360", "DTXSID1020001"),
    casrn = c("108-88-3", "67-64-1"),
    molecular_formula = c("C7H8", "C3H6O"),
    molecular_weight = c(92.14, 58.08)
  )
  column_tags <- list(Chemical = "Name")

  # Should not error -- scores based on preferredName only
  result <- expect_no_error(
    compute_similarity_scores(df, enrichment_cache, dtxsid_cols, column_tags)
  )
  expect_true("similarity_score" %in% names(result))
  expect_true(!is.na(result$similarity_score[1]))
})

test_that("compute_similarity_scores: no Name-tagged column returns all NA", {
  df <- data.frame(
    Chemical = c("Toluene"),
    CAS_Number = c("108-88-3"),
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS_Number = c("DTXSID1020001"),
    preferredName_Chemical = c("Toluene"),
    preferredName_CAS_Number = c("Acetone"),
    rank_Chemical = c(1L),
    rank_CAS_Number = c(2L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS_Number")
  df <- classify_consensus(df, dtxsid_cols)

  enrichment_cache <- tibble::tibble(
    dtxsid = "DTXSID7021360",
    synonyms = "Methylbenzene|Toluene"
  )
  # No "Name" tag -- only CASRN
  column_tags <- list(CAS_Number = "CASRN")

  result <- compute_similarity_scores(df, enrichment_cache, dtxsid_cols, column_tags)

  expect_true("similarity_score" %in% names(result))
  expect_true(all(is.na(result$similarity_score)))
})

# ============================================================================
# Test Group 16: init_resolution_state — new columns
# ============================================================================

test_that("classify_auto_resolve: init_resolution_state adds .resolution_method and .resolution_reason", {
  df <- data.frame(x = 1:3, stringsAsFactors = FALSE)
  df <- init_resolution_state(df)
  expect_true(".resolution_method" %in% names(df))
  expect_true(".resolution_reason" %in% names(df))
  expect_true(all(is.na(df$.resolution_method)))
  expect_true(all(is.na(df$.resolution_reason)))
})

# ============================================================================
# Test Group 17: classify_auto_resolve
# ============================================================================

# Helper: build a 2-row disagree fixture for auto-resolve tests.
# Row 1: Input "Silica", Chemical candidate = Silica (high score, large gap vs Estradiol)
#         -> expected: auto_resolved (score ~1.0, gap >> 0.15)
# Row 2: Input "Silica", Chemical candidate = "Silica" vs CAS candidate = "Silica gel"
#         -> expected: suggested (both high score, gap < 0.15)
build_auto_resolve_fixture <- function() {
  df <- data.frame(
    Chemical = c("Silica", "Silica"),
    dtxsid_Chemical = c("DTXSID5000001", "DTXSID5000001"),
    dtxsid_CAS = c("DTXSID9000001", "DTXSID5000002"),
    preferredName_Chemical = c("Silica", "Silica"),
    preferredName_CAS = c("Estradiol", "Silica gel"),
    rank_Chemical = c(5L, 5L),
    rank_CAS = c(5L, 5L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)
  # Both rows should be disagree

  enrichment_cache <- tibble::tibble(
    dtxsid = c("DTXSID5000001", "DTXSID9000001", "DTXSID5000002"),
    synonyms = c(
      "Silica gel|Silica|Quartz", # DTXSID5000001: matches "Silica" perfectly
      NA_character_, # DTXSID9000001: Estradiol, no Silica synonyms
      "Silica gel|Silicon Dioxide" # DTXSID5000002: also Silica-like
    ),
    casrn = rep(NA_character_, 3),
    molecular_formula = rep(NA_character_, 3),
    molecular_weight = rep(NA_real_, 3)
  )
  column_tags <- list(Chemical = "Name")
  list(df = df, enrichment_cache = enrichment_cache, dtxsid_cols = dtxsid_cols, column_tags = column_tags)
}

test_that("classify_auto_resolve: high-score + high-gap row becomes auto_resolved", {
  fix <- build_auto_resolve_fixture()
  result <- classify_auto_resolve(
    fix$df,
    fix$enrichment_cache,
    fix$dtxsid_cols,
    fix$column_tags
  )

  # Row 1: Silica vs Estradiol -> clear winner, large gap -> auto_resolved
  expect_equal(result$consensus_status[1], "auto_resolved")
  expect_true(isTRUE(result$.pinned[1]))
  expect_equal(result$.resolution_method[1], "auto")
  expect_true(grepl("score=", result$.resolution_reason[1]))
  expect_equal(result$consensus_dtxsid[1], "DTXSID5000001")
})

test_that("classify_auto_resolve: high-score + low-gap row becomes suggested", {
  fix <- build_auto_resolve_fixture()
  result <- classify_auto_resolve(
    fix$df,
    fix$enrichment_cache,
    fix$dtxsid_cols,
    fix$column_tags
  )

  # Row 2: Silica vs Silica gel -> both high score, small gap -> suggested
  expect_equal(result$consensus_status[2], "suggested")
  expect_false(isTRUE(result$.pinned[2]))
  expect_true(is.na(result$.resolution_method[2]))
  expect_false(is.na(result$.suggested_column[2]))
})

test_that("classify_auto_resolve: low-score row stays disagree", {
  # Input name with no resemblance to any candidate
  df <- data.frame(
    Chemical = c("XYZ Unknown Compound 9999"),
    dtxsid_Chemical = c("DTXSID7021360"),
    dtxsid_CAS = c("DTXSID1020001"),
    preferredName_Chemical = c("Toluene"),
    preferredName_CAS = c("Acetone"),
    rank_Chemical = c(5L),
    rank_CAS = c(5L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  enrichment_cache <- tibble::tibble(
    dtxsid = c("DTXSID7021360", "DTXSID1020001"),
    synonyms = c("Methylbenzene|Toluene", NA_character_),
    casrn = c(NA_character_, NA_character_),
    molecular_formula = c(NA_character_, NA_character_),
    molecular_weight = c(NA_real_, NA_real_)
  )
  column_tags <- list(Chemical = "Name")

  result <- classify_auto_resolve(df, enrichment_cache, dtxsid_cols, column_tags)

  expect_equal(result$consensus_status[1], "disagree")
})

test_that("classify_auto_resolve: score >= 0.95 but gap < 0.15 becomes suggested not auto_resolved", {
  # Input "Silica", both candidates have "Silica" in synonyms -> both score near 1.0, gap < 0.15
  df <- data.frame(
    Chemical = c("Silica"),
    dtxsid_Chemical = c("DTXSID5000001"),
    dtxsid_CAS = c("DTXSID5000002"),
    preferredName_Chemical = c("Silica"),
    preferredName_CAS = c("Silica gel"),
    rank_Chemical = c(5L),
    rank_CAS = c(5L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  enrichment_cache <- tibble::tibble(
    dtxsid = c("DTXSID5000001", "DTXSID5000002"),
    synonyms = c(
      "Silica|Silicon Dioxide|Quartz", # "Silica" -> score 1.0 (before rank bonus)
      "Silica gel|Silica|SiO2" # also contains "Silica" -> also near 1.0
    ),
    casrn = c(NA_character_, NA_character_),
    molecular_formula = c(NA_character_, NA_character_),
    molecular_weight = c(NA_real_, NA_real_)
  )
  column_tags <- list(Chemical = "Name")

  result <- classify_auto_resolve(df, enrichment_cache, dtxsid_cols, column_tags)

  # Both candidates score ~1.0 -> gap < 0.15 -> suggested, not auto_resolved
  expect_equal(result$consensus_status[1], "suggested")
  expect_false(isTRUE(result$.pinned[1]))
})

test_that("classify_auto_resolve: pinned disagree rows are skipped", {
  fix <- build_auto_resolve_fixture()
  # Pin row 1 before classification
  fix$df$.pinned <- c(TRUE, FALSE)
  result <- classify_auto_resolve(
    fix$df,
    fix$enrichment_cache,
    fix$dtxsid_cols,
    fix$column_tags
  )

  # Pinned row 1 must remain "disagree" (not reclassified)
  expect_equal(result$consensus_status[1], "disagree")
})

test_that("classify_auto_resolve: non-disagree rows are skipped", {
  df <- data.frame(
    Chemical = c("Toluene", "Ethanol", "Silica"),
    dtxsid_Chemical = c("DTXSID7021360", "DTXSID9020584", "DTXSID5000001"),
    dtxsid_CAS = c("DTXSID7021360", NA_character_, "DTXSID9000001"),
    preferredName_Chemical = c("Toluene", "Ethanol", "Silica"),
    preferredName_CAS = c("Toluene", NA_character_, "Estradiol"),
    rank_Chemical = c(1L, 1L, 5L),
    rank_CAS = c(1L, NA_integer_, 5L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)
  # Row 1: agree, Row 2: single, Row 3: disagree

  enrichment_cache <- tibble::tibble(
    dtxsid = c("DTXSID5000001", "DTXSID9000001"),
    synonyms = c("Silica gel|Silica|Quartz", NA_character_),
    casrn = rep(NA_character_, 2),
    molecular_formula = rep(NA_character_, 2),
    molecular_weight = rep(NA_real_, 2)
  )
  column_tags <- list(Chemical = "Name")

  result <- classify_auto_resolve(df, enrichment_cache, dtxsid_cols, column_tags)

  expect_equal(result$consensus_status[1], "agree")
  expect_equal(result$consensus_status[2], "single")
  # Row 3 (disagree) may change, rows 1-2 must not
})

# ============================================================================
# Test Group 18: accept_all_suggestions
# ============================================================================

test_that("accept_all_suggestions: resolves all suggested rows", {
  fix <- build_auto_resolve_fixture()
  classified <- classify_auto_resolve(
    fix$df,
    fix$enrichment_cache,
    fix$dtxsid_cols,
    fix$column_tags
  )

  # Get suggested rows before bulk-accept
  suggested_before <- which(classified$consensus_status == "suggested")
  expect_true(length(suggested_before) > 0)

  result <- accept_all_suggestions(classified, fix$dtxsid_cols)

  # All previously-suggested rows now pinned with bulk-accept method
  for (i in suggested_before) {
    expect_true(isTRUE(result$.pinned[i]))
    expect_equal(result$.resolution_method[i], "bulk-accept")
    expect_false(is.na(result$consensus_dtxsid[i]))
  }
})

test_that("accept_all_suggestions: skips pinned rows", {
  fix <- build_auto_resolve_fixture()
  classified <- classify_auto_resolve(
    fix$df,
    fix$enrichment_cache,
    fix$dtxsid_cols,
    fix$column_tags
  )

  # Manually pin the suggested row before bulk-accept
  suggested_idx <- which(classified$consensus_status == "suggested")
  if (length(suggested_idx) > 0) {
    orig_dtxsid <- classified$consensus_dtxsid[suggested_idx[1]]
    classified$.pinned[suggested_idx[1]] <- TRUE
    # Clear consensus_dtxsid to verify it stays unchanged
    classified$consensus_dtxsid[suggested_idx[1]] <- NA_character_

    result <- accept_all_suggestions(classified, fix$dtxsid_cols)

    # Pre-pinned row should not have been resolved (consensus_dtxsid still NA)
    expect_true(is.na(result$consensus_dtxsid[suggested_idx[1]]))
    # resolution_method should NOT be "bulk-accept" (row was skipped)
    expect_false(isTRUE(result$.resolution_method[suggested_idx[1]] == "bulk-accept"))
  }
})

# Regression: treatment run, "Phosphorus, total" + CAS 7723-14-0. The name hit
# only WQX (no DTXSID); the lone CAS candidate won with a trivial gap and was
# bulk-accepted as Phosphorus-31 without review.
test_that("classify_auto_resolve: WQX name conflict stays disagree and is not bulk-accepted", {
  df <- data.frame(
    Chemical = "Phosphorus, total",
    dtxsid = NA_character_,
    preferredName = "Total Phosphorus, mixed forms",
    source_tier = "wqx_alias",
    rank = NA_integer_,
    dtxsid_CAS = "DTXSID1024382",
    preferredName_CAS = "Phosphorus-31",
    source_tier_CAS = "cas",
    rank_CAS = 1L,
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)
  expect_equal(df$consensus_status, "disagree")

  cache <- tibble::tibble(dtxsid = "DTXSID1024382", synonyms = "Phosphorus|Phosphorus, elemental")
  result <- classify_auto_resolve(df, cache, dtxsid_cols, list(Chemical = "Name"))
  expect_equal(result$consensus_status, "disagree")
  expect_true(is.na(result$.suggested_column))
  expect_match(result$.resolution_reason, "WQX")

  accepted <- accept_all_suggestions(result, dtxsid_cols)
  expect_false(isTRUE(accepted$.pinned))
  expect_true(is.na(accepted$consensus_dtxsid))
})

test_that("classify_auto_resolve: suggestion whose name tokens drift stays disagree", {
  df <- data.frame(
    Chemical = "Phosphorus, total",
    dtxsid_Chemical = "DTXSID0000001",
    preferredName_Chemical = "Phosphorus pentoxide",
    dtxsid_CAS = "DTXSID1024382",
    preferredName_CAS = "Phosphorus-31",
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  # Jaro alone would suggest (best ~0.80, gap ~0.02); token similarity is 1/3.
  result <- classify_auto_resolve(df, NULL, dtxsid_cols, list(Chemical = "Name"))
  expect_equal(result$consensus_status, "disagree")
  expect_true(is.na(result$.suggested_column))
  expect_match(result$.resolution_reason, "similarity=0.33")
  expect_false(isTRUE(accept_all_suggestions(result, dtxsid_cols)$.pinned))
})

test_that("held reasons are cleared by a re-run that no longer holds and by a manual pick (#127)", {
  df <- data.frame(
    Chemical = "Phosphorus, total",
    dtxsid_Chemical = "DTXSID0000001",
    preferredName_Chemical = "Phosphorus pentoxide",
    dtxsid_CAS = "DTXSID1024382",
    preferredName_CAS = "Phosphorus-31",
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  held <- classify_auto_resolve(classify_consensus(df, dtxsid_cols), NULL, dtxsid_cols, list(Chemical = "Name"))
  expect_match(held$.resolution_reason, "^held:")

  # Candidates change so the row scores below the suggest band: no hold, no reason.
  rerun <- held
  rerun$preferredName_Chemical <- "Xylene"
  rerun$preferredName_CAS <- "Toluene"
  rerun <- classify_auto_resolve(rerun, NULL, dtxsid_cols, list(Chemical = "Name"))
  expect_equal(rerun$consensus_status, "disagree")
  expect_true(is.na(rerun$.resolution_reason))

  picked <- resolve_row(held, 1, "dtxsid_Chemical", dtxsid_cols)
  expect_equal(picked$.resolution_method, "manual")
  expect_true(is.na(picked$.resolution_reason))
})

test_that("apply_priority_chain skips held rows (#128)", {
  df <- data.frame(
    Chemical = c("Phosphorus, total", "Silica"),
    dtxsid_Chemical = c("DTXSID0000001", "DTXSID1"),
    preferredName_Chemical = c("Phosphorus pentoxide", "Quartz"),
    dtxsid_CAS = c("DTXSID1024382", "DTXSID9"),
    preferredName_CAS = c("Phosphorus-31", "Cristobalite"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  held <- classify_auto_resolve(classify_consensus(df, dtxsid_cols), NULL, dtxsid_cols, list(Chemical = "Name"))
  expect_match(held$.resolution_reason[1], "^held:")
  expect_equal(held$consensus_status[2], "disagree")

  chained <- apply_priority_chain(held, c("dtxsid_CAS", "dtxsid_Chemical"), dtxsid_cols)
  expect_true(is.na(chained$consensus_dtxsid[1]))
  expect_equal(chained$consensus_dtxsid[2], "DTXSID9")
})

test_that("apply_priority_chain skips blocked and flagged rows and tolerates NA status (#132)", {
  df <- init_resolution_state(data.frame(
    Chemical = c("Lead", "Benzene", "Toluene", "Xylene"),
    consensus_status = c("disagree", "disagree", NA, "disagree"),
    consensus_dtxsid = NA_character_,
    consensus_source = NA_character_,
    dtxsid_CAS = c("DTXSID1", "DTXSID2", "DTXSID3", "DTXSID4"),
    identity_scope = c(NA, "aggregate", NA, NA),
    stringsAsFactors = FALSE
  ))
  df$row_flag[4] <- "BAD"

  chained <- apply_priority_chain(df, "dtxsid_CAS", "dtxsid_CAS")
  expect_equal(chained$consensus_dtxsid, c("DTXSID1", NA, NA, NA))
})

test_that("a re-run clears the suggestion of a row that drops back to disagree (#133)", {
  df <- data.frame(
    Chemical = "Silica",
    dtxsid_Chemical = "DTXSID1",
    preferredName_Chemical = "Silica",
    dtxsid_CAS = "DTXSID9",
    preferredName_CAS = "Quartz",
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  suggested <- classify_auto_resolve(classify_consensus(df, dtxsid_cols), NULL, dtxsid_cols, list(Chemical = "Name"))
  expect_false(is.na(suggested$.suggested_column))

  rerun <- suggested
  rerun$consensus_status <- "disagree"
  rerun$.pinned <- FALSE
  rerun$preferredName_Chemical <- "Xylene"
  rerun$preferredName_CAS <- "Toluene"
  rerun <- classify_auto_resolve(rerun, NULL, dtxsid_cols, list(Chemical = "Name"))
  expect_equal(rerun$consensus_status, "disagree")
  expect_true(is.na(rerun$.suggested_column))
  expect_true(is.na(rerun$.resolution_reason))
})

test_that("every resolver labels the unsuffixed Name column as \"Name\" (#134)", {
  df <- init_resolution_state(data.frame(
    Chemical = "Lead",
    consensus_status = "disagree",
    consensus_dtxsid = NA_character_,
    consensus_source = NA_character_,
    dtxsid = "DTXSID1",
    dtxsid_CAS = "DTXSID2",
    stringsAsFactors = FALSE
  ))
  cols <- c("dtxsid", "dtxsid_CAS")
  expect_equal(resolve_row(df, 1, "dtxsid", cols)$consensus_source, "Name")
  expect_equal(apply_priority_chain(df, cols, cols)$consensus_source, "Name")
  df$consensus_status <- "suggested"
  df$.suggested_column <- "dtxsid"
  expect_equal(accept_all_suggestions(df, cols)$consensus_source, "Name")

  expect_equal(source_to_column("preferredName", "Name"), "preferredName")
  expect_equal(source_to_column("preferredName", "dtxsid"), "preferredName")
  expect_equal(source_to_column("preferredName", "CAS"), "preferredName_CAS")
})

test_that("classify_auto_resolve: no source_tier columns still suggests past row 1", {
  df <- data.frame(
    Chemical = c("Silica", "Benzene"),
    dtxsid_Chemical = c("DTXSID1", "DTXSID2"),
    preferredName_Chemical = c("Silica", "Benzene"),
    dtxsid_CAS = c("DTXSID9", "DTXSID8"),
    preferredName_CAS = c("Quartz", "Toluene"),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)
  result <- classify_auto_resolve(df, NULL, dtxsid_cols, list(Chemical = "Name"))
  expect_true(all(result$consensus_status %in% c("auto_resolved", "suggested")))
  expect_false(any(grepl("^held", result$.resolution_reason)))
})

test_that("unsuffixed dtxsid column is scored on its preferredName and rank (#126)", {
  df <- data.frame(
    Chemical = "Benzene",
    dtxsid = "DTXSID2",
    preferredName = "Benzene",
    rank = 1L,
    dtxsid_CAS = "DTXSID8",
    preferredName_CAS = "Toluene",
    rank_CAS = 1L,
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)

  expect_equal(compute_similarity_scores(df, NULL, dtxsid_cols, list(Chemical = "Name"))$similarity_score, 1)
  result <- classify_auto_resolve(df, NULL, dtxsid_cols, list(Chemical = "Name"))
  expect_equal(result$consensus_status, "auto_resolved")
  expect_equal(result$.suggested_column, "dtxsid")
  expect_equal(result$consensus_dtxsid, "DTXSID2")
})

test_that("normalize_identity_evidence_name keeps uppercase letters", {
  expect_equal(
    normalize_identity_evidence_name(c("Nitrogen", "Total Phosphorus, mixed forms", NA)),
    c("nitrogen", "totalphosphorusmixedforms", NA)
  )
})

test_that("classify_auto_resolve: holds stay within time budget at 2k disagree rows", {
  skip_on_cran()
  n <- 2000
  df <- data.frame(
    Chemical = rep(c("Phosphorus, total", "Silica"), length.out = n),
    dtxsid = ifelse(seq_len(n) %% 2 == 0, NA, paste0("DTXSID", seq_len(n))),
    preferredName = rep(c("Silica", "Total Phosphorus, mixed forms"), length.out = n),
    source_tier = ifelse(seq_len(n) %% 2 == 0, "wqx_alias", "exact"),
    dtxsid_CAS = paste0("DTXSID9", seq_len(n)),
    preferredName_CAS = "Phosphorus-31",
    source_tier_CAS = "cas",
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)
  # ~0.8s on a dev laptop; ceiling ~10x catches per-row data frame writes.
  elapsed <- system.time(classify_auto_resolve(df, NULL, dtxsid_cols, list(Chemical = "Name")))[["elapsed"]]
  expect_lt(elapsed, 8, label = sprintf("%.2fs elapsed", elapsed))
})

test_that("name_token_similarity: token Jaccard with NA passthrough", {
  expect_equal(name_token_similarity("Phosphorus, total", "Phosphorus-31"), 1 / 3)
  expect_equal(name_token_similarity("Silica", "Silica gel"), 0.5)
  expect_equal(name_token_similarity(c("a b", NA), c("A-B", "x")), c(1, NA))
  expect_identical(name_token_similarity(character(0), character(0)), numeric(0))
})

# ============================================================================
# Test Group 19: resolve_row with auto_resolved / suggested statuses
# ============================================================================

test_that("resolve_row: accepts auto_resolved status for override", {
  df <- data.frame(
    Chemical = c("Silica"),
    dtxsid_Chemical = c("DTXSID5000001"),
    dtxsid_CAS = c("DTXSID9000001"),
    preferredName_Chemical = c("Silica"),
    preferredName_CAS = c("Estradiol"),
    rank_Chemical = c(5L),
    rank_CAS = c(5L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)
  df$consensus_status[1] <- "auto_resolved"
  df$consensus_dtxsid[1] <- "DTXSID5000001"
  df$.pinned <- FALSE

  # Override the auto-resolved row with a manual pick
  result <- resolve_row(df, 1L, "dtxsid_CAS", dtxsid_cols)

  expect_equal(result$.resolution_method[1], "manual")
  expect_equal(result$consensus_dtxsid[1], "DTXSID9000001")
  expect_true(isTRUE(result$.pinned[1]))
})

test_that("resolve_row: accepts suggested status for manual pick", {
  df <- data.frame(
    Chemical = c("Silica"),
    dtxsid_Chemical = c("DTXSID5000001"),
    dtxsid_CAS = c("DTXSID9000001"),
    preferredName_Chemical = c("Silica"),
    preferredName_CAS = c("Estradiol"),
    rank_Chemical = c(5L),
    rank_CAS = c(5L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)
  df$consensus_status[1] <- "suggested"
  df$.pinned <- FALSE

  result <- resolve_row(df, 1L, "dtxsid_Chemical", dtxsid_cols)

  expect_equal(result$.resolution_method[1], "manual")
  expect_equal(result$consensus_dtxsid[1], "DTXSID5000001")
  expect_true(isTRUE(result$.pinned[1]))
})

# ============================================================================
# Test Group 20: get_resolution_options with auto_resolved / suggested statuses
# ============================================================================

test_that("get_resolution_options: returns candidates for auto_resolved rows", {
  df <- data.frame(
    Chemical = c("Silica"),
    dtxsid_Chemical = c("DTXSID5000001"),
    dtxsid_CAS = c("DTXSID9000001"),
    preferredName_Chemical = c("Silica"),
    preferredName_CAS = c("Estradiol"),
    rank_Chemical = c(1L),
    rank_CAS = c(5L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)
  df$consensus_status[1] <- "auto_resolved"

  options <- get_resolution_options(df, 1L, dtxsid_cols)

  expect_true(length(options) > 0)
  # Should include both dtxsid columns with non-NA values
  expect_true("dtxsid_Chemical" %in% names(options))
  expect_true("dtxsid_CAS" %in% names(options))
})

test_that("get_resolution_options: returns candidates for suggested rows", {
  df <- data.frame(
    Chemical = c("Silica"),
    dtxsid_Chemical = c("DTXSID5000001"),
    dtxsid_CAS = c("DTXSID9000001"),
    preferredName_Chemical = c("Silica"),
    preferredName_CAS = c("Estradiol"),
    rank_Chemical = c(1L),
    rank_CAS = c(5L),
    stringsAsFactors = FALSE
  )
  dtxsid_cols <- c("dtxsid_Chemical", "dtxsid_CAS")
  df <- classify_consensus(df, dtxsid_cols)
  df$consensus_status[1] <- "suggested"

  options <- get_resolution_options(df, 1L, dtxsid_cols)

  expect_true(length(options) > 0)
  expect_true("dtxsid_Chemical" %in% names(options))
  expect_true("dtxsid_CAS" %in% names(options))
})

test_that("tied name hits are broken by other sources or sent to review", {
  ties <- "DTXSID40892486; DTXSID8031865"
  df <- data.frame(
    dtxsid_Name = NA_character_,
    tied_dtxsids_Name = ties,
    dtxsid_CAS = c("DTXSID8031865", "DTXSID7020182", NA),
    stringsAsFactors = FALSE
  )
  result <- classify_consensus(df, c("dtxsid_Name", "dtxsid_CAS"))
  expect_equal(result$consensus_status, c("agree", "disagree", "error"))
  expect_equal(result$consensus_dtxsid, c("DTXSID8031865", NA, NA))
})

test_that("a settled name tie keeps the settled DTXSID's name, not every tied name (#203)", {
  ties <- "DTXSID40892486; DTXSID8031865"
  df <- data.frame(
    dtxsid_Name = NA_character_,
    tied_dtxsids_Name = ties,
    preferredName_Name = c("PFOA anion; PFOA", "PFOA anion; PFOA", "PFOA anion; PFOA", "Name; with; semicolons"),
    dtxsid_CAS = c("DTXSID8031865", "DTXSID7020182", NA, "DTXSID8031865"),
    stringsAsFactors = FALSE
  )
  result <- classify_consensus(df, c("dtxsid_Name", "dtxsid_CAS"))
  expect_equal(result$dtxsid_Name, c("DTXSID8031865", NA, NA, "DTXSID8031865"))
  # Unsettled ties keep every name for review; a name that cannot be lined up is dropped, not guessed.
  expect_equal(result$preferredName_Name, c("PFOA", "PFOA anion; PFOA", "PFOA anion; PFOA", NA))
})

test_that("find_name_ties keeps only names with several top-rank DTXSIDs", {
  # The API echoes the matched synonym, not the query, as searchValue.
  stub <- function(names) {
    all <- tibble::tibble(
      searchValue = c("Pfoa", "Pfoa", "Pfoa", "atrazine"),
      dtxsid = c("DTXSID8031865", "DTXSID40892486", "DTXSID0000001", "DTXSID9020112"),
      preferredName = c("Perfluorooctanoic acid", "Perfluorooctanoate", "Other", "Atrazine"),
      rank = c(15L, 15L, 16L, 15L)
    )
    all[tolower(all$searchValue) %in% tolower(names), ]
  }
  ties <- find_name_ties(c("PFOA", "Atrazine"), get_fn = stub)
  expect_equal(ties$searchValue, "PFOA")
  expect_equal(ties$tied_dtxsids, "DTXSID40892486; DTXSID8031865")
  expect_equal(ties$tied_names, "Perfluorooctanoate; Perfluorooctanoic acid")
  expect_equal(nrow(find_name_ties("PFOA", get_fn = function(x) stop("down"))), 0)
  # With the lookup cache on, answers are stored under the name that was asked.
  withr::defer({
    .lookup_cache$enabled <- FALSE
    .lookup_cache$lookups <- list()
  })
  .lookup_cache$enabled <- TRUE
  .lookup_cache$lookups <- list()
  expect_equal(suppressMessages(find_name_ties(c("PFOA", "Atrazine"), get_fn = stub))$searchValue, "PFOA")
  cached <- suppressMessages(find_name_ties(c("PFOA", "Atrazine"), get_fn = function(x) stop("must come from cache")))
  expect_equal(cached$tied_dtxsids, "DTXSID40892486; DTXSID8031865")
  .lookup_cache$enabled <- FALSE
  # Names holding "/" are never sent: the endpoint rejects them.
  expect_message(
    expect_equal(nrow(find_name_ties("(+/-)PFOA", get_fn = function(x) stop("must not be called"))), 0),
    "1 names contain \"/\""
  )
})

test_that("find_name_ties binds responses whose other columns differ in type or are missing", {
  .search_failures$rows <- list()
  # An all-NA column arrives logical; the next response has it as character.
  stub <- fanout_stub(function(name) {
    switch(
      name,
      PFOA = tibble::tibble(
        searchValue = "Pfoa",
        dtxsid = c("DTXSID8031865", "DTXSID40892486"),
        preferredName = c("Perfluorooctanoic acid", "Perfluorooctanoate"),
        rank = c(15, 15),
        smiles = c("C", "CC")
      ),
      Atrazine = tibble::tibble(
        searchValue = "atrazine",
        dtxsid = "DTXSID9020112",
        preferredName = "Atrazine",
        rank = 15L,
        smiles = NA
      ),
      Lead = tibble::tibble(searchValue = "lead", dtxsid = c("DTXSID2024161", "DTXSID0000002"), rank = c(10L, 10L)),
      Nothing = tibble::tibble()
    )
  })
  ties <- suppressMessages(find_name_ties(c("PFOA", "Atrazine", "Lead", "Nothing"), get_fn = stub))
  expect_equal(nrow(collected_search_failures()), 0L)
  expect_equal(ties$searchValue, c("Lead", "PFOA"))
  expect_equal(ties$tied_dtxsids, c("DTXSID0000002; DTXSID2024161", "DTXSID40892486; DTXSID8031865"))
  expect_equal(ties$tied_names, c("NA; NA", "Perfluorooctanoate; Perfluorooctanoic acid"))
})

test_that("cached_lookup stores a response whose all-NA column differs in type from the stored rows", {
  withr::defer({
    .lookup_cache$enabled <- FALSE
    .lookup_cache$lookups <- list()
  })
  .lookup_cache$enabled <- TRUE
  .lookup_cache$lookups <- list()
  fetch <- function(query) {
    tibble::tibble(searchValue = query, dtxsid = "DTXSID1", smiles = if (identical(query, "a")) NA else "CC")
  }
  suppressMessages(cached_lookup("t", "a", fetch))
  both <- suppressMessages(cached_lookup("t", c("a", "b"), fetch))
  expect_equal(both$smiles, c(NA, "CC"))
})

test_that("VERIFIED decisions require a current identity and preserve reviewed WQX names", {
  state <- tibble::tibble(
    row_flag = c(rep("VERIFIED", 12), "FOLLOW-UP", "BAD"),
    consensus_status = c(
      "error",
      "unresolvable",
      "disagree",
      "suggested",
      "manual",
      "single",
      "agree",
      "wqx",
      "wqx",
      "error",
      NA,
      "manual",
      "error",
      "error"
    ),
    consensus_dtxsid = c(
      NA,
      "DTXSID1",
      "DTXSID1",
      "DTXSID1",
      "DTXSID1",
      "DTXSID1",
      "DTXSID1",
      NA,
      NA,
      NA,
      NA,
      "  ",
      NA,
      NA
    ),
    consensus_name = c(rep(NA_character_, 7), "Carbon", "  ", "Carbon", NA, NA, NA, NA),
    .pinned = TRUE,
    row_flag_reason = "Historical review"
  )
  before <- state
  expect_equal(
    verified_unresolved_rows(state),
    c(TRUE, TRUE, TRUE, TRUE, FALSE, FALSE, FALSE, FALSE, TRUE, TRUE, TRUE, TRUE, FALSE, FALSE)
  )
  expect_identical(state, before)
  expect_identical(verified_unresolved_rows(data.frame()), logical())
  expect_false(verified_unresolved_rows(data.frame(name = "Unknown")))
  expect_true(verified_unresolved_rows(data.frame(row_flag = "VERIFIED")))
})

test_that("explicitly accepted suggestions are not reopened as verified_unresolved (#92)", {
  methods <- c("bulk-accept", "manual", "user-pick", NA, "bulk-accept", "bulk-accept", "bulk-accept")
  state <- tibble::tibble(
    row_flag = "VERIFIED",
    consensus_status = c(rep("suggested", 6), "disagree"),
    consensus_dtxsid = c(rep("DTXSID4022315", 4), NA, "not-an-id", "DTXSID4022315"),
    .pinned = c(TRUE, TRUE, TRUE, TRUE, TRUE, TRUE, TRUE),
    .resolution_method = methods
  )
  expect_equal(verified_unresolved_rows(state), c(FALSE, FALSE, FALSE, TRUE, TRUE, TRUE, TRUE))
  state$.pinned <- FALSE
  expect_true(all(verified_unresolved_rows(state)))
})

test_that("audit_bulk_accepted lists bulk-accepted pins that current holds would refuse (#128)", {
  # Mirrors the treatment run: every row was pinned as Phosphorus-31 by bulk accept.
  df <- data.frame(
    Chemical = c("Phosphorus", "Phosphorus, total", "(as P)", "Lead", "Zinc"),
    dtxsid_CAS = "DTXSID1024382",
    preferredName_CAS = c("Phosphorus-31", "Phosphorus-31", "Phosphorus-31", "Lead", "Zinc"),
    consensus_status = "suggested",
    consensus_dtxsid = "DTXSID1024382",
    .suggested_column = "dtxsid_CAS",
    .pinned = TRUE,
    .resolution_method = c("bulk-accept", "bulk-accept", "bulk-accept", "bulk-accept", "manual"),
    stringsAsFactors = FALSE
  )
  df$.resolution_reason <- NA_character_
  before <- df
  audit <- audit_bulk_accepted(df, "dtxsid_CAS", list(Chemical = "Name"))

  # "Phosphorus" vs "Phosphorus-31" shares half its tokens, so it passes the 0.5 floor.
  # The manual pick is a reviewer decision, not a bulk accept.
  expect_equal(audit$row_id, c(2L, 3L))
  expect_equal(audit$input_name, c("Phosphorus, total", "(as P)"))
  expect_equal(audit$accepted_name, rep("Phosphorus-31", 2))
  expect_equal(audit$token_similarity, c(1 / 3, 0))
  expect_match(audit$reason, "^held: name token similarity=", all = TRUE)
  expect_identical(df, before)
})

test_that("audit_bulk_accepted flags WQX conflicts, blockers and missing names (#128)", {
  df <- data.frame(
    Chemical = c("Phosphorus, total", "Silica", "Benzene", "Toluene"),
    dtxsid = c(NA, "DTXSID1", "DTXSID2", "DTXSID3"),
    preferredName = c("Total Phosphorus, mixed forms", "Silica", "Benzene", "Toluene"),
    source_tier = c("wqx_alias", NA, NA, NA),
    dtxsid_CAS = c("DTXSID1024382", "DTXSID1", "DTXSID2", "DTXSID3"),
    preferredName_CAS = c("Phosphorus, total", "Silica", "Benzene", NA),
    consensus_status = "suggested",
    consensus_dtxsid = c("DTXSID1024382", "DTXSID1", "DTXSID2", "DTXSID3"),
    .suggested_column = "dtxsid_CAS",
    .pinned = TRUE,
    .resolution_method = "bulk-accept",
    row_flag = c(NA, NA, "BAD", NA),
    stringsAsFactors = FALSE
  )
  audit <- audit_bulk_accepted(df, c("dtxsid", "dtxsid_CAS"), list(Chemical = "Name"))

  expect_equal(audit$row_id, c(1L, 3L, 4L))
  expect_match(audit$reason[1], "WQX name evidence conflicts")
  expect_match(audit$reason[2], "^blocked:")
  expect_match(audit$reason[3], "unavailable")
  expect_equal(nrow(audit_bulk_accepted(df[2, ], c("dtxsid", "dtxsid_CAS"), list(Chemical = "Name"))), 0L)
})

test_that("audit_bulk_accepted falls back to the candidate carrying the pinned DTXSID", {
  df <- data.frame(
    Chemical = "Phosphorus, total",
    dtxsid_Chemical = "DTXSID0000001",
    preferredName_Chemical = "Phosphorus pentoxide",
    dtxsid_CAS = "DTXSID1024382",
    preferredName_CAS = "Phosphorus-31",
    consensus_status = "suggested",
    consensus_dtxsid = "DTXSID1024382",
    .suggested_column = NA_character_,
    .resolution_method = "bulk-accept",
    stringsAsFactors = FALSE
  )
  audit <- audit_bulk_accepted(df, c("dtxsid_Chemical", "dtxsid_CAS"), list(Chemical = "Name"))
  expect_equal(audit$accepted_name, "Phosphorus-31")
  expect_error(audit_bulk_accepted(df, "dtxsid_CAS", list(Chemical = "Other")), "Name-tagged")
  expect_error(audit_bulk_accepted(df, "dtxsid_CAS", list(Missing = "Name")), "not in df")

  # A suggestion whose column no longer carries the pinned DTXSID is not trusted,
  # and a state saved without .suggested_column still audits.
  df$.suggested_column <- "dtxsid_Chemical"
  expect_equal(
    audit_bulk_accepted(df, c("dtxsid_Chemical", "dtxsid_CAS"), list(Chemical = "Name"))$accepted_name,
    "Phosphorus-31"
  )
  df$.suggested_column <- NULL
  expect_equal(nrow(audit_bulk_accepted(df, c("dtxsid_Chemical", "dtxsid_CAS"), list(Chemical = "Name"))), 1L)
})
