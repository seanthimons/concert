scope_example <- function(chemical, registry, label, dir, enabled = TRUE, headless = FALSE) {
  input <- file.path(dir, "input.csv")
  readr::write_csv(tibble::tibble(chemical, registry, seq = seq_along(chemical)), input)
  withr::local_options(
    concert.identity_scope = if (enabled) "shadow" else FALSE,
    concert.cichem_path = FALSE,
    concert.chemical_cache = FALSE,
    ComptoxR.dsstox_path = file.path(dir, "local.duckdb")
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = label, rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    dss_connect = function(...) stop("no local data"),
    .package = "ComptoxR"
  )
  if (headless) {
    return(curate_headless(
      input,
      tag_map = list(chemical = "Name", registry = "CASRN"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE
    ))
  }
  decisions <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical = "Name", registry = "CASRN")',
      "header_row <- 1L"
    ),
    decisions
  )
  curate_iterate(decisions, verbose = FALSE)
}

test_that("scope shadow compares explicit water counts without touching live acceptance", {
  dir <- withr::local_tempdir()
  run <- function(enabled) {
    scope_example(
      c("Sodium tetraborate decahydrate", "Sodium tetraborate pentahydrate", "Sodium tetraborate anhydrous"),
      "1303-96-4",
      "Borax (B4Na2O7.10H2O)",
      dir,
      enabled
    )
  }
  base <- run(FALSE)
  expect_null(base$state$scope_shadow)
  expect_false(file.exists(file.path(dir, "scope_shadow.csv")))
  result <- run(TRUE)
  expect_identical(result$state$resolution_state, base$state$resolution_state)
  expect_identical(result$state$accepted_identity_state, base$state$accepted_identity_state)
  expect_identical(result$pending, base$pending)
  expect_true(file.exists(file.path(dir, "scope_shadow.csv")))
  expect_identical(result$state$scope_shadow$action, c("review_candidate", "manual_review", "manual_review"))
})

scope_db <- function(dir, casrn, smiles, formula = NA_character_) {
  path <- file.path(dir, "local.duckdb")
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = path)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(
    con,
    "dsstox",
    data.frame(
      DTXSID = "DTXSID1",
      parent_col = c("CASRN", "SMILES", "MOLECULAR_FORMULA", "QSAR_READY_SMILES"),
      values = c(casrn, smiles, formula, "[K+].[O-]Cl")
    )
  )
  path
}

test_that("headless shadow checks the named ion and ordered ratio against original components", {
  dir <- withr::local_tempdir()
  scope_db(dir, "7681-52-9", "[Na+].[O-]Cl")
  result <- scope_example(
    c(
      "Hypochlorous acid, sodium salt (1:1)",
      "Hypochlorous acid, potassium salt (1:1)",
      "Hypochlorous acid, sodium salt (1:2)",
      "Hypochlorous acid, monosodium salt"
    ),
    "7681-52-9",
    "Sodium hypochlorite",
    dir,
    headless = TRUE
  )
  expect_identical(
    result$scope_shadow$evidence,
    c("ion_ratio_match", "ion_mismatch", "ratio_mismatch", "ion_ratio_match")
  )
  expect_identical(
    result$scope_shadow$action,
    c("review_candidate", "manual_review", "manual_review", "review_candidate")
  )
})

test_that("explicit waters in the original structure can support a counted hydrate", {
  dir <- withr::local_tempdir()
  scope_db(dir, "5949-29-1", "O.OC(=O)CC(O)(CC(O)=O)C(O)=O")
  result <- scope_example(
    c("Citric acid monohydrate", "Citric acid dihydrate", "Citric acid anhydrous"),
    "5949-29-1",
    "Citric acid",
    dir,
    headless = TRUE
  )
  expect_identical(result$scope_shadow$evidence, c("water_count_match", "water_count_conflict", "water_count_conflict"))
})

test_that("a pigment suffix is not a chemical ratio or a different colour index number", {
  dir <- withr::local_tempdir()
  out <- scope_example(
    c("Pigment Red 48:2", "Pigment Red 49:2", "Complex (48:2)"),
    "7023-61-2",
    "C.I. Pigment Red 48, calcium salt (1:1)",
    dir,
    headless = TRUE
  )
  expect_identical(out$scope_shadow$evidence, c("pigment_index", "unconfirmed", "unconfirmed"))
  expect_identical(out$scope_shadow$action, c("review_candidate", "manual_review", "manual_review"))
})

test_that("shadow flags generic accepted aliases even when CAS agrees and preserves existing holds", {
  dir <- withr::local_tempdir()
  result <- scope_example(
    c("BORATES", "Borax", "Salt", "Hydrochloride", "Tungsten (insoluble compounds)"),
    "1303-96-4",
    "Borax (B4Na2O7.10H2O)",
    dir,
    headless = TRUE
  )
  expect_identical(result$scope_shadow$original_row_id, c(1L, 3L, 4L, 5L))
  expect_identical(result$scope_shadow$would_hold, c(TRUE, FALSE, FALSE, FALSE))
  expect_identical(result$scope_shadow$accepted_dtxsid, c("DTXSID1", rep(NA_character_, 3)))
  expect_true(all(result$scope_shadow$evidence == "generic_scope"))
})

test_that("absent local evidence and conflicting hydration cannot establish a form", {
  dir <- withr::local_tempdir()
  out <- scope_example(
    c("Citric acid anhydrous", "Citric acid monohydrate", "Citric acid, sodium salt (1:1)"),
    "77-92-9",
    "Citric acid",
    dir,
    headless = TRUE
  )
  expect_identical(out$scope_shadow$action, rep("manual_review", 3))
  expect_identical(
    out$scope_shadow$evidence,
    c("anhydrous_unconfirmed", "water_count_unconfirmed", "structure_unavailable")
  )
  scope_db(dir, "77-92-9", "O.OC(=O)CC(O)(CC(O)=O)C(O)=O")
  wrong <- scope_example(
    c("Citric acid monohydrate", "Citric acid"),
    "77-92-9",
    "Citric acid dihydrate",
    dir,
    headless = TRUE
  )
  expect_identical(wrong$scope_shadow$action, "manual_review")
})

test_that("no qualifiers produce an empty diagnostic", {
  out <- scope_example(c("Water", "Water"), "7732-18-5", "Water", withr::local_tempdir(), headless = TRUE)
  expect_equal(nrow(out$scope_shadow), 0)
})

test_that("one matching form cannot settle a second name on the same row", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "two-names.csv")
  readr::write_csv(
    tibble::tibble(
      chemical = "Sodium tetraborate decahydrate",
      other = "Borax pentahydrate",
      registry = "1303-96-4",
      id = 1:2
    ),
    input
  )
  withr::local_options(
    concert.identity_scope = "shadow",
    concert.cichem_path = FALSE,
    concert.chemical_cache = FALSE,
    ComptoxR.dsstox_path = file.path(dir, "missing.duckdb")
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = "Borax (B4Na2O7.10H2O)", rank = 9L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  out <- curate_headless(
    input,
    tag_map = list(chemical = "Name", other = "Name", registry = "CASRN"),
    header_row = 1L,
    write_files = FALSE,
    verbose = FALSE
  )
  expect_equal(table(out$scope_shadow$position) |> as.integer(), c(2L, 2L))
  expect_true(all(out$scope_shadow$action == "manual_review"))
})
