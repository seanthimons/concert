test_that("chemical name flags distinguish formulas, warnings, mixtures and synonyms", {
  expect_identical(
    is_formula_name(c(
      "H2O",
      "NaCl",
      "Co",
      "CO",
      "Ca(OH)2",
      "CuSO4\u00b75H2O",
      "NH4+",
      "DEHP",
      "PFOA",
      "C9-12",
      "C",
      "iron",
      "123",
      "",
      NA
    )),
    c(rep(TRUE, 7), rep(FALSE, 7), NA)
  )
  expect_identical(
    extract_hazard_warnings(c(
      "Iron(III)",
      "Fragrance (Irritating to eyes)",
      "A (alias) (toxic) (suspected human carcinogen)",
      NA
    )),
    list(character(), "Irritating to eyes", c("toxic", "suspected human carcinogen"), NA_character_)
  )
  x <- c("organic compound", "mixture of oils", "proprietary blend", "compounded rubber", "water (1:2)", NA)
  expect_identical(extract_mixture(x), c(FALSE, FALSE, FALSE, FALSE, TRUE, NA))
  expect_identical(extract_mixture(x, include_keywords = TRUE), c(FALSE, TRUE, TRUE, TRUE, TRUE, NA))
  expect_identical(is_formula_name(character()), logical())
})
