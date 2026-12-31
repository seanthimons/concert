# The private test cache has no bundled unit maps or export schema.
load_fallback_references <- function(cache_dir) {
  warnings <- testthat::capture_warnings(refs <- load_all_reference_lists(cache_dir))
  expect_identical(
    sort(warnings),
    c(
      "toxval_schema.rds not found - returning minimal schema",
      "unit_conversion.rds not found - returning minimal default",
      "unit_synonyms.rds not found - returning minimal default"
    )
  )
  refs
}
