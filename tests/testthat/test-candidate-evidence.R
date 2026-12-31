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
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      carbon <- c(DTXSID9027651 = "Carbon", DTXSID20912297 = "Carbon-13", DTXSID20873970 = "Carbon-14")
      keep <- intersect(ids, names(carbon))
      tibble::tibble(dtxsid = keep, preferredName = unname(carbon[keep]))
    },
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

test_that("unlabeled name aliases and contradictory CAS-only isotope matches stay in review without shadow mode", {
  input <- tibble::tibble(
    chemical = c("Phosphonic acid salt", "Fresh water", "Deuterium oxide", "Heavy water", "Water"),
    registry = c("Proprietary", "7789-20-0", "7789-20-0", NA, "7732-18-5"),
    id = 1:5
  )
  forms <- tibble::tibble(
    DTXSID = rep(paste0("DTXSID", 3000001:3000003), c(3, 4, 3)),
    parent_col = c(
      "PREFERRED_NAME",
      "IDENTIFIER",
      "SMILES",
      "PREFERRED_NAME",
      "CASRN",
      "SMILES",
      "IDENTIFIER",
      "PREFERRED_NAME",
      "CASRN",
      "SMILES"
    ),
    values = c(
      "(3H)Phosphoric acid",
      "Phosphonic acid salt",
      "[2H]OP(=O)(O[2H])O[2H]",
      "Deuterium oxide",
      "7789-20-0",
      "[2H]O[2H]",
      "Heavy water",
      "Water",
      "7732-18-5",
      "O"
    )
  )
  result <- candidate_run(withr::local_tempdir(), input, forms, enabled = FALSE)
  expect_identical(result$pending$row_index, 1:2)
  expect_identical(result$state$resolution_state$consensus_dtxsid[1:2], c("DTXSID3000001", "DTXSID3000002"))
  expect_identical(
    result$state$accepted_identity_state$accepted_dtxsid,
    c(NA, NA, "DTXSID3000002", "DTXSID3000002", "DTXSID3000003")
  )
})

test_that("natural phosphorus is distinguished from generic phosphorus and unsupported salt assignments", {
  input <- tibble::tibble(
    chemical = c(
      "Phosphorus",
      "Inorganic phosphorus",
      "Acetic acid salt",
      "Sodium acetate",
      "Phosphorus-32",
      "Nitrogen"
    ),
    registry = "Proprietary",
    id = 1:6
  )
  forms <- tibble::tibble(
    DTXSID = rep(paste0("DTXSID", 4000001:4000005), c(4, 3, 2, 2, 2)),
    parent_col = c(
      "PREFERRED_NAME",
      "IDENTIFIER",
      "IDENTIFIER",
      "SMILES",
      "PREFERRED_NAME",
      "IDENTIFIER",
      "SMILES",
      rep(c("PREFERRED_NAME", "SMILES"), 3)
    ),
    values = c(
      "Phosphorus-31",
      "Phosphorus",
      "Inorganic phosphorus",
      "[31P]",
      "Acetic acid",
      "Acetic acid salt",
      "CC(O)=O",
      "Sodium acetate",
      "[Na+].CC([O-])=O",
      "Phosphorus-32",
      "[32P]",
      "Nitrogen",
      "[15N]"
    )
  )
  result <- candidate_run(withr::local_tempdir(), input, forms)
  expect_equal(sort(result$pending$row_index), c(2, 3, 6))
  rs <- result$state$resolution_state
  expect_identical(rs$verification_reason[c(2, 3)], rep("chemical_scope_conflict", 2))
  expect_identical(rs$verification_reason[6], "unsupported_isotope")
  expect_false(1L %in% result$state$candidate_evidence$original_row_id)
})

test_that("a free acid hold requires a supported structure and excludes acidic salts", {
  input <- tibble::tibble(
    chemical = c("Phosphoric acid salt", "Citrate salt", "Benzoic acid salt"),
    registry = c("7664-38-2", "6132-04-3", "65-85-0"),
    id = 1:3
  )
  forms <- tibble::tibble(
    DTXSID = rep(paste0("DTXSID", 5000001:5000003), each = 3),
    parent_col = rep(c("PREFERRED_NAME", "CASRN", "SMILES"), 3),
    values = as.vector(rbind(
      c("Phosphoric acid", "Citric acid", "Benzoic acid"),
      input$registry,
      c("OP(O)(O)=O", "[Na+].OC(=O)CC(O)(CC([O-])=O)C(O)=O", NA_character_)
    ))
  )
  result <- candidate_run(withr::local_tempdir(), input, forms, enabled = FALSE)
  expect_identical(result$state$resolution_state$verification_reason, c("chemical_scope_conflict", NA, NA))
})

