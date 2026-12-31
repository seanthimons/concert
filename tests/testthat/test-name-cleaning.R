# Test file for name cleaning functions
# Tests for NAME-01 through NAME-04: parenthetical stripping, formula extraction,
# synonym splitting, quality adjective removal, salt references, and unspecified suffixes

# ==============================================================================
# NAME-01: strip_terminal_enclosures - parenthetical and bracket stripping
# ==============================================================================

test_that("strip_terminal_enclosures removes terminal parentheticals", {
  df <- tibble::tibble(
    chemical_name = c("Acetone (ACS reagent)", "Sodium chloride (NaCl)", "Water")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_enclosures(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "Acetone")
  expect_equal(cleaned$chemical_name[2], "Sodium chloride")
  expect_equal(cleaned$chemical_name[3], "Water")
})

test_that("strip_terminal_enclosures removes terminal brackets", {
  df <- tibble::tibble(
    chemical_name = c("Sodium chloride [food grade]", "Water [purified]")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_enclosures(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "Sodium chloride")
  expect_equal(cleaned$chemical_name[2], "Water")
})

test_that("strip_terminal_enclosures preserves parentheticals containing 'yl'", {
  df <- tibble::tibble(
    chemical_name = c("dimethyl (methyl)", "ethanol (ethyl alcohol)")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_enclosures(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "dimethyl (methyl)")
  expect_equal(cleaned$chemical_name[2], "ethanol (ethyl alcohol)")
})

test_that("strip_terminal_enclosures removes 'yl' parentheticals with exception words", {
  df <- tibble::tibble(
    chemical_name = c("compound (high density)", "polymer (probably crosslinked)")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_enclosures(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "compound")
  expect_equal(cleaned$chemical_name[2], "polymer")
})

test_that("strip_terminal_enclosures preserves non-terminal parentheticals", {
  df <- tibble::tibble(
    chemical_name = c("mid (paren) text", "compound (a) with (b) end")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_enclosures(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "mid (paren) text")
  expect_equal(cleaned$chemical_name[2], "compound (a) with (b) end")
})

test_that("strip_terminal_enclosures handles NA gracefully", {
  df <- tibble::tibble(
    chemical_name = c("Acetone", NA_character_, "Water")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_enclosures(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "Acetone")
  expect_true(is.na(cleaned$chemical_name[2]))
  expect_equal(cleaned$chemical_name[3], "Water")
})

test_that("strip_terminal_enclosures handles text with no parentheticals", {
  df <- tibble::tibble(
    chemical_name = c("no parens at all", "another clean name")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_enclosures(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "no parens at all")
  expect_equal(cleaned$chemical_name[2], "another clean name")
})

# ==============================================================================
# NAME-02: Formula extraction preserved
# ==============================================================================

test_that("strip_terminal_enclosures preserves stripped content in formula_extract column", {
  df <- tibble::tibble(
    chemical_name = c("Sodium chloride (NaCl)", "Acetone (ACS reagent)", "Water")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_enclosures(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_true("formula_extract_chemical_name" %in% names(cleaned))
  expect_equal(cleaned$formula_extract_chemical_name[1], "NaCl")
  expect_equal(cleaned$formula_extract_chemical_name[2], "ACS reagent")
  expect_true(is.na(cleaned$formula_extract_chemical_name[3]))
})

test_that("strip_terminal_enclosures returns audit trail for stripping", {
  df <- tibble::tibble(
    chemical_name = c("Acetone (ACS reagent)", "Water")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_enclosures(df, names(tag_map)[tag_map == "Name"])
  audit <- result$audit_trail

  expect_s3_class(audit, "tbl_df")
  expect_named(audit, c("row_id", "field", "step", "original_value", "new_value", "reason"))
  expect_gt(nrow(audit), 0)
})

# ==============================================================================
# NAME-03: split_synonyms - semicolon splitting, commas never split
# ==============================================================================

test_that("split_synonyms splits semicolon-separated synonyms with three parts", {
  df <- tibble::tibble(
    original_row_id = 1L,
    chemical_name = "xylene; dimethylbenzene; xylol"
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  expect_equal(nrow(cleaned), 3)
  expect_equal(cleaned$chemical_name[1], "xylene")
  expect_equal(cleaned$chemical_name[2], "dimethylbenzene")
  expect_equal(cleaned$chemical_name[3], "xylol")
})

test_that("split_synonyms splits semicolon-separated synonyms", {
  df <- tibble::tibble(
    original_row_id = 1L,
    chemical_name = "acetone; dimethyl ketone"
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  expect_equal(nrow(cleaned), 2)
  expect_equal(cleaned$chemical_name[1], "acetone")
  expect_equal(cleaned$chemical_name[2], "dimethyl ketone")
})

test_that("split_synonyms protects IUPAC digit-comma-digit patterns", {
  df <- tibble::tibble(
    original_row_id = c(1L, 2L, 3L),
    chemical_name = c("butane, 2,2-dimethyl", "1,4-Dioxane", "2,4-dichlorophenol")
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  # Row 1 is IUPAC inverted name - should NOT split
  expect_equal(nrow(cleaned), 3) # 3 rows stay 3 rows
  expect_equal(cleaned$chemical_name[1], "butane, 2,2-dimethyl")
  expect_equal(cleaned$chemical_name[2], "1,4-Dioxane")
  expect_equal(cleaned$chemical_name[3], "2,4-dichlorophenol")
})

test_that("split_synonyms tracks original_row_id for synonym rows", {
  df <- tibble::tibble(
    original_row_id = 1L,
    chemical_name = "xylene; dimethylbenzene"
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  expect_equal(nrow(cleaned), 2)
  expect_equal(cleaned$original_row_id[1], 1)
  expect_equal(cleaned$original_row_id[2], 1)
})

test_that("split_synonyms sets CAS columns to NA for synonym rows", {
  df <- tibble::tibble(
    original_row_id = 1L,
    cas_number = NA_character_,
    chemical_name = "acetone; dimethyl ketone"
  )
  tag_map <- list(cas_number = "CASRN", chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  expect_equal(nrow(cleaned), 2)
  expect_true(is.na(cleaned$cas_number[2])) # Synonym row gets NA
})

test_that("split_synonyms adds synonym_count and synonym_index columns", {
  df <- tibble::tibble(
    original_row_id = 1L,
    chemical_name = "xylene; dimethylbenzene; xylol"
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  expect_true("synonym_count" %in% names(cleaned))
  expect_true("synonym_index" %in% names(cleaned))
  expect_equal(cleaned$synonym_count[1], 3)
  expect_equal(cleaned$synonym_index[1], 1)
  expect_equal(cleaned$synonym_index[2], 2)
  expect_equal(cleaned$synonym_index[3], 3)
})

test_that("split_synonyms never splits rows that carry a CASRN", {
  df <- tibble::tibble(
    original_row_id = 1:7,
    cas = c("68783-36-8", "481-96-9", "70892-10-3", "1190-28-9", "24539-56-8", "84852-15-3", "9003-42-3"),
    name = c(
      "FATTY ACIDS, C16-22, LITHIUM SALTS",
      "17-Hydroxyestra-1(10),2,4-trien-3-yl hydrogen sulfate",
      "Fuel oil, no. 1",
      "Succinic acid, mercapto-, O,O-dimethyl phosphorodithioate",
      "1,2-Benzenedicarboxylic acid, monopentyl ester",
      "4-Nonylphenol, branched",
      "2-Propenoic acid, 2-methyl-, ethyl ester, homopolymer"
    )
  )
  tag_map <- list(cas = "CASRN", name = "Name")

  out <- split_synonyms(df, "name", tag_map)$cleaned_data

  expect_equal(nrow(out), 7)
  expect_equal(out$name, df$name)
  expect_equal(out$synonym_count, rep(1L, 7))
})

test_that("split_synonyms keeps CAS-less IUPAC and registry names intact", {
  df <- tibble::tibble(
    original_row_id = 1:8,
    cas = NA_character_,
    name = c(
      "FATTY ACIDS, C16-22, LITHIUM SALTS",
      "17-Hydroxyestra-1(10),2,4-trien-3-yl hydrogen sulfate",
      "Fuel oil, no. 1",
      "Succinic acid, mercapto-, O,O-dimethyl phosphorodithioate",
      "1,2-Benzenedicarboxylic acid, monopentyl ester",
      "4-Nonylphenol, branched",
      "2-Propenoic acid, 2-methyl-, ethyl ester, homopolymer",
      "Cephalosporins (not including cephapirin) in cattle, swine, chickens, or turkeys"
    )
  )
  tag_map <- list(cas = "CASRN", name = "Name")

  out <- split_synonyms(df, "name", tag_map)$cleaned_data

  expect_equal(nrow(out), 8)
  expect_equal(out$name, df$name)
})

test_that("split_synonyms never splits on commas: registry, regulatory, and prose names", {
  # Every CAS-less comma name seen in curated datasets (SSWQS, UAT, treatment
  # pilot) is one chemical or prose. None is a synonym list.
  names <- c(
    "[Dideuterio-(2,3,4,5,6-pentadeuteriophenyl)methyl]-dimethyl-octadecylazanium, chloride",
    "¹³C₂, D4-Sodium 1H,1H,2H,2H-Perfluoro-1-octanesulfonate (6:2 FTS)",
    "Cyclohexane-1,2-dicarboxylic acid, mono(hydroxy-isononyl) ester",
    "2-propanol, 1-(2-butoxy-1-methylethoxy)-",
    "gases, total dissolved",
    "nitrosodimethylamine, n",
    "aluminum, ionic",
    "phosphorus, elemental",
    "phenols, total chlorinated",
    "conductance, specific",
    "polychlorinated biphenyls, total",
    "endosulfan, ii",
    "oils, fats, and grease",
    "chlorine, residual",
    "glyphosate, isopropylamine salt",
    "hexachlorocyclohexane, technical",
    "Mercury, inorg.",
    "PP, Unspecified",
    "Oral contraceptives, combined",
    "Salted fish, Chinese-style",
    "Hydrocarbons, C11-C13, isoalkanes, <2% aromatics",
    "ammonia, anhydrous",
    "Fatty Acids, Tallow, Sodium Salts"
  )
  df <- tibble::tibble(original_row_id = seq_along(names), cas = NA_character_, name = names)
  tag_map <- list(cas = "CASRN", name = "Name")

  out <- split_synonyms(df, "name", tag_map)$cleaned_data

  expect_equal(nrow(out), length(names))
  expect_equal(out$name, names)
  expect_equal(out$synonym_count, rep(1L, length(names)))
})

test_that("split_synonyms keeps a semicolon inside one name when a fragment is implausible", {
  df <- tibble::tibble(
    original_row_id = 1:2,
    cas = NA_character_,
    name = c("hexa chlorocyclohexane (gamma bhc; lindane)", "2-Propenoic acid; 2-methyl-")
  )
  tag_map <- list(cas = "CASRN", name = "Name")

  out <- split_synonyms(df, "name", tag_map)$cleaned_data

  expect_equal(out$name, df$name)
})

test_that("run_cleaning_pipeline mask synonyms = FALSE skips splitting", {
  df <- tibble::tibble(
    cas = NA_character_,
    name = "xylene; dimethylbenzene; xylol"
  )
  tag_map <- list(cas = "CASRN", name = "Name")

  on_out <- run_cleaning_pipeline(df, tag_map)$cleaned_data
  off_out <- run_cleaning_pipeline(df, tag_map, mask = list(synonyms = FALSE))$cleaned_data

  expect_equal(nrow(on_out), 3)
  expect_equal(nrow(off_out), 1)
  expect_equal(off_out$name, "xylene; dimethylbenzene; xylol")
})

test_that("precheck_split_synonyms counts only CAS-less delimited names", {
  df <- tibble::tibble(
    cas = c("67-64-1", NA, NA, NA),
    name = c("acetone; dimethyl ketone", "xylene; xylol", "benzene", "abcd; efgh")
  )
  tag_map <- list(cas = "CASRN", name = "Name")

  check <- precheck_split_synonyms(df, "name", tag_map)
  expect_true(check$should_run)
  expect_equal(check$est_changes, 2L)
})

test_that("split_synonyms removes empty strings after split", {
  df <- tibble::tibble(
    original_row_id = 1L,
    chemical_name = "acetone; ; water"
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  expect_equal(nrow(cleaned), 2) # Empty string removed
  expect_equal(cleaned$chemical_name[1], "acetone")
  expect_equal(cleaned$chemical_name[2], "water")
})

test_that("split_synonyms handles single names without splitting", {
  df <- tibble::tibble(
    original_row_id = 1L,
    chemical_name = "acetone"
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  expect_equal(nrow(cleaned), 1)
  expect_equal(cleaned$chemical_name[1], "acetone")
})

test_that("split_synonyms returns audit trail with split information", {
  df <- tibble::tibble(
    original_row_id = 1L,
    chemical_name = "xylene; dimethylbenzene"
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  audit <- result$audit_trail

  expect_s3_class(audit, "tbl_df")
  expect_gt(nrow(audit), 0)
})

test_that("split_synonyms protects letter-comma-letter IUPAC patterns", {
  df <- tibble::tibble(
    original_row_id = c(1L, 2L, 3L),
    chemical_name = c("N,N-Dimethylformamide", "O,O-Diethyl phosphorothioate", "S,S-Dimethyl dithiocarbonate")
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  # All should remain unsplit (1 row each)
  expect_equal(nrow(cleaned), 3)
  expect_equal(cleaned$chemical_name[1], "N,N-Dimethylformamide")
  expect_equal(cleaned$chemical_name[2], "O,O-Diethyl phosphorothioate")
  expect_equal(cleaned$chemical_name[3], "S,S-Dimethyl dithiocarbonate")

  # All should have synonym_count = 1 (not split)
  expect_equal(cleaned$synonym_count[1], 1)
  expect_equal(cleaned$synonym_count[2], 1)
  expect_equal(cleaned$synonym_count[3], 1)
})

test_that("split_synonyms still splits semicolon-separated names", {
  df <- tibble::tibble(
    original_row_id = 1L,
    chemical_name = "xylene; dimethylbenzene"
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  # Should split into 2 rows
  expect_equal(nrow(cleaned), 2)
  expect_equal(cleaned$chemical_name[1], "xylene")
  expect_equal(cleaned$chemical_name[2], "dimethylbenzene")
})

test_that("split_synonyms protects multi-locant IUPAC patterns (3+ locants)", {
  df <- tibble::tibble(
    original_row_id = c(1L, 2L, 3L, 4L, 5L),
    chemical_name = c(
      "2,4,6-trichlorophenol",
      "1,2,3,4,5,6-hexachlorocyclohexane",
      "butane, 2,4,6-trimethyl",
      "acetone, 2,4-dinitrophenylhydrazone",
      "xylene; toluene"
    )
  )
  tag_map <- list(chemical_name = "Name")

  result <- split_synonyms(df, names(tag_map)[tag_map == "Name"], tag_map)
  cleaned <- result$cleaned_data

  # Row 1: multi-locant — must NOT split
  row1 <- cleaned[cleaned$original_row_id == 1L, ]
  expect_equal(nrow(row1), 1)
  expect_equal(row1$chemical_name, "2,4,6-trichlorophenol")

  # Row 2: 6-locant chain — must NOT split
  row2 <- cleaned[cleaned$original_row_id == 2L, ]
  expect_equal(nrow(row2), 1)
  expect_equal(row2$chemical_name, "1,2,3,4,5,6-hexachlorocyclohexane")

  # Row 3: inverted name + multi-locant — must NOT split
  row3 <- cleaned[cleaned$original_row_id == 3L, ]
  expect_equal(nrow(row3), 1)
  expect_equal(row3$chemical_name, "butane, 2,4,6-trimethyl")

  # Row 4: inverted name + locant — Step 2 inverted-name protection prevents split
  # "acetone, 2,4-dinitrophenylhydrazone" has ", digit" pattern — treated as inverted name
  row4 <- cleaned[cleaned$original_row_id == 4L, ]
  expect_equal(nrow(row4), 1)
  expect_equal(row4$chemical_name, "acetone, 2,4-dinitrophenylhydrazone")

  # Protected rows keep single-synonym metadata, not just a single row
  expect_equal(cleaned$synonym_count[cleaned$original_row_id %in% 1:4], rep(1L, 4))

  # Row 5: semicolon synonyms — SHOULD split into 2
  row5 <- cleaned[cleaned$original_row_id == 5L, ]
  expect_equal(nrow(row5), 2)
  expect_equal(row5$chemical_name[1], "xylene")
  expect_equal(row5$chemical_name[2], "toluene")
})

test_that("split_synonyms protects primed IUPAC locants", {
  chemical_name <- "2,2',3,4,4',5'-Hexabromodiphenyl Ether"
  df <- tibble::tibble(original_row_id = 1L, chemical_name = chemical_name)

  result <- split_synonyms(df, "chemical_name", list(chemical_name = "Name"))

  expect_equal(result$cleaned_data$chemical_name, chemical_name)
})

# ==============================================================================
# NAME-04: strip_quality_adjectives
# ==============================================================================

test_that("strip_quality_adjectives removes quality words", {
  df <- tibble::tibble(
    chemical_name = c("technical grade ethanol", "purified water", "pure acetone")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_quality_adjectives(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "ethanol")
  expect_equal(cleaned$chemical_name[2], "water")
  expect_equal(cleaned$chemical_name[3], "acetone")
})

test_that("strip_quality_adjectives preserves descriptions and removes complete purity labels", {
  df <- tibble::tibble(
    chemical_name = c("purification reagent", "tech grade solvent", "purified acetone")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_quality_adjectives(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "purification reagent")
  expect_equal(cleaned$chemical_name[2], "solvent")
  expect_equal(cleaned$chemical_name[3], "acetone")
})

test_that("strip_quality_adjectives preserves Technetium isotope names", {
  df <- tibble::tibble(
    chemical_name = c("Technetium-99", "technical grade ethanol", "tech grade solvent")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_quality_adjectives(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "Technetium-99")
  expect_equal(cleaned$chemical_name[2], "ethanol")
  expect_equal(cleaned$chemical_name[3], "solvent")
  expect_false(any(result$audit_trail$original_value == "Technetium-99"))
})

test_that("strip_quality_adjectives preserves percentage qualifiers", {
  df <- tibble::tibble(
    chemical_name = c("Acetone, 99.5% pure", "Ethanol 95%")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_quality_adjectives(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "Acetone, 99.5%")
  expect_equal(cleaned$chemical_name[2], "Ethanol 95%")
})

test_that("strip_quality_adjectives returns audit trail", {
  df <- tibble::tibble(
    chemical_name = c("pure acetone", "water")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_quality_adjectives(df, names(tag_map)[tag_map == "Name"])
  audit <- result$audit_trail

  expect_s3_class(audit, "tbl_df")
  expect_gt(nrow(audit), 0)
  expect_true(all(audit$step == "strip_quality_adjectives"))
})

# ==============================================================================
# NAME-04: strip_salt_references
# ==============================================================================

test_that("strip_salt_references removes salt patterns", {
  df <- tibble::tibble(
    chemical_name = c("lead and its salts", "mercury and its inorganic salts")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_salt_references(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "lead")
  expect_equal(cleaned$chemical_name[2], "mercury")
})

test_that("strip_salt_references handles case insensitivity", {
  df <- tibble::tibble(
    chemical_name = c("Lead And Its Salts", "MERCURY AND ITS SALTS")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_salt_references(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "Lead")
  expect_equal(cleaned$chemical_name[2], "MERCURY")
})

test_that("strip_salt_references returns audit trail", {
  df <- tibble::tibble(
    chemical_name = c("lead and its salts", "acetone")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_salt_references(df, names(tag_map)[tag_map == "Name"])
  audit <- result$audit_trail

  expect_s3_class(audit, "tbl_df")
  expect_gt(nrow(audit), 0)
  expect_true(all(audit$step == "strip_salt_references"))
})

# ==============================================================================
# NAME-04: strip_terminal_unspecified
# ==============================================================================

test_that("strip_terminal_unspecified removes unspecified suffixes", {
  df <- tibble::tibble(
    chemical_name = c("compound, unspecified", "chemical - unspecified", "substance; unspecified")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_unspecified(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "compound")
  expect_equal(cleaned$chemical_name[2], "chemical")
  expect_equal(cleaned$chemical_name[3], "substance")
})

test_that("strip_terminal_unspecified handles case insensitivity", {
  df <- tibble::tibble(
    chemical_name = c("compound, UNSPECIFIED", "chemical - Unspecified")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_unspecified(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "compound")
  expect_equal(cleaned$chemical_name[2], "chemical")
})

test_that("strip_terminal_unspecified does not remove mid-string 'unspecified'", {
  df <- tibble::tibble(
    chemical_name = c("unspecified compound test", "test unspecified test")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_unspecified(df, names(tag_map)[tag_map == "Name"])
  cleaned <- result$cleaned_data

  # Should only remove terminal, not mid-string
  expect_equal(cleaned$chemical_name[1], "unspecified compound test")
  expect_equal(cleaned$chemical_name[2], "test unspecified test")
})

test_that("strip_terminal_unspecified returns audit trail", {
  df <- tibble::tibble(
    chemical_name = c("compound, unspecified", "acetone")
  )
  tag_map <- list(chemical_name = "Name")

  result <- strip_terminal_unspecified(df, names(tag_map)[tag_map == "Name"])
  audit <- result$audit_trail

  expect_s3_class(audit, "tbl_df")
  expect_gt(nrow(audit), 0)
  expect_true(all(audit$step == "strip_terminal_unspecified"))
})

# ==============================================================================
# Pipeline integration
# ==============================================================================

test_that("run_cleaning_pipeline with Name columns runs name cleaning steps", {
  df <- tibble::tibble(
    cas_number = "67-64-1",
    chemical_name = "Acetone (ACS reagent), pure"
  )
  tag_map <- list(cas_number = "CASRN", chemical_name = "Name")

  result <- run_cleaning_pipeline(df, tag_map)
  cleaned <- result$cleaned_data

  # Should have stripped parenthetical and quality adjective
  expect_equal(cleaned$chemical_name, "Acetone")

  # Should have formula_extract column
  expect_true("formula_extract_chemical_name" %in% names(cleaned))
  expect_equal(cleaned$formula_extract_chemical_name, "ACS reagent")
})

test_that("run_cleaning_pipeline processes name cleaning in correct order", {
  df <- tibble::tibble(
    cas_number = NA_character_,
    chemical_name = "technical grade ethanol (95%), unspecified"
  )
  tag_map <- list(cas_number = "CASRN", chemical_name = "Name")

  result <- run_cleaning_pipeline(df, tag_map)
  cleaned <- result$cleaned_data

  # After all name cleaning steps
  expect_equal(cleaned$chemical_name, "ethanol (95%)")
})

test_that("run_cleaning_pipeline synonym splitting happens last", {
  df <- tibble::tibble(
    original_row_id = 1L,
    cas_number = NA_character_,
    chemical_name = "acetone (pure); dimethyl ketone"
  )
  tag_map <- list(cas_number = "CASRN", chemical_name = "Name")

  result <- run_cleaning_pipeline(df, tag_map)
  cleaned <- result$cleaned_data

  # Should have 2 rows after split
  expect_equal(nrow(cleaned), 2)

  # Primary name should have cleaned parenthetical and quality first
  expect_equal(cleaned$chemical_name[1], "acetone")
  expect_equal(cleaned$chemical_name[2], "dimethyl ketone")
})

test_that("run_cleaning_pipeline skips name cleaning when no Name columns", {
  df <- tibble::tibble(
    cas_number = "67-64-1",
    description = "test (with parens)"
  )
  tag_map <- list(cas_number = "CASRN", description = "Other")

  result <- run_cleaning_pipeline(df, tag_map)
  cleaned <- result$cleaned_data

  # Should NOT strip parentheticals from non-Name column
  expect_equal(cleaned$description, "test (with parens)")

  # Should NOT have formula_extract columns
  expect_false(any(grepl("formula_extract", names(cleaned))))
})

test_that("run_cleaning_pipeline removes rows with no name and no CAS", {
  df <- tibble::tibble(
    cas_number = c("67-64-1", "108-88-3", NA),
    chemical_name = c("Acetone", "pure", "pure") # Rows 2-3 become empty after stripping
  )
  tag_map <- list(cas_number = "CASRN", chemical_name = "Name")

  result <- run_cleaning_pipeline(df, tag_map)
  cleaned <- result$cleaned_data

  # Row 2 keeps its CAS for CAS search; row 3 has no identifier left
  expect_equal(cleaned$original_row_id, 1:2)
})

test_that("run_cleaning_pipeline includes all name cleaning steps in audit trail", {
  df <- tibble::tibble(
    cas_number = "67-64-1",
    chemical_name = "Acetone (ACS reagent), pure, unspecified"
  )
  tag_map <- list(cas_number = "CASRN", chemical_name = "Name")

  result <- run_cleaning_pipeline(df, tag_map)
  audit <- result$audit_trail

  # Should have entries from name cleaning steps
  steps <- unique(audit$step)
  expect_true("strip_terminal_enclosures" %in% steps)
  expect_true("strip_quality_adjectives" %in% steps)
  expect_true("strip_terminal_unspecified" %in% steps)
})

# ==============================================================================
# ROMAN-01/ROMAN-02: Roman numeral oxidation state protection
# ==============================================================================

test_that("strip_terminal_enclosures preserves terminal roman numeral oxidation states", {
  df <- tibble::tibble(
    chemical_name = c(
      "chromium (III)",
      "chromium (iii)",
      "Copper (II)",
      "Iron (IV)",
      "Manganese (VII)"
    )
  )
  result <- strip_terminal_enclosures(df, "chemical_name")
  cleaned <- result$cleaned_data

  # All should be unchanged — roman numerals are chemical identity
  expect_equal(cleaned$chemical_name[1], "chromium (III)")
  expect_equal(cleaned$chemical_name[2], "chromium (iii)")
  expect_equal(cleaned$chemical_name[3], "Copper (II)")
  expect_equal(cleaned$chemical_name[4], "Iron (IV)")
  expect_equal(cleaned$chemical_name[5], "Manganese (VII)")

  # formula_extract should be NA for all (nothing extracted)
  expect_true(all(is.na(cleaned$formula_extract_chemical_name)))
})

test_that("strip_terminal_enclosures preserves every oxidation state I-IX, including bare V (#23)", {
  numerals <- c("I", "II", "III", "IV", "V", "VI", "VII", "VIII", "IX")
  names_in <- paste0("chromium (", numerals, ")")
  result <- strip_terminal_enclosures(tibble::tibble(chemical_name = names_in), "chemical_name")

  expect_equal(result$cleaned_data$chemical_name, names_in)
  expect_false("cleaning_flag" %in% names(result$cleaned_data))
})

test_that("strip_terminal_enclosures preserves zero and negative oxidation states", {
  names_in <- c(
    "pentacarbonyliron (0)",
    "nickel(0)",
    "sodium pentacarbonylmanganate(-I)",
    "sodium tetracarbonylferrate(-II)",
    "tetracarbonylferrate (\u2212II)", # U+2212 minus sign, as printed by IUPAC
    "carbonylchromate(-IV)"
  )
  result <- strip_terminal_enclosures(tibble::tibble(chemical_name = names_in), "chemical_name")

  expect_equal(result$cleaned_data$chemical_name, names_in)
})

test_that("strip_terminal_enclosures does not protect X and above (no such oxidation state)", {
  names_in <- c("chromium (X)", "chromium (XI)", "chromium (XII)", "chromium (XIII)", "chromium(XIII)", "chromium (-V)")
  result <- strip_terminal_enclosures(tibble::tibble(chemical_name = names_in), "chemical_name")
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name, rep("chromium", 6))
  expect_equal(cleaned$formula_extract_chemical_name, c("X", "XI", "XII", "XIII", "XIII", "-V"))
})

test_that("strip_terminal_enclosures keeps element+numeral and charge-number forms", {
  names_in <- c("Some compound (Fe II)", "Some compound (Cr VI)", "iron (2+)", "chloride (1-)")
  result <- strip_terminal_enclosures(tibble::tibble(chemical_name = names_in), "chemical_name")

  expect_equal(result$cleaned_data$chemical_name, names_in)
})

test_that("strip_terminal_enclosures keeps lowercase oxidation states but flags them for QC", {
  df <- tibble::tibble(
    chemical_name = c("chromium (iii)", "iron(ii)", "manganese [vii]", "Iron (III)", "Acetone (ACS reagent)")
  )
  result <- strip_terminal_enclosures(df, "chemical_name")
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name, c("chromium (iii)", "iron(ii)", "manganese [vii]", "Iron (III)", "Acetone"))
  expect_equal(
    cleaned$cleaning_flag,
    c(rep(ROMAN_CASE_QC_FLAG, 3), NA_character_, NA_character_)
  )
})

test_that("roman QC flag appends to existing flags and is not duplicated on re-run", {
  df <- tibble::tibble(
    chemical_name = c("chromium (iii)", "iron (ii)"),
    cleaning_flag = c(NA_character_, "WARNING: chiral designation")
  )
  once <- strip_terminal_enclosures(df, "chemical_name")$cleaned_data
  twice <- strip_terminal_enclosures(once, "chemical_name")$cleaned_data

  expected <- c(ROMAN_CASE_QC_FLAG, paste0("WARNING: chiral designation; ", ROMAN_CASE_QC_FLAG))
  expect_equal(once$cleaning_flag, expected)
  expect_equal(twice$cleaning_flag, expected)
})

test_that("strip_terminal_enclosures handles real DSSTox names with roman, zero, negative and charge enclosures", {
  # Sampled from DSSTox PREFERRED_NAME/IDENTIFIER (2025-12 release) terminal enclosures.
  kept <- c(
    "Potassium tetranitroplatinate(II)",
    "Hexacyanocobaltate(III)",
    "Tetraazidolead(IV)",
    "Diiodoisopropylantimony(V)",
    "Sodium vanadate(V)",
    "Lead molybdate(VI)",
    "Chloro(dimethyl sulfide)gold(I)",
    "copper(0)",
    "Hydrogen pentacarbonylmanganate(-I)",
    "Sodium tetracarbonylferrate(-II)",
    "Phosphorus(III) sulfide(IV)",
    "(2-Oxopropyl)pentafluorosulfur(VI)",
    "Nikkomycin S(X)",
    # Roman metabolite/isomer labels: kept, they distinguish substances
    "Defluorinated flutriafol (I)",
    "Defluorinated flutriafol (II)",
    "480M26 (III)",
    "Myxol (II)",
    # Charge numbers
    "chromium (+3)",
    "Iron (Fe 2+)",
    "Ferrous ammonium sulfate (Fe +2)",
    "chromium ion (cr 3+)"
  )
  kept_flagged <- c(
    "chromium (vi)",
    "copper oxide (i)",
    "barium chromate (vi)",
    "iron (iii) hexacyanoferrate (ii)",
    "chromium oxide (cr ii)",
    "vanadium(v)",
    # Reporting basis, not an oxidation state; kept, flag label is imprecise
    "Vanadium, dissolved (as V)"
  )
  stripped <- c(
    "2,3-Dihydroxypropanoic acid calcium salt (2:1), hydrate (x)" = "2,3-Dihydroxypropanoic acid calcium salt (2:1), hydrate",
    "Nifedipine (MW 346)" = "Nifedipine",
    "Polyvinylpyrrolidone (E 1201)" = "Polyvinylpyrrolidone"
  )

  names_in <- c(kept, kept_flagged, names(stripped))
  cleaned <- strip_terminal_enclosures(tibble::tibble(chemical_name = names_in), "chemical_name")$cleaned_data

  expect_equal(cleaned$chemical_name, c(kept, kept_flagged, unname(stripped)))
  expect_equal(
    cleaned$cleaning_flag,
    c(
      rep(NA_character_, length(kept)),
      rep(ROMAN_CASE_QC_FLAG, length(kept_flagged)),
      rep(NA_character_, length(stripped))
    )
  )
})

test_that("run_cleaning_pipeline keeps oxidation states end to end and surfaces the lowercase QC flag", {
  df <- tibble::tibble(
    chemical_name = c("chromium (VI)", "chromium (iii)", "nickel(0)", "chromium (XII)"),
    cas_number = NA_character_
  )
  result <- run_cleaning_pipeline(df, tag_map = list(chemical_name = "Name", cas_number = "CASRN"))
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name, c("chromium (VI)", "chromium (iii)", "nickel(0)", "chromium"))
  expect_equal(grepl(ROMAN_CASE_QC_FLAG, cleaned$cleaning_flag, fixed = TRUE), c(FALSE, TRUE, FALSE, FALSE))
})

test_that("strip_terminal_enclosures preserves roman numerals with no space before the paren", {
  df <- tibble::tibble(chemical_name = c("chromium(III)", "iron(ii)", "Manganese(VII)"))
  result <- strip_terminal_enclosures(df, "chemical_name")
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name, c("chromium(III)", "iron(ii)", "Manganese(VII)"))
  expect_true(all(is.na(cleaned$formula_extract_chemical_name)))
})

test_that("strip_terminal_enclosures preserves element+numeral roman forms", {
  df <- tibble::tibble(
    chemical_name = c(
      "Chromium (Cr III) complex", # non-terminal, won't match terminal regex anyway
      "Some compound (Fe II)" # terminal element+numeral
    )
  )
  result <- strip_terminal_enclosures(df, "chemical_name")
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "Chromium (Cr III) complex")
  expect_equal(cleaned$chemical_name[2], "Some compound (Fe II)")
})

test_that("strip_terminal_enclosures preserves roman numerals in brackets", {
  df <- tibble::tibble(
    chemical_name = c("chromium [III]", "Iron [VI]")
  )
  result <- strip_terminal_enclosures(df, "chemical_name")
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "chromium [III]")
  expect_equal(cleaned$chemical_name[2], "Iron [VI]")
})

test_that("strip_terminal_enclosures still strips non-roman parentheticals (regression)", {
  df <- tibble::tibble(
    chemical_name = c(
      "Acetone (ACS reagent)",
      "Sodium chloride (NaCl)",
      "Benzene (analytical grade)"
    )
  )
  result <- strip_terminal_enclosures(df, "chemical_name")
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "Acetone")
  expect_equal(cleaned$chemical_name[2], "Sodium chloride")
  expect_equal(cleaned$chemical_name[3], "Benzene")
})

# ==============================================================================
# STRIP-REF: strip_reference_terms
# ==============================================================================

test_that("strip_reference_terms removes plain terms with word boundaries", {
  df <- tibble::tibble(
    chemical_name = c("pure acetone", "technical ethanol", "reagent grade benzene")
  )
  terms <- tibble::tibble(
    term = c("pure", "technical", "reagent grade"),
    source = "user",
    active = TRUE
  )

  result <- strip_reference_terms(df, "chemical_name", terms)
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "acetone")
  expect_equal(cleaned$chemical_name[2], "ethanol")
  expect_equal(cleaned$chemical_name[3], "benzene")
})

test_that("strip_reference_terms applies regex terms as-is", {
  df <- tibble::tibble(
    chemical_name = c("acetone 99%", "ethanol ACS+", "benzene extra")
  )
  terms <- tibble::tibble(
    term = c("\\d+%", "ACS\\+"),
    source = "user",
    active = TRUE
  )

  result <- strip_reference_terms(df, "chemical_name", terms)
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "acetone")
  expect_equal(cleaned$chemical_name[2], "ethanol")
  expect_equal(cleaned$chemical_name[3], "benzene extra")
})

test_that("strip_reference_terms honors explicit match_mode instead of regex-looking terms", {
  df <- tibble::tibble(
    chemical_name = c("acetone 99%", "ethanol ACS+", "benzene ACS+")
  )
  literal_terms <- tibble::tibble(
    term = c("\\d+%", "ACS\\+"),
    pattern = c("\\d+%", "ACS\\+"),
    match_mode = "literal_word",
    source = "user",
    active = TRUE
  )
  regex_terms <- tibble::tibble(
    term = c("\\d+%", "ACS\\+"),
    pattern = c("\\d+%", "ACS\\+"),
    match_mode = "regex",
    source = "user",
    active = TRUE
  )

  literal_result <- strip_reference_terms(df, "chemical_name", literal_terms)
  regex_result <- strip_reference_terms(df, "chemical_name", regex_terms)

  expect_equal(literal_result$cleaned_data$chemical_name, df$chemical_name)
  expect_equal(regex_result$cleaned_data$chemical_name, c("acetone", "ethanol", "benzene"))
})

test_that("strip_reference_terms skips inactive terms", {
  df <- tibble::tibble(
    chemical_name = c("pure acetone", "technical ethanol")
  )
  terms <- tibble::tibble(
    term = c("pure", "technical"),
    source = "user",
    active = c(TRUE, FALSE)
  )

  result <- strip_reference_terms(df, "chemical_name", terms)
  cleaned <- result$cleaned_data

  expect_equal(cleaned$chemical_name[1], "acetone")
  expect_equal(cleaned$chemical_name[2], "technical ethanol")
})

test_that("strip_reference_terms returns empty audit trail when no active terms", {
  df <- tibble::tibble(chemical_name = c("acetone"))
  terms <- tibble::tibble(term = "pure", source = "user", active = FALSE)

  result <- strip_reference_terms(df, "chemical_name", terms)

  expect_equal(result$cleaned_data$chemical_name[1], "acetone")
  expect_equal(nrow(result$audit_trail), 0)
  expect_true(all(c("row_id", "field", "step", "original_value", "new_value", "reason") %in% names(result$audit_trail)))
})

test_that("strip_reference_terms generates correct audit trail", {
  df <- tibble::tibble(
    chemical_name = c("pure acetone", "ethanol")
  )
  terms <- tibble::tibble(term = "pure", source = "user", active = TRUE)

  result <- strip_reference_terms(df, "chemical_name", terms)
  audit <- result$audit_trail

  # Only row 1 changed
  expect_equal(nrow(audit), 1)
  expect_equal(audit$row_id[1], 1L)
  expect_equal(audit$field[1], "chemical_name")
  expect_equal(audit$step[1], "strip_reference_terms")
  expect_equal(audit$original_value[1], "pure acetone")
  expect_equal(audit$new_value[1], "acetone")
})

test_that("strip_reference_terms word boundaries prevent partial matches", {
  df <- tibble::tibble(
    chemical_name = c("pureness test", "impure acetone", "pure acetone")
  )
  terms <- tibble::tibble(term = "pure", source = "user", active = TRUE)

  result <- strip_reference_terms(df, "chemical_name", terms)
  cleaned <- result$cleaned_data

  # "pure" inside "pureness" and "impure" should NOT be removed
  expect_equal(cleaned$chemical_name[1], "pureness test")
  expect_equal(cleaned$chemical_name[2], "impure acetone")
  expect_equal(cleaned$chemical_name[3], "acetone")
})
