test_that("chemical enclosures survive case, spacing and a second enclosure pass (#219)", {
  names <- c(
    "NITRILOTRIS (METHYLENE PHOSPHONIC ACID)",
    "nitrilotris (methylene phosphonic acid)",
    "NITRILOTRIS(METHYLENE PHOSPHONIC ACID)",
    "POLY (TETRAFLUOROETHYLENE)",
    "pOlY[TETRAFLUOROETHYLENE]",
    "4,4'-Methylene BiS [2-chloroaniline]",
    "TRIS (2-CHLOROISOPROPYL PHOSPHATE)",
    "Tetrakis (hydroxymethyl phosphonium)",
    "Compound [ETHYL ALCOHOL]"
  )
  input <- data.frame(name = rep(names, 3), other = rep(paste0(names, " (alias)"), 3))
  tags <- list(name = "Name", other = "Name")
  for (dedup in c(TRUE, FALSE)) {
    out <- run_cleaning_pipeline(input, tags, use_dedup = dedup)
    expect_identical(out$cleaned_data$name, input$name)
    expect_identical(out$cleaned_data$other, input$name)
    expect_true(all(is.na(out$cleaned_data$formula_extract_name)))
    expect_identical(out$cleaned_data$formula_extract_other, rep("alias", nrow(input)))
    expect_identical(sort(out$audit_trail$row_id), seq_len(nrow(input)))
    expect_true(all(out$audit_trail$field == "other"))
  }

  queries <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      queries <<- c(queries, query)
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = query, rank = 9L)
    },
    .package = "ComptoxR"
  )
  run_curation_pipeline(out$cleaned_data, tags)
  # Equivalent ASCII names share one request.
  expect_identical(queries, names[-2])
})

test_that("administrative text and aliases do not become nomenclature from incidental letters", {
  input <- data.frame(
    name = c(
      "Cannabis (alias)",
      "Polymer (STYLE A)",
      "Poly [ACS reagent]",
      "Compound (METHYL DENSITY)",
      "Acid(PFPeA)",
      "BIS [alias]",
      "Compound (9z)",
      "Compound [13c]"
    )
  )
  out <- run_cleaning_pipeline(input, list(name = "Name"))$cleaned_data
  expect_identical(out$name, c("Cannabis", "Polymer", "Poly", "Compound", "Acid", "BIS", "Compound", "Compound"))
  expect_identical(
    out$formula_extract_name,
    c("alias", "STYLE A", "ACS reagent", "METHYL DENSITY", "PFPeA", "alias", "9z", "13c")
  )
})

test_that("stacked annotations stabilize without exposing or erasing locanted stereochemistry (#219)", {
  stereo <- "9-Octadecenamide, N,N-bis(2-hydroxyethyl)-, (9Z)-"
  input <- data.frame(
    name = c(
      "Example (filler) (second) (third)",
      stereo,
      "Example [2R,3S] (alias)",
      "Example, (alias) (note)"
    )
  )
  tags <- list(name = "Name")
  first <- run_cleaning_pipeline(input, tags)$cleaned_data
  expect_identical(first$name, c("Example", stereo, "Example [2R,3S]", "Example"))
  expect_identical(first$formula_extract_name, c("third; second; filler", NA, "alias", "note; alias"))
  again <- run_cleaning_pipeline(first, tags)$cleaned_data
  expect_identical(again$name, first$name)
  expect_identical(again$formula_extract_name, first$formula_extract_name)
})

test_that("re-cleaning preserves distinct chiral and measurement warnings once", {
  input <- data.frame(name = "(R,S)-methadone (reference)", other = "Total copper", third = "Dissolved copper")
  tags <- list(name = "Name", other = "Name", third = "Name")
  first <- run_cleaning_pipeline(input, tags)$cleaned_data
  expect_identical(
    first$cleaning_flag,
    paste(
      "WARNING: measurement qualifier [total]",
      "WARNING: measurement qualifier [dissolved]",
      "WARNING: chiral designation",
      sep = "; "
    )
  )
  expect_identical(run_cleaning_pipeline(first, tags)$cleaned_data$cleaning_flag, first$cleaning_flag)
})

test_that("internal yl fragments retain the whole chemical name across case variants (#219)", {
  names <- c(
    "Hydrazobenzene (1,2-Diphenylhydrazine)",
    "Propanol, (2-methoxymethylethoxy)",
    "Polyacrylamide (co-Acrylic Acid)",
    "Xylene [Dimethylbenzene]",
    "ABS (acrylonitrile butadiene styrene)",
    "Polyamide (nylon-6)"
  )
  input <- data.frame(name = c(names, toupper(names)))
  out <- run_cleaning_pipeline(input, list(name = "Name"))
  expect_identical(out$cleaned_data$name, input$name)
  expect_true(all(is.na(out$cleaned_data$formula_extract_name)))
  expect_false(any(out$audit_trail$step == "strip_terminal_enclosures"))
})

test_that("removing annotations exposes only disposable terminal punctuation (#219)", {
  stereo <- c("Diisooctyl ester, (Z,Z)-", "Sorbitan, tri-9-octadecenoate, (Z,Z,Z)-", "Compound, (9Z)-")
  input <- data.frame(name = c("Naphtha - unspecified, [annotation]", "AMPS Acrylate Copolymer* (Polymer)", stereo))
  tags <- list(name = "Name")
  refs <- list(strip_terms = data.frame(term = "unspecified", source = "app_default", active = TRUE))
  first <- run_cleaning_pipeline(input, tags, refs)$cleaned_data
  expect_identical(first$name, c("Naphtha", "AMPS Acrylate Copolymer", stereo))
  expect_identical(first$formula_extract_name, c("annotation", "Polymer", NA, NA, NA))
  expect_identical(run_cleaning_pipeline(first, tags, refs)$cleaned_data$name, first$name)
})

test_that("re-cleaning retains the multi-analyte warning exactly once (#219)", {
  input <- data.frame(name = "Zinc and Copper", cleaning_flag = "Prior warning")
  tags <- list(name = "Name")
  first <- run_cleaning_pipeline(input, tags)$cleaned_data
  expect_identical(first$cleaning_flag, "Prior warning; WARNING: potential multi-analyte")
  expect_identical(run_cleaning_pipeline(first, tags)$cleaned_data$cleaning_flag, first$cleaning_flag)
})