test_that("only complete, unambiguous formulations support carbon chain interpretations in shadow", {
  input <- tibble::tibble(
    source_pair_id = paste0("pair", 1:4),
    chemical = paste0("C-", 11:14),
    registry = c("1120-21-4", "112-40-3", "629-50-5", "629-59-4")
  )
  forms <- tibble::tibble(
    DTXSID = rep(paste0("DTXSID", 6000001:6000004), each = 4),
    parent_col = rep(c("PREFERRED_NAME", "CASRN", "MOLECULAR_FORMULA", "SMILES"), 4),
    values = as.vector(rbind(
      c("Undecane", "Dodecane", "Tridecane", "Tetradecane"),
      input$registry,
      paste0("C", 11:14, "H", 2 * (11:14) + 2),
      strrep("C", 11:14)
    ))
  )
  dir <- withr::local_tempdir()
  expect_warning(prior <- candidate_run(dir, input, forms), "isotope_dtxsid")
  context <- tibble::tibble(
    source_pair_id = input$source_pair_id,
    formulation_id = "batch",
    ingredient_common_name = c("C11-14 n-alkanes, mixed", NA, NA, NA),
    trade_name = strrep("Solvent mix", 4000),
    purpose = "carrier"
  )
  withr::local_options(concert.formulation_context = context)
  expect_warning(trial <- candidate_run(dir, input, forms), "isotope_dtxsid")
  expect_identical(trial$pending, prior$pending)
  expect_identical(trial$state$accepted_identity_state, prior$state$accepted_identity_state)
  z <- trial$state$candidate_evidence
  expect_identical(z$chain_candidate, paste0("DTXSID", 6000001:6000004))
  expect_identical(z$series_count, rep(1L, 4))
  expect_identical(z$formulation_count, rep(1L, 4))
  expect_identical(z$common_name[1], "C11-14 n-alkanes, mixed")
  expect_identical(z$common_name_provenance[1], "cas_linked")
  expect_identical(z$common_name_votes, rep(0L, 4))
  expect_identical(z$cas_score, prior$state$candidate_evidence$cas_score)
  expect_true(all(nchar(z$trade_name) < 1024L))
  expect_true(all(endsWith(z$trade_name, "...")))
  expect_true(all(is.na(z$review_first)))

  # A different source record from the same formulation must not inherit the series.
  input2 <- dplyr::bind_rows(
    input,
    tibble::tibble(source_pair_id = "water", chemical = "Fresh water", registry = "7789-20-0")
  )
  forms2 <- dplyr::bind_rows(
    forms,
    tibble::tibble(
      DTXSID = "DTXSID4051243",
      parent_col = c("PREFERRED_NAME", "CASRN", "SMILES"),
      values = c("Deuterium oxide", "7789-20-0", "[2H]O[2H]")
    )
  )
  extra <- dplyr::mutate(context[2, ], source_pair_id = "water")
  options(
    concert.formulation_context = dplyr::bind_rows(
      context,
      extra,
      dplyr::mutate(context[1:2, ], formulation_id = "incomplete")
    )
  )
  expect_warning(second <- candidate_run(dir, input2, forms2, headless = TRUE), "isotope_dtxsid")
  report <- second$candidate_evidence
  expect_identical(report$series_count, c(1L, 1L, 1L, 1L, 0L))
  expect_true(all(is.na(report$chain_candidate[c(1, 2, 5)])))
  options(
    concert.formulation_context = dplyr::mutate(
      context,
      trade_name = paste0(trade_name, c("Unrelated", rep("Product", 3)))
    )
  )
  expect_warning(mixed <- candidate_run(dir, input, forms, headless = TRUE), "isotope_dtxsid")
  expect_identical(mixed$candidate_evidence$series_count, rep(0L, 4))
})

