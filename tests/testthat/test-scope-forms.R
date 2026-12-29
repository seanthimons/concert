test_that("scope and form qualifiers survive name cleanup, splitting and isotope expansion (#220)", {
  names <- c(
    "Alkyl (C12-16)",
    "Alkyl [C12-18]",
    "Salt (1:1)",
    "Salt (2:1)",
    "Tungsten (Insoluble compounds)",
    "Arsenic (inorganic oxides)",
    "Benzidine [and its salts]",
    "Benzidine and its salts",
    "Lead and its inorganic salts",
    "Example (sodium salt)",
    "Example (free acid)",
    "Example [free base]",
    "Example (anhydrous)",
    "Example [dihydrate]",
    "Example (hydrochloride)",
    "Example (sodium salt; 1:1; hydrate)",
    "Example; sodium salt",
    "Alkyl (C12-16) [sodium salt] (2:1) (monohydrate)"
  )
  tags <- list(name = "Name")
  refs <- list(strip_terms = load_strip_terms(resolve_reference_cache_dir()))
  input <- data.frame(name = rep(paste0(names, " (alias)"), 2))
  for (dedup in c(TRUE, FALSE)) {
    out <- run_cleaning_pipeline(input, tags, refs, use_dedup = dedup)
    clean <- out$cleaned_data
    expect_identical(clean$name, rep(names, 2))
    expect_identical(clean$original_row_id, seq_len(nrow(input)))
    expect_identical(clean$formula_extract_name, rep("alias", nrow(input)))
    expect_identical(run_cleaning_pipeline(clean, tags, refs)$cleaned_data$name, clean$name)
  }
})

test_that("a second analyte still splits when its name includes a salt or hydrate", {
  input <- data.frame(name = "Acetone; Copper sulfate pentahydrate")
  clean <- run_cleaning_pipeline(input, list(name = "Name"))$cleaned_data
  expect_identical(clean$name, c("Acetone", "Copper sulfate pentahydrate"))
  expect_identical(clean$original_row_id, c(1L, 1L))
})

test_that("parent evidence stays provisional until a current scope decision is replayed (#220)", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "input.csv")
  file <- file.path(dir, "decisions.R")
  names <- c(
    "Tungsten (Insoluble compounds)",
    "Benzidine and its salts",
    "Arsenic (inorganic oxides)",
    "Naphthalene trisulfonic acid sodium salt",
    "Compound (free base)",
    "Example (dihydrate)",
    "Alkyl (C12-16)",
    "Complex (1:1)",
    "Chlorous acid, sodium salt",
    "Mercury compounds",
    "Example (anhydrous)",
    "Example (hydrochloride)"
  )
  cas <- c("7440-33-7", "92-87-5", NA, "6654-64-4", NA, NA, NA, NA, "7758-19-2", NA, NA, NA)
  preferred <- c(
    "Tungsten",
    "Benzidine",
    "Arsenic",
    "Naphthalene trisulfonic acid",
    "Compound hydrochloride",
    "Example monohydrate",
    "Alkyl (C12-18)",
    "Complex (2:1)",
    "Sodium chlorite",
    "Mercury compounds",
    "Example hydrate",
    "Example"
  )
  ids <- paste0("DTXSID", 1000000 + seq_along(names))
  readr::write_csv(data.frame(chemical = names, cas, id = seq_along(names)), input, na = "")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical="Name", cas="CASRN")',
      "header_row <- 1L",
      "accept_suggestions <- TRUE"
    ),
    file
  )
  queries <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      queries <<- c(queries, query)
      row <- dplyr::coalesce(match(query, names), match(query, cas), match(query, ids))
      id <- ids[row]
      id[query == names[4]] <- NA_character_
      id[query == cas[2]] <- "DTXSID9999999"
      tibble::tibble(searchValue = query, dtxsid = id, preferredName = preferred[row], rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    .package = "ComptoxR"
  )
  out <- curate_iterate(file, verbose = FALSE)
  expect_true(all(names %in% queries))
  held <- c(1:8, 11:12)
  expect_identical(out$pending$row_index, held)
  expect_true(all(out$pending$pending_type == "identity_scope"))
  state <- out$state
  expect_true(all(is.na(state$accepted_identity_state$accepted_dtxsid[held])))
  expect_identical(state$accepted_identity_state$accepted_dtxsid[9:10], ids[9:10])
  expect_identical(state$resolution_state$dtxsid_cas[4], ids[4])
  decision <- list(
    selector = list(original_row_id = 1L, chemical = names[1]),
    action = "accept",
    scope = "registered_mixture",
    conflict = "none",
    selected_dtxsid = ids[1],
    correspondence = TRUE,
    reason = "Reviewed source composition",
    evidence_reference = "fixture",
    evidence_fingerprint = identity_evidence_fingerprint(state$resolution_state, 1L)
  )
  cat("identity_decisions <-", paste(deparse(list(decision)), collapse = "\n"), "\n", file = file, append = TRUE)
  replay <- curate_iterate(file, verbose = FALSE)
  expect_identical(replay$pending$row_index, held[-1])
  expect_identical(replay$state$accepted_identity_state$accepted_dtxsid[1], ids[1])
})

test_that("scores cannot choose a different chemical form over conflicting CAS evidence", {
  input <- data.frame(
    name = c("Example sodium salt", "Alkyl (C12-16)", "Example [free acid]", "Example (1:1)"),
    consensus_status = "disagree",
    consensus_dtxsid = NA_character_,
    consensus_source = NA_character_,
    dtxsid_name = "DTXSID1",
    source_tier_name = "starts_with",
    dtxsid_cas = "DTXSID2",
    preferredName_cas = "Another",
    source_tier_cas = "cas"
  )
  input$preferredName_name <- input$name
  out <- classify_auto_resolve(input, NULL, c("dtxsid_name", "dtxsid_cas"), list(name = "Name", cas = "CASRN"))
  expect_true(all(out$consensus_status == "disagree"))
  expect_true(all(is.na(out$.suggested_column)))
  expect_match(out$.resolution_reason, "^held: .*CAS", all = TRUE)
  expect_identical(out$identity_scope, c("unknown", "class", "unknown", "unknown"))
})

test_that("matching counterions and combined forms stay distinct from a different salt or parent", {
  source <- c(
    "Example sodium salt",
    "Example (hydrochloride) (monohydrate)",
    "Example (free acid)",
    "Example (free base)",
    "Alkyl (C12-16) [sodium salt] (2:1)",
    "Compound (dihydrate)",
    "Compound (sodium salt)",
    "Complex (1:1)",
    "Example hydrochloride"
  )
  preferred <- c(
    "Example potassium salt",
    "Example monohydrate",
    "Sodium example",
    "Example",
    "Sodium alkyl C12-C16 (2:1)",
    "Compound dihydrate",
    "Sodium compound",
    "Complex (1 : 1)",
    "Example dihydrochloride"
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = "DTXSID1",
        preferredName = preferred[match(query, source)],
        rank = 9L
      )
    },
    .package = "ComptoxR"
  )
  out <- run_curation_pipeline(data.frame(chemical = source), list(chemical = "Name"))$results
  expect_identical(out$identity_scope, c(rep("unknown", 3), rep(NA_character_, 5), "unknown"))
})
