test_that("only purity annotations are removed, with row-specific extracts and audit (#225)", {
  descriptions <- c(
    "Chemical oxygen demand",
    "cHeMiCaL Tracer",
    "Purification reagent",
    "Reagent grade",
    "Technical support",
    "Chemical",
    "Example (technical grade)",
    "Chlordane (technical mixture)",
    "Hexachlorocyclohexane, Technical"
  )
  input <- data.frame(
    name = c(
      descriptions,
      "Purified Water",
      "Acetone (pure)",
      "Example (inert) grade",
      "pUrE pUrIfIeD Water",
      "Acetone, PURE, pure",
      "",
      NA_character_
    ),
    other = "pUrE Ethanol (reference)"
  )
  tags <- list(name = "Name", other = "Name")
  refs <- list(strip_terms = load_strip_terms(resolve_reference_cache_dir()))
  for (lists in list(NULL, refs)) {
    out <- run_cleaning_pipeline(input, tags, lists)
    clean <- out$cleaned_data
    expect_identical(clean$name, c(descriptions, "Water", "Acetone", "Example", "Water", "Acetone", "", NA_character_))
    expect_identical(clean$formula_extract_name[11:12], c("pure", "inert"))
    expect_identical(clean$other, rep("Ethanol", nrow(input)))
    expect_identical(clean$formula_extract_other, rep("reference", nrow(input)))
    audit <- subset(out$audit_trail, field == "name")
    expect_identical(sort(audit$row_id), c(10L, 11L, 12L, 12L, 13L, 14L))
    expect_identical(audit$new_value[audit$row_id == 12], c("Example (inert)", "Example"))
    again <- run_cleaning_pipeline(clean, tags, lists)$cleaned_data
    for (field in c("name", "other", "formula_extract_name", "formula_extract_other", "original_row_id")) {
      expect_identical(again[[field]], clean[[field]])
    }
  }
})

test_that("active strip terms cannot turn protected names into evidence for shorter queries", {
  names <- c(
    "Chemical oxygen demand",
    "Chemical Tracer",
    "Example (technical grade)",
    "Hexachlorocyclohexane, Technical",
    "Tungsten (insoluble compounds)",
    "Benzidine and its salts",
    "Sample sodium salt",
    "Alkyl (C12-16)",
    "POLY (TETRAFLUOROETHYLENE)",
    "Example (13C6)",
    "Example (alpha)",
    "Example (free acid)"
  )
  input <- data.frame(name = paste(names, "extra"))
  defaults <- load_strip_terms(resolve_reference_cache_dir())
  terms <- data.frame(
    term = c(
      "chemical",
      "technical",
      "grade",
      "insoluble",
      "and its salts",
      "sodium",
      "C12-16",
      "TETRAFLUOROETHYLENE",
      "13C6",
      "alpha",
      "free",
      "extra"
    ),
    source = "user",
    active = TRUE
  )
  refs <- list(strip_terms = dplyr::bind_rows(defaults, terms))
  tags <- list(name = "Name")
  out <- run_cleaning_pipeline(input, tags, refs)
  expect_identical(out$cleaned_data$name, names)
  expect_true(all(is.na(out$cleaned_data$formula_extract_name)))
  expect_identical(out$audit_trail$new_value, names)
  expect_identical(run_cleaning_pipeline(out$cleaned_data, tags, refs)$cleaned_data$name, names)
  queries <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      queries <<- c(queries, query)
      id <- ifelse(query %in% c("oxygen demand", "Tracer"), "DTXSID1", NA_character_)
      tibble::tibble(searchValue = query, dtxsid = id, preferredName = query, rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  lookup <- run_curation_pipeline(out$cleaned_data[1:2, , drop = FALSE], tags)$results
  expect_identical(queries, names[1:2])
  expect_true(all(is.na(lookup$dtxsid_name)))
})

test_that("removing a trailing label exposes all annotations in one cleaning run", {
  input <- data.frame(name = rep(c("Acetone (pure) grade extra", "extra Purified Water", "Example (inert) grade"), 3))
  refs <- list(strip_terms = data.frame(term = "extra", source = "user", active = TRUE))
  tags <- list(name = "Name")
  first <- run_cleaning_pipeline(input, tags, refs)
  clean <- first$cleaned_data
  expect_identical(clean$name, rep(c("Acetone", "Water", "Example"), 3))
  expect_identical(clean$formula_extract_name, rep(c("pure", NA, "inert"), 3))
  expect_identical(run_cleaning_pipeline(clean, tags, refs)$cleaned_data$name, clean$name)
  expect_identical(sort(unique(first$audit_trail$row_id)), 1:9)
})
