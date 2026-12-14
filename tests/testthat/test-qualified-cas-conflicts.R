test_that("isomer and technical qualifiers survive both name passes and default strip terms (#209)", {
  input <- tibble::tibble(
    name = c(
      "Chlordane (alpha)",
      "Chlordane (gamma)",
      "Chlordane (technical mixture)",
      "Styrene-Acrylonitrile (SAN) Trimer (THNA isomer)",
      "Styrene-Acrylonitrile (SAN) Trimer (THNP isomer)",
      "Hexachlorocyclohexane, Technical"
    ),
    casrn = c("5103-71-9", "5103-74-2", "12789-03-6", "57964-39-3", "57964-40-6", "608-73-1")
  )
  tags <- list(name = "Name", casrn = "CASRN")
  refs <- list(strip_terms = load_strip_terms(resolve_reference_cache_dir()))
  for (reference_lists in list(NULL, refs)) {
    out <- run_cleaning_pipeline(input, tags, reference_lists)
    expect_identical(out$cleaned_data$name, input$name)
    expect_identical(out$cleaned_data$casrn, input$casrn)
    expect_true(all(is.na(out$cleaned_data$formula_extract_name)))
    expect_false(any(out$audit_trail$field == "name"))
  }
})

test_that("stereo and grade markers stay distinct from removable annotations (#209)", {
  labels <- c(
    "beta",
    "DELTA",
    "cis",
    "trans",
    "E",
    "Z",
    "R",
    "S",
    "ortho",
    "meta",
    "para",
    "technical",
    "Technical Grade"
  )
  names <- c(paste0("Compound (", labels, ")"), paste0("Compound [", labels, "]"))
  input <- tibble::tibble(
    name = c(
      names,
      "pure Compound, technical grade",
      "Compound (gamma) [ACS reagent]",
      "technical grade ethanol",
      "Compound (food grade)",
      "Compound (alphabet)",
      NA_character_
    ),
    casrn = "67-64-1"
  )
  refs <- list(strip_terms = load_strip_terms(resolve_reference_cache_dir()))
  out <- run_cleaning_pipeline(input, list(name = "Name", casrn = "CASRN"), refs)
  expect_identical(
    out$cleaned_data$name,
    c(names, "Compound, technical grade", "Compound (gamma)", "ethanol", "Compound", "Compound", NA_character_)
  )
})

test_that("a conflicting CAS hit holds both automatic and suggested qualified matches for review (#209)", {
  df <- data.frame(
    chemical = c("Chlordane (alpha)", "Chlordane (gamma)", "Hexachlorocyclohexane, Technical", "Chlordane"),
    dtxsid_chemical = c("DTXSID7020267", "DTXSID7020267", "DTXSID80891695", "DTXSID7020267"),
    preferredName_chemical = c("Chlordane", "Chlordane (gamma)", "Hexachlorocyclohexane", "Chlordane"),
    dtxsid_registry = c("DTXSID6038326", "DTXSID4038346", "DTXSID7020687", "DTXSID6038326"),
    preferredName_registry = "Other",
    source_tier_registry = "cas"
  )
  tags <- list(chemical = "Name", registry = "CASRN")
  cols <- find_dtxsid_cols(df)
  classified <- classify_consensus(df, cols)
  result <- classify_auto_resolve(classified, NULL, cols, tags)
  expect_identical(result$consensus_status, c(rep("disagree", 3), "auto_resolved"))
  expect_match(result$.resolution_reason[1:3], "^held: .*CAS", all = TRUE)
  expect_true(all(is.na(result$.suggested_column[1:3])))
  expect_true(all(is.na(accept_all_suggestions(result, cols)$consensus_dtxsid[1:3])))
  expect_true(all(is.na(apply_priority_chain(result, cols, cols)$consensus_dtxsid[1:3])))
  expect_equal(resolve_row(result, 1, "dtxsid_registry", cols)$consensus_dtxsid[1], "DTXSID6038326")

  previous <- classified
  previous$chemical[1] <- "Chlordane"
  previous$formula_extract_chemical <- c("alpha", NA, NA, NA)
  previous$.resolution_method <- "bulk-accept"
  previous$consensus_dtxsid <- df$dtxsid_chemical
  expect_identical(audit_bulk_accepted(previous, cols, tags)$row_id, 1:3)
})