test_that("shadow checks element requirements against discrete CAS forms without changing decisions", {
  input <- tibble::tibble(
    chemical = c("Amino Alkyl Phosphonic Acid", "Methylene Triamine", "Alkylene", "Amino", "Alkyl", "Amino"),
    registry = c("7664-38-2", "37971-36-1", "64-17-5", "7732-18-5", "7782-50-5", "107-21-1"),
    id = 1:6
  )
  forms <- tibble::tibble(
    DTXSID = rep(paste0("DTXSID", 7000001:7000006), each = 4),
    parent_col = rep(c("PREFERRED_NAME", "CASRN", "MOLECULAR_FORMULA", "SMILES"), 6),
    values = as.vector(rbind(
      c("Phosphoric acid", "2-Phosphono-1,2,4-butanetricarboxylic acid", "Ethanol", "Water", "Chlorine", "EG"),
      input$registry,
      c("H3O4P", "C7H11O9P", "C2H6O", "H2O", "Cl2", "C2H6O2"),
      c("OP(O)(O)=O", "OC(=O)CCC(CC(O)=O)(C(O)=O)P(O)(O)=O", "CCO", NA, "ClCl", "OCCO.*")
    ))
  )
  dir <- withr::local_tempdir()
  live <- candidate_run(dir, input, forms, enabled = FALSE)
  trial <- candidate_run(dir, input, forms)
  expect_identical(live$state$accepted_identity_state, trial$state$accepted_identity_state)
  expect_identical(live$pending, trial$pending)
  z <- trial$state$candidate_evidence
  expect_identical(z$original_row_id, c(1L, 2L, 5L))
  expect_identical(z$cas_missing_elements, c("C; N", "N", "C"))
  expect_true(all(is.na(z$review_first)))
})

test_that("shadow retains neutral acids for comparison without endorsing the exact salt", {
  input <- tibble::tibble(
    chemical = c("Phosphoric Acid Salt", "Phosphonic acid derivative", "Citric acid sodium salt", "Benzoic acid salt"),
    registry = c("7664-38-2", "7664-38-2", "6132-04-3", "65-85-0"),
    id = 1:4
  )
  forms <- tibble::tibble(
    DTXSID = rep(paste0("DTXSID", 8000001:8000003), each = 3),
    parent_col = rep(c("PREFERRED_NAME", "CASRN", "SMILES"), 3),
    values = as.vector(rbind(
      c("Phosphoric acid", "Citric acid", "Benzoic acid"),
      unique(input$registry),
      c("OP(O)(O)=O", "[Na+].OC(=O)CC(O)(CC([O-])=O)C(O)=O", NA_character_)
    ))
  )
  out <- candidate_run(withr::local_tempdir(), input, forms, headless = TRUE)$candidate_evidence
  expect_identical(out$original_row_id, 1:2)
  expect_identical(out$cas_parent_candidate, c("DTXSID8000001", NA_character_))
  expect_identical(out$cas_form_review, c("unspecified_salt", "family_mismatch"))
  expect_true(all(is.na(out$review_first)))
})

test_that("shadow flags joined ingredient text from the original cell without splitting it", {
  raw <- c(
    "Phosphobutane-Tricarboxylic AcidPhosphobutane-Tricarboxylic AcidGlycerinGlycerin",
    "EthanolWater",
    "GlycerinGlycerin",
    "Sodium chlorideSodium chlorite",
    "Ethylene glycolEthylene glycol",
    "WaterGlycerin",
    "PolyethyleneGlycolMonooleate",
    "ylang ylang oil",
    "AlcoholEthoxylate Surfactant",
    "Bis(HexaMethylene TriaminePenta(Methylene Phosphonic Acid))",
    "Sodium MetaborateTetrahydrate",
    "MonoethanolamineBorate",
    "SulfateCompound1",
    "Polyethylene glycol",
    "dimethylaminopropylamine",
    "CaCl2"
  )
  input <- tibble::tibble(
    chemical = raw,
    registry = replace(rep("64-17-5", length(raw)), 6, NA_character_),
    id = seq_along(raw)
  )
  forms <- tibble::tibble(
    DTXSID = "DTXSID9000001",
    parent_col = c("PREFERRED_NAME", "CASRN", "SMILES"),
    values = c("Ethanol", "64-17-5", "CCO")
  )
  trial <- candidate_run(withr::local_tempdir(), input, forms, headless = TRUE)
  out <- trial$candidate_evidence
  expect_identical(out$original_name, raw[1:6])
  expect_identical(out$joined_name, c("repeated", "joined", "repeated", "joined", "repeated", "joined"))
  expect_true(all(is.na(out$review_first)))
})
