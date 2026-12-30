test_that("repeated chemicals keep duplicate votes, non-CAS identifiers, repairs and missing cells", {
  values <- c(
    "67-64-1",
    "7732-18-5",
    "CAS: 7732-18-5, 7732-18-5",
    "E700384",
    "NOCAS_1355346",
    "1975-09-02",
    "01/02/2002",
    "alpha/beta/gamma",
    "sugar/ether/water",
    "* A  B *",
    " _foo_  ",
    "a\tb",
    "mg / L",
    "ethoxylated alcohols",
    NA_character_,
    ""
  )
  where <- rep(c(seq_along(values), rev(seq_along(values))), 400L)
  samples <- values[where]
  for (fun in list(
    is_cas,
    as_cas,
    extract_cas,
    clean_text_field,
    ambiguity_family,
    normalize_source_dtxsid,
    normalize_unit_string,
    is_blank_text,
    credible_unspaced_component_list
  )) {
    expect_identical(fun(samples), fun(values)[where])
  }
  expect_identical(repair_cas_date_coercion(samples), repair_cas_date_coercion(values)[where, ])
  expect_identical(extract_cas(samples)[[3]], rep("7732-18-5", 2))
  expect_true(all(is.na(as_cas(samples)[4:5])))
  expect_identical(precheck_trim_whitespace(data.frame(text = samples))$est_changes, 2400L)
  expect_identical(
    precheck_normalize_cas(data.frame(id = samples), c(id = "CASRN"))$date_coerced$row,
    which(samples %in% values[6:7])
  )
})

test_that("only plain numeric repeats can reuse a parse with unchanged row provenance", {
  cells <- c("00", "02.120", "12.50", "0.03", "000.000", "0.0")
  index <- rep(c(2:6, 1L, 1:6), 1000)
  expected <- parse_numeric_results(cells)[index, ]
  expected$orig_row_id <- seq_along(index)
  expect_identical(parse_numeric_results(cells[index]), expected)
  unusual <- c(cells, "1 - 3", "ND", "<0.5", "1,234", "1,2", "4.56-02", NA_character_)
  expect_warning(repeated <- parse_numeric_results(rep(unusual, 1000L)), '1000 values could not be parsed')
  expect_warning(first <- parse_numeric_results(unusual), '1 values could not be parsed')
  expect_identical(
    repeated$orig_row_id,
    rep(first$orig_row_id, 1000L) +
      rep(0:999 * length(unusual), each = nrow(first))
  )
  for (field in setdiff(names(first), "orig_row_id")) {
    expect_identical(repeated[[field]], rep(first[[field]], 1000L))
  }
})

test_that("mapping repeated rows preserves field order, hash inputs and encoding", {
  n <- 2000L
  input <- tibble::tibble(
    tag = c("a|b", NA, "NA", "other", "text", ""),
    blank = NA_character_,
    value = c(0, -0.0, NaN, Inf, 0.001, 1 / 3),
    ref = c(TRUE, FALSE, NA, NA, FALSE, TRUE),
    id = 1:6,
    source_hash = "stale"
  )
  index <- rep(c(6:1, 3L), length.out = n)
  hashed <- generate_source_hash(input)
  expect_identical(generate_source_hash(input[index, ]), hashed[index])
  expect_identical(generate_source_hash(input[rep(1L, n), ]), rep(hashed[1], n))
  input$tag[1:2] <- c(iconv("caf\u00e9", "UTF-8", "latin1"), "caf\u00e9")
  input$date <- as.Date("2005-01-01") + 1:6
  expect_identical(generate_source_hash(input[index, ]), generate_source_hash(input)[index])
})

test_that("the repeated measurement path is bounded at 100,000 rows", {
  skip_on_cran()
  x <- rep(c("1.2", "8", "0.04", "001"), 25000L)
  t <- system.time(parsed <- parse_numeric_results(x))[["elapsed"]]
  expect_identical(parsed$orig_row_id, seq_along(x))
  expect_identical(parsed$numeric_value, as.numeric(x))
  expect_lt(t, 1.5)
})