test_that("a qualifier alone does not block agreement or a match without CAS evidence", {
  df <- data.frame(
    name = "Chlordane (alpha)",
    dtxsid_name = "DTXSID6038326",
    preferredName_name = "Chlordane (alpha)",
    dtxsid_cas = c("DTXSID6038326", NA, NA),
    source_tier_cas = c("cas", "cas_invalid", "cas_no_match"),
    dtxsid_other = c(NA, NA, "DTXSID7020267"),
    preferredName_other = "Other"
  )
  cols <- find_dtxsid_cols(df)
  tags <- list(name = "Name", cas = "CASRN", other = "Other")
  result <- classify_auto_resolve(classify_consensus(df, cols), NULL, cols, tags)
  expect_identical(result$consensus_status, c("agree_caveat", "single", "auto_resolved"))
})

test_that("a stripped lookup is evidence only until confirmed by CAS or a reviewer (#209)", {
  input <- tibble::tibble(
    name = c("X (alpha)", "X (beta)", "X, technical grade", "X (gamma)", "X (delta)", "Y [technical]", "Z (S)"),
    registry = c(NA, "a", "b", "b", "a", NA, "b")
  )
  tags <- list(name = "Name", registry = "CASRN")
  queries <- character()
  testthat::local_mocked_bindings(
    search_exact = function(x) {
      queries <<- c(queries, x)
      tibble::tibble(
        searchValue = x,
        dtxsid = unname(c("X" = "DTXSID1", "X (gamma)" = "DTXSID2", "X (delta)" = "DTXSID2", "Y" = "DTXSID1")[x]),
        preferredName = x,
        searchName = x,
        rank = 1L,
        tied_dtxsids = ifelse(x == "Z (S)", "DTXSID1; DTXSID2", NA_character_)
      )
    },
    validate_and_lookup_cas = function(x, ...) {
      tibble::tibble(
        original_cas = x,
        is_valid = TRUE,
        dtxsid = unname(c(a = "DTXSID1", b = "DTXSID2")[x]),
        preferredName = x,
        rank = 1L
      )
    },
    add_resolver_candidates = function(df, ...) df
  )
  state <- run_curation_pipeline(input, tags)$results
  expect_identical(queries, c(input$name, "X", "Y"))
  expect_identical(state$name, input$name)
  expect_identical(state$searchName_name[1:3], rep("X", 3))
  expect_identical(
    state$source_tier_name,
    c(rep("qualifier_fallback", 3), "exact", "exact", "qualifier_fallback", "exact_tied")
  )
  expect_identical(state$consensus_status, c("disagree", "agree", "disagree", "agree", "disagree", "disagree", "agree"))
  cols <- find_dtxsid_cols(state)
  held <- c(1, 3, 5, 6)
  scored <- classify_auto_resolve(state, NULL, cols, tags)
  for (df in list(state, scored)) {
    expect_match(df$.resolution_reason[held], "^held: .*CAS", all = TRUE)
    expect_true(all(is.na(apply_priority_chain(df, cols, cols)$consensus_dtxsid[held])))
    expect_true(all(is.na(accept_all_suggestions(df, cols)$consensus_dtxsid[held])))
    expect_identical(identity_review_state(df)$accepted_dtxsid, c(NA, "DTXSID1", NA, "DTXSID2", NA, NA, "DTXSID2"))
  }
  expect_identical(get_resolution_options(scored, 1, cols)$dtxsid_name$source_tier, "Qualifier fallback")
  picked <- resolve_row(scored, 1, "dtxsid_name", cols)
  expect_identical(identity_review_state(picked)$accepted_dtxsid[1], "DTXSID1")
})

