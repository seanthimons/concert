candidate_run <- function(dir, input, forms, enabled = TRUE, headless = FALSE) {
  path <- file.path(dir, "input.csv")
  readr::write_csv(input, path)
  db <- file.path(dir, "forms.duckdb")
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = db)
  DBI::dbWriteTable(con, "dsstox", forms, overwrite = TRUE)
  DBI::dbDisconnect(con, shutdown = TRUE)
  withr::local_options(
    concert.candidate_evidence = if (enabled) "shadow" else FALSE,
    concert.cichem_path = FALSE,
    concert.chemical_cache = FALSE,
    ComptoxR.dsstox_path = db
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      i <- match(tolower(query), tolower(forms$values))
      tibble::tibble(
        searchValue = query,
        dtxsid = forms$DTXSID[i],
        preferredName = forms$values[match(forms$DTXSID[i], forms$DTXSID)],
        rank = 9L
      )
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    dss_connect = function(...) stop("no remote data"),
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  if (headless) {
    return(curate_headless(
      path,
      tag_map = list(chemical = "Name", registry = "CASRN"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE
    ))
  }
  decisions <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(path)),
      'tag_map <- list(chemical="Name",registry="CASRN")',
      "header_row <- 1L"
    ),
    decisions
  )
  curate_iterate(decisions, group_review = TRUE, verbose = FALSE)
}

silicate_forms <- function() {
  tibble::tibble(
    DTXSID = rep(c("DTXSID901354041", "DTXSID7029669"), c(2, 5)),
    parent_col = c("PREFERRED_NAME", "CASRN", "PREFERRED_NAME", "CASRN", "SMILES", "MOLECULAR_FORMULA", "IDENTIFIER"),
    values = c(
      "Sodium metasilicate",
      "6434-92-0",
      "Sodium silicate",
      "6834-92-0",
      "[Na+].[Na+].[O-][Si]([O-])=O",
      "Na2O3Si",
      "SODIUM METASILICATE"
    )
  )
}

test_that("the shadow comparison explains a better documented CAS match without resolving it", {
  dir <- withr::local_tempdir()
  input <- tibble::tibble(chemical = "Sodium metasilicate", registry = "6834-92-0", seq = 1:3)
  live <- candidate_run(dir, input, silicate_forms(), FALSE)
  expect_null(live$state$candidate_evidence)
  trial <- candidate_run(dir, input, silicate_forms())
  expect_identical(trial$pending, live$pending)
  expect_identical(trial$state$accepted_identity_state, live$state$accepted_identity_state)
  report <- trial$state$candidate_evidence
  expect_true(file.exists(file.path(dir, "candidate_evidence.csv")))
  expect_identical(report$original_row_id, 1:3)
  expect_true(all(report$cas_alias))
  expect_identical(report$review_first, rep("DTXSID7029669", 3))
  expect_true(all(report$cas_score > report$name_score))
  expect_true(all(is.na(report$accepted_dtxsid)))
})

test_that("headless evidence distinguishes connectivity, hydration, ions and stereo without merging forms", {
  pairs <- tibble::tibble(
    chemical = c("Butylcarbamate", "Sodium acetate", "Dihydroxybenzene", "Carvone", "Ethanol", "Sodium metasilicate"),
    registry = c("55406-53-6", "127-09-3", "120-80-9", "6485-40-1", "64-17-5", "6834-92-0"),
    seq = 1:6
  )
  db <- tibble::tibble(
    DTXSID = rep(paste0("DTXSID", 1000001:1000012), each = 2),
    parent_col = rep(c("PREFERRED_NAME", "SMILES", "CASRN", "SMILES"), 6),
    values = as.vector(rbind(
      pairs$chemical,
      c("CCCCNC(=O)OC#CCI", "[K+].CC([O-])=O", "Oc1ccccc1O", "CC(=C)C1CC=C(C)C(=O)C1", "CCO", NA),
      pairs$registry,
      c(
        "CCCCNC(=O)OCC#CI",
        "[Na+].CC([O-])=O",
        "O.Oc1ccccc1O",
        "CC(=C)[C@@H]1CC=C(C)C(=O)C1",
        "CCO",
        "[Na+].[Na+].[O-][Si]([O-])=O"
      )
    ))
  )
  db <- dplyr::bind_rows(
    db,
    tibble::tibble(
      DTXSID = c("DTXSID1000001", "DTXSID1000002"),
      parent_col = "INCHIKEY",
      values = c("DNKGZSOYWMQDTK-UHFFFAOYSA-N", "WYVVKGNFXHOCQV-UHFFFAOYSA-N")
    )
  )
  report <- candidate_run(withr::local_tempdir(), pairs, db, headless = TRUE)$candidate_evidence
  expect_identical(
    report$relationship,
    c(
      "different_connectivity",
      "counterion_difference",
      "hydration_difference",
      "stereo_difference",
      "same_structure",
      "insufficient_structure"
    )
  )
})

