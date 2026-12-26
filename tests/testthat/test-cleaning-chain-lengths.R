test_that("carbon chain lengths stay literal while isotope labels expand", {
  chains <- c("C12 fatty alcohol", "Alcohols, C-12-16 ethoxylated", "c-11 to c-14", "C 13 alcohol")
  labels <- c("C14", "C-13", "C14-labelled alcohol", "Carbon 12", "U234")
  df <- tibble::tibble(name = c(chains, labels))
  result <- expand_isotope_shortcodes(df, "name")
  expect_identical(
    result$cleaned_data$name,
    c(
      chains,
      "Carbon-14",
      "Carbon-13",
      "Carbon-14-labelled alcohol",
      "Carbon-12",
      "Uranium-234"
    )
  )
  expect_identical(result$audit_trail$row_id, 5:9)
})

test_that("multiple chain tokens and explicit labels keep their own meaning", {
  chains <- c(
    "Alcohols, C-12-C14, ethoxylated",
    "Alcohols, c11-14-iso-, c13-rich, ethoxylated",
    "C14 aplha olefin ethoxylate",
    "C-14 n-alkanes",
    "c12-c-14",
    "C14-iso-, C13-rich ethoxylated"
  )
  mixed <- c("C14-labelled C12 alcohol", "C14-LABELED alcohol", "C13-rich glucose", "C12 fatty alcohol + U234")
  result <- expand_isotope_shortcodes(tibble::tibble(name = c(chains, mixed)), "name")
  expect_identical(
    result$cleaned_data$name,
    c(
      chains,
      "Carbon-14-labelled C12 alcohol",
      "Carbon-14-LABELED alcohol",
      "Carbon-13-rich glucose",
      "C12 fatty alcohol + Uranium-234"
    )
  )
})

test_that("curate_headless keeps chain lengths separate from explicit labels in the same name", {
  input <- tempfile(fileext = ".csv")
  withr::defer(unlink(input))
  readr::write_csv(tibble::tibble(chemical = c("C14-labelled C12-C16 alkyl alcohol", "C12 fatty alcohol")), input)
  local_mocked_bindings(
    run_curation_pipeline = function(cleaned_data, merged_tags, ...) {
      cleaned_data$consensus_status <- "wqx"
      cleaned_data$consensus_dtxsid <- NA_character_
      list(results = cleaned_data, consensus_summary = tibble::tibble(status = "wqx", n = 2L))
    }
  )
  result <- curate_headless(
    input,
    NULL,
    list(chemical = "Name"),
    header_row = 1L,
    harmonize = FALSE,
    write_files = FALSE,
    verbose = FALSE
  )
  edits <- subset(result$audit_trail, step == "expand_isotope_shortcodes")
  expect_identical(edits$new_value, "Carbon-14-labelled C12-C16 alkyl alcohol")
  expect_identical(edits$row_id, 1L)
})

test_that("the pipeline preserves no-match columns, metastable isotopes, aliases and warning-only names", {
  lookup <- list(
    lookup = tibble::tibble(
      symbol = c("Y", "Cs"),
      mass = c("91m", "137"),
      element_name = c("Yttrium", "Caesium"),
      canonical = c("Yttrium-91m", "Caesium-137")
    ),
    elem_alt_names = c(cesium = "Caesium")
  )
  clean <- function(x) {
    run_cleaning_pipeline(
      tibble::tibble(name = x),
      list(name = "Name"),
      list(isotope_lookup = lookup),
      mask = list(names = FALSE, multi = FALSE, chiral = FALSE, truncated = FALSE)
    )
  }
  expect_false("cleaning_flag" %in% names(clean(c("water", NA_character_))$cleaned_data))
  result <- clean(c("y-91m", "cesium 137", "unat", NA_character_))
  expect_identical(result$cleaned_data$name, c("Yttrium-91m", "Caesium-137", "unat", NA_character_))
  expect_match(result$cleaned_data$cleaning_flag[3], "unresolvable isotope")
  expect_identical(result$audit_trail$row_id, 1:2)
})

test_that("chain lists preserve their bounds and isotope prefixes retain chemical locants", {
  chains <- c(
    "C12-C14 and C13 paraffins",
    "C12-C13-C14 paraffins",
    "Olcohols, C12-1, ethoxylated",
    "C 12-4 Secondary, Ethoxylated Alcohol",
    "Alky1(C12-16I dimethylbezylammonium",
    "C12 fatty acid",
    "Fatty acids, C14",
    "C13 esters",
    "Amines, C12",
    "C12-C13-C14",
    "C12 to C14 and C13"
  )
  labels <- c("C-14-2,4-D", "C14-labelled C12-C14 paraffins")
  result <- expand_isotope_shortcodes(tibble::tibble(name = c(chains, labels)), "name")
  expect_identical(result$cleaned_data$name, c(chains, "Carbon-14-2,4-D", "Carbon-14-labelled C12-C14 paraffins"))
})