test_that("a shared base is queried once and its fallback stays on eligible Name cells", {
  df <- tibble::tibble(
    name = c("X (alpha)", "X (alpha)", "X"),
    other = c("X (alpha)", NA, NA),
    cleaning_flag = c(NA, "BLOCK: test", NA)
  )
  keys <- deduplicate_tagged_columns(df, list(name = "Name", other = "Other"), skip_rows = 2L)
  testthat::local_mocked_bindings(
    cached_lookup = function(endpoint, queries, ...) {
      expect_identical(queries, c("X (alpha)", "X"))
      tibble::tibble(
        searchValue = queries,
        searchName = NA,
        dtxsid = c(NA, "DTXSID1"),
        preferredName = c(NA, "X"),
        rank = c(NA, 9L)
      )
    }
  )
  result <- search_name_candidates(keys)
  expect_identical(result$missed, "X (alpha)")
  mapped <- map_results_to_rows(df, keys$dedup_key_map, result$hits)
  expect_identical(mapped$dtxsid_name, c("DTXSID1", NA, "DTXSID1"))
  expect_true(all(is.na(mapped$dtxsid_other)))
})

test_that("only a terminal qualifier produces a nonempty second query", {
  expect_identical(
    qualifier_lookup_name(c("X (alpha) (alpha)", "X (mixed isomers)", "X (SAN) Trimer (THNA isomer)")),
    c("X (alpha)", "X", "X (SAN) Trimer")
  )
  expect_true(all(is.na(qualifier_lookup_name(c(
    "X (III)",
    "X (13C)",
    "X (alphabet)",
    "X (alpha) acid",
    "X [DE-71 (technical grade)]",
    "(alpha)",
    "X ",
    NA
  )))))
})

test_that("an exact name cannot outrank a conflicting CAS hit, even on a tie", {
  df <- data.frame(
    chemical = c("Chlorite", "Nickel Oxide", "Chlorite"),
    registry = c("7758-19-2", "1313-99-1", "7758-19-2"),
    dtxsid_chemical = c("DTXSID7021522", "DTXSID301015445", "DTXSID8021272"),
    preferredName_chemical = c("Chlorite", "Nickel oxide", "Sodium chlorite"),
    source_tier_chemical = "exact",
    dtxsid_registry = c("DTXSID8021272", "DTXSID7025710", "DTXSID8021272"),
    preferredName_registry = c("Sodium chlorite", "Nickel oxide", "Sodium chlorite"),
    source_tier_registry = "cas",
    dtxsid_note = c(NA, NA, "DTXSID7021522"),
    source_tier_note = c(NA, NA, "exact")
  )
  tags <- list(chemical = "Name", registry = "CASRN", note = "Other")
  cols <- find_dtxsid_cols(df)
  state <- classify_consensus(df, cols)
  for (order in list(cols, rev(cols))) {
    result <- classify_auto_resolve(state, NULL, order, tags)
    expect_match(result$.resolution_reason[1:2], "^held: .*CAS", all = TRUE)
    expect_false(grepl("CAS", result$.resolution_reason[3]))
    expect_true(all(is.na(result$.suggested_column[1:2])))
    expect_true(all(is.na(accept_all_suggestions(result, cols)$consensus_dtxsid[1:2])))
    expect_true(all(is.na(apply_priority_chain(result, order, cols)$consensus_dtxsid[1:2])))
    picked <- resolve_row(result, 1, "dtxsid_registry", cols)
    expect_identical(identity_review_state(picked)$accepted_dtxsid[1], "DTXSID8021272")
  }
  state$.resolution_method <- "bulk-accept"
  state$consensus_dtxsid <- df$dtxsid_chemical
  expect_identical(audit_bulk_accepted(state, cols, tags)$row_id, 1:2)
})

test_that("a conflict in a second Name column survives lookup field collisions and an empty first name", {
  df <- data.frame(
    first = NA_character_,
    second = "Chlorite",
    dtxsid_lookup_second_lookup = "DTXSID7021522",
    source_tier_lookup_second_lookup = "exact",
    dtxsid_registry = "DTXSID8021272",
    source_tier_registry = "cas"
  )
  cols <- find_dtxsid_cols(df)
  tags <- list(first = "Name", second = "Name", registry = "CASRN")
  result <- classify_auto_resolve(classify_consensus(df, cols), NULL, cols, tags)
  expect_match(result$.resolution_reason, "^held: .*CAS")
  expect_true(is.na(apply_priority_chain(result, cols, cols)$consensus_dtxsid))
})
