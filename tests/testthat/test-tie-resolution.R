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

test_that("a verification conflict cannot be outscored by an otherwise clear winner", {
  rows <- data.frame(
    ingredient = "Benzene",
    dtxsid_a = "DTXSID1",
    preferredName_a = "Benzene",
    dtxsid_b = "DTXSID2",
    preferredName_b = "Water",
    consensus_status = "disagree",
    verification_status = c("conflicting_identity", NA_character_)
  )
  result <- classify_auto_resolve(rows, NULL, find_dtxsid_cols(rows), list(ingredient = "Name"))
  expect_identical(result$consensus_status, c("disagree", "auto_resolved"))
  expect_true(is.na(result$.suggested_column[1]))
})

test_that("an informative suggestion survives as review evidence when verification still conflicts", {
  df <- data.frame(
    ingredient = "Acetic Acid/Methanol",
    consensus_status = "disagree",
    verification_status = "conflicting_identity",
    dtxsid_a = "DTXSID5024394",
    preferredName_a = "Acetic acid",
    dtxsid_b = "DTXSID2021731",
    preferredName_b = "Methanol"
  )
  result <- classify_auto_resolve(df, NULL, find_dtxsid_cols(df), list(ingredient = "Name"))
  expect_identical(result$consensus_status, "suggested")
  expect_identical(result$.suggested_column, "dtxsid_a")
})

test_that("headless replay refuses legacy automatic and bulk pins but keeps explicit adjudication", {
  input <- withr::local_tempfile(fileext = ".csv")
  rows <- stratum_ties()
  readr::write_csv(rows[c("ingredient", "registry")], input)
  withr::local_options(concert.cichem_path = FALSE, concert.chemical_cache = FALSE)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      idx <- match(query, rows$registry)
      tibble::tibble(
        searchValue = query,
        dtxsid = rows$dtxsid_registry[idx],
        preferredName = rows$preferredName_registry[idx],
        rank = 9L
      )
    },
    .package = "ComptoxR"
  )
  replay <- function(state) {
    state$consensus_status <- c("auto_resolved", "suggested", "manual", "suggested")
    state$consensus_dtxsid <- c(rows$dtxsid_registry[1:3], NA)
    state$.pinned <- c(TRUE, TRUE, TRUE, FALSE)
    state$.resolution_method <- c("auto", "bulk-accept", "manual", NA)
    state$.suggested_column <- "dtxsid_registry"
    state$source_tier_ingredient <- "exact_tied"
    state$tied_dtxsids_ingredient <- rows$tied_dtxsids_ingredient
    state$verification_status <- c("conflicting_identity", NA, "conflicting_identity", "conflicting_identity")
    state
  }
  out <- curate_headless(
    input,
    NULL,
    tie_tags,
    header_row = 1L,
    write_files = FALSE,
    review_overrides = replay,
    accept_suggestions = TRUE,
    verbose = FALSE
  )
  expect_identical(identity_review_state(out$data)$accepted_dtxsid, c(NA, NA, rows$dtxsid_registry[3], NA))
})

test_that("unresolved conflicts withstand priority, bulk, and stale picks until explicit review", {
  df <- stratum_ties()
  df$tied_dtxsids_ingredient[3:4] <- NA_character_
  df$source_tier_ingredient[3:4] <- "miss"
  df$verification_status <- c(NA, "conflicting_identity", "conflicting_identity", NA)
  result <- apply_priority_chain(df, rev(tie_cols), tie_cols)
  expect_identical(result$consensus_dtxsid, c(NA, NA, NA, df$dtxsid_registry[4]))
  df$consensus_status <- "suggested"
  df$.suggested_column <- "dtxsid_registry"
  bulk <- accept_all_suggestions(df, tie_cols)
  expect_identical(bulk$.pinned, c(FALSE, FALSE, FALSE, TRUE))
  expect_identical(identity_review_state(bulk)$accepted_dtxsid, result$consensus_dtxsid)
  df$.pinned <- TRUE
  df$.resolution_method <- c("auto", "bulk-accept", "auto", "auto")
  df$consensus_status <- c("auto_resolved", "suggested", "auto_resolved", "auto_resolved")
  df$consensus_dtxsid <- df$dtxsid_registry
  expect_identical(identity_review_state(df)$accepted_dtxsid, result$consensus_dtxsid)
  picked <- resolve_row(df, 1L, "dtxsid_registry", tie_cols)
  expect_identical(identity_review_state(picked)$accepted_dtxsid[1], df$dtxsid_registry[1])
  expect_identical(names(get_resolution_options(df, 1L, tie_cols)), "dtxsid_registry")
})

test_that("a fully scored primary disagreement may resolve when no independent conflict remains", {
  withr::local_options(concert.cichem_path = FALSE, concert.chemical_cache = FALSE)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = ifelse(query == "Benzene", "DTXSID1", "DTXSID2"),
        preferredName = query,
        rank = 9L
      )
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) tibble::tibble(dtxsid = ids, preferredName = ids),
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    .package = "ComptoxR"
  )
  rows <- tibble::tibble(ingredient = "Benzene", alias = "Water")
  input <- list(
    cleaning_result = list(cleaned_data = rows),
    clean_data = rows,
    merged_chemical_tags = list(ingredient = "Name", alias = "Other")
  )
  primary <- stage_curate(input)$resolution_state
  expect_identical(primary$verification_status, "conflicting_identity")
  final <- stage_curate(input, postprocess_candidates = TRUE)$resolution_state
  expect_identical(final$consensus_status, "auto_resolved")
  expect_identical(identity_review_state(final)$accepted_dtxsid, "DTXSID1")
})

test_that("missing comparison evidence cannot be bypassed with priorities or replayed suggestions", {
  rows <- data.frame(
    ingredient = "Benzene",
    dtxsid_a = "DTXSID1",
    preferredName_a = c("Benzene", NA),
    dtxsid_b = "DTXSID2",
    preferredName_b = NA_character_,
    consensus_status = "disagree",
    consensus_dtxsid = NA_character_
  )
  cols <- find_dtxsid_cols(rows)
  held <- classify_auto_resolve(rows, NULL, cols, list(ingredient = "Name"))
  expect_true(all(is.na(apply_priority_chain(held, cols, cols)$consensus_dtxsid)))
  held$consensus_status <- "suggested"
  held$.suggested_column <- "dtxsid_a"
  expect_false(any(accept_all_suggestions(held, cols)$.pinned))
  held$.pinned <- TRUE
  held$.resolution_method <- "bulk-accept"
  held$consensus_dtxsid <- "DTXSID1"
  expect_false(any(identity_review_state(held)$identity_eligible))
})
