test_that("pending exports retain WQX attribution, ranked ties and evidence-only options", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "names.csv")
  readr::write_csv(tibble::tibble(chem = c("first", "second", "third")), input)
  decisions <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chem = "Name")',
      "header_row <- 1L",
      "pubchem <- FALSE"
    ),
    decisions
  )
  local_mocked_bindings(
    run_curation_pipeline = function(cleaned_data, ...) {
      x <- dplyr::mutate(
        cleaned_data,
        lookup_evidence_columns = "dtxsid_a;dtxsid_b;dtxsid_c",
        dtxsid_a = c("DTXSID1", "DTXSID1", NA),
        preferredName_a = "A",
        rank_a = c(2, NA, NA),
        source_tier_a = "exact",
        dtxsid_b = c("DTXSID2", "DTXSID2", NA),
        preferredName_b = "B",
        rank_b = 1,
        source_tier_b = "cas",
        dtxsid_c = NA_character_,
        preferredName_c = "C",
        rank_c = 1,
        source_tier_c = "wqx_alias",
        wqx_name_a = c(" alpha ", " ", NA),
        wqx_name_b = c("beta", " beta ", NA),
        wqx_name_c = c("gamma", NA, " "),
        wqx_name_raw = "ignore",
        wqx_cas_dtxsid_candidates_a = c(NA, NA, "DTXSID333"),
        consensus_status = c("disagree", "disagree", "wqx"),
        consensus_dtxsid = NA_character_,
        consensus_name = NA_character_,
        consensus_source = NA_character_
      )
      list(results = init_resolution_state(x), consensus_summary = list())
    },
    postprocess_curation_candidates = function(resolution_state, ...) {
      empty_postprocess_result(resolution_state, NULL, character())
    }
  )
  pending <- curate_iterate(decisions, verbose = FALSE)$pending
  expect_identical(pending$wqx_name, c("wqx_name_a= alpha ; wqx_name_b=beta; wqx_name_c=gamma", " beta ", NA))
  expect_identical(
    pending$candidates[1:2],
    rep("DTXSID2 | B | CAS lookup ; NA | C | WQX Alias ; DTXSID1 | A | Exact match", 2)
  )
  expect_match(pending$candidates[3], "DTXSID333")
})
