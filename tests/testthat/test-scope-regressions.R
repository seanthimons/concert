test_that("an acid alias cannot conceal a conflicting water CAS", {
  source <- c("Hydrochloric Acid (Hydrogen Chloride)", "Hydrochloric Acid [Hydrogen Chloride]")
  tags <- list(name = "Name", cas = "CASRN")
  input <- data.frame(name = source, cas = "7732-18-5")
  clean <- run_cleaning_pipeline(input, tags)$cleaned_data
  expect_identical(clean$formula_extract_name, rep("Hydrogen Chloride", 2))
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      row <- match(query, c("Hydrochloric Acid", "7732-18-5"))
      tibble::tibble(
        searchValue = query,
        dtxsid = c("DTXSID2020711", "DTXSID6026296")[row],
        preferredName = c("Hydrochloric acid", "Water")[row],
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  out <- run_curation_pipeline(clean, tags)$results
  expect_identical(out$consensus_status, rep("disagree", 2))
  expect_identical(out$dtxsid_name, rep("DTXSID2020711", 2))
  expect_identical(out$dtxsid_cas, rep("DTXSID6026296", 2))
})

test_that("class review distinguishes a bare range from specific labels and spacing variants", {
  input <- data.frame(
    name = c(
      "Alkyl (C12-16)",
      "Ethoxylated alcohols (C12-16)",
      "Imidazolium compounds, 4, 5-dihydro",
      "Sodium C14-16 olefin sulfonate",
      "Quaternary ammonium compounds, benzyl-C12-16-alkyldimethyl, chlorides",
      "Quaternary ammonium compounds, benzyl-C12-16-alkyl",
      "Quaternary ammonium compounds, benzyl-C12-18-alkyldimethyl, chlorides",
      "Quaternary ammonium compounds, benzyl-C12-16-alkyldimethyl, bromides"
    ),
    consensus_status = "agree",
    consensus_dtxsid = "DTXSID1",
    dtxsid_name = "DTXSID1",
    source_tier_name = "exact",
    preferredName_name = c(
      "C12-16-Alkylbenzyldimethylammonium chlorides",
      "Alcohols, C12-16, ethoxylated",
      "Imidazolium compounds, 4,5-dihydro",
      "Sulfonic acids, C14-\u200b16-alkane hydroxy and C14-16-alkene, sodium salts",
      rep("C12-16-Alkylbenzyldimethylammonium chlorides", 4)
    ),
    dtxsid_cas = "DTXSID1",
    source_tier_cas = "cas"
  )
  input$preferredName_cas <- input$preferredName_name
  out <- classify_auto_resolve(input, NULL, c("dtxsid_name", "dtxsid_cas"), list(name = "Name", cas = "CASRN"))
  expect_identical(out$identity_scope, c("class", rep(NA_character_, 4), rep("class", 3)))
})