test_that("isotope labels are checked in both directions even on agreed identities", {
  input <- tibble::tibble(
    chemical = c("Norephedrine", "Ethanol-d6", "C12-14 alcohols", "D-Glucose", "Ethanol"),
    registry = c("1217703-45-1", "64-17-5", "67762-27-0", "50-99-7", "64-17-5"),
    seq = 1:5
  )
  forms <- tibble::tibble(
    DTXSID = rep(paste0("DTXSID", 1000001:1000004), each = 3),
    parent_col = rep(c("PREFERRED_NAME", "CASRN", "SMILES"), 4),
    values = as.vector(rbind(
      input$chemical[1:4],
      input$registry[1:4],
      c("[2H]C([2H])([2H])N", "CCO", "CCCCCCCCCCCCO", "OC[C@H](O)CO")
    ))
  )
  forms <- dplyr::bind_rows(
    forms,
    tibble::tibble(DTXSID = "DTXSID1000002", parent_col = "IDENTIFIER", values = "Ethanol")
  )
  out <- candidate_run(withr::local_tempdir(), input, forms, headless = TRUE)$candidate_evidence
  expect_identical(out$original_row_id, 1:2)
  expect_identical(out$cas_isotope, c("unexpected_label", "missing_label"))
  expect_true(all(is.na(out$review_first)))
})

test_that("shadow reuse covers identical evidence only within a source and product context", {
  input <- tibble::tibble(
    chemical = "Sodium metasilicate",
    registry = "6834-92-0",
    datagroup_id = c(41, 41, 41, 42),
    purpose = c("Cleaner", "Cleaner", "Abrasive", "Cleaner"),
    id = 1:4
  )
  result <- candidate_run(withr::local_tempdir(), input, silicate_forms())
  out <- result$state$candidate_evidence
  expect_identical(out$group_rows, c(2L, 2L, 1L, 1L))
  expect_identical(out$propose_reuse, c(TRUE, TRUE, FALSE, FALSE))
  expect_identical(length(unique(out$comparison_group)), 3L)
  expect_equal(nrow(result$pending), 4L)
})

test_that("source isotope notation survives cleaning and excludes carbon chain descriptors", {
  input <- tibble::tibble(
    chemical = c("Iodine-131", "Aldehyde C-14", "Fresh Water", "Zinc 2-ethylhexoate"),
    registry = c("10043-66-0", "104-67-6", "7789-20-0", "136-53-8"),
    id = 1:4
  )
  forms <- tibble::tibble(
    DTXSID = rep(paste0("DTXSID", 2000001:2000004), each = 3),
    parent_col = rep(c("PREFERRED_NAME", "CASRN", "SMILES"), 4),
    values = as.vector(rbind(input$chemical, input$registry, c("[131I]", "CCCCCCCC1CCC(=O)O1", "[2H]O[2H]", "[Zn++]")))
  )
  out <- candidate_run(withr::local_tempdir(), input, forms, headless = TRUE)$candidate_evidence
  expect_identical(out$original_row_id, 3L)
  expect_identical(out$cas_isotope, "unexpected_label")
})
