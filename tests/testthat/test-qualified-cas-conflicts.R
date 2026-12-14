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
