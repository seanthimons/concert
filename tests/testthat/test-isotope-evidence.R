test_that("an isotope name and a supplied CAS are independent evidence", {
  withr::local_options(concert.chemical_cache = FALSE, concert.cichem_path = FALSE)
  queries <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      queries <<- c(queries, query)
      tibble::tibble(searchValue = query, dtxsid = "DTXSID0026913", preferredName = "Dodecane", rank = 5L)
    },
    .package = "ComptoxR"
  )
  input <- tibble::tibble(
    chemical = "Carbon-12",
    registry = "112-40-3",
    cleaning_flag = "isotope_match",
    isotope_dtxsid = "DTXSID9027651"
  )
  result <- run_curation_pipeline(
    input,
    list(chemical = "Name", registry = "CASRN"),
    ignored_identifier_cols = "isotope_dtxsid",
    source_lookup_fn = function(ids) tibble::tibble(dtxsid = ids, preferredName = "Carbon")
  )$results
  expect_identical(queries, "112-40-3")
  expect_identical(result$dtxsid_chemical, "DTXSID9027651")
  expect_identical(result$dtxsid_registry, "DTXSID0026913")
  expect_identical(result$source_tier_registry, "cas")
  expect_identical(result$consensus_status, "disagree")
  expect_true(is.na(identity_review_state(result)$accepted_dtxsid))
})

test_that("genuine isotope shortcuts are confined to their matching name cell", {
  withr::local_options(concert.chemical_cache = FALSE, concert.cichem_path = FALSE)
  asked <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      tibble::tibble(
        searchValue = query,
        dtxsid = "DTXSID6026296",
        preferredName = "Water",
        rank = 5L,
        searchName = "CAS-RN"
      )
    },
    .package = "ComptoxR"
  )
  input <- expand_isotope_shortcodes(
    tibble::tibble(
      first = c("Water", "Ra226"),
      second = c("Ra226", NA_character_),
      other = c("aqua", NA_character_),
      synonyms = c("Wasser; Eau", NA_character_),
      registry = c("7732-18-5", NA_character_)
    ),
    c("first", "second")
  )$cleaned_data
  tags <- list(first = "Name", second = "Name", other = "Other", synonyms = "Synonym", registry = "CASRN")
  run <- function(...) {
    run_curation_pipeline(
      input,
      tags,
      ignored_identifier_cols = "isotope_dtxsid",
      ...,
      source_lookup_fn = function(ids) tibble::tibble(dtxsid = ids, preferredName = "Radium-226")
    )
  }
  expect_identical(run(dedup_only = TRUE)$dedup_summary, list(n_names = 4L, n_cas = 1L))
  result <- run()$results
  expect_setequal(asked, c("Water", "aqua", "Wasser", "Eau", "7732-18-5"))
  expect_identical(result$dtxsid_first, c("DTXSID6026296", input$isotope_dtxsid[2]))
  expect_identical(result$dtxsid_second, c(input$isotope_dtxsid[1], NA))
  for (col in c("dtxsid_registry", "dtxsid_other", "dtxsid_synonyms")) {
    expect_identical(result[[col]], c("DTXSID6026296", NA))
  }
  expect_identical(result$consensus_status, c("disagree", "single"))
})

test_that("CAS agreement needs an actual answer and failed checks retry independently", {
  withr::local_options(concert.chemical_cache = FALSE, concert.cichem_path = FALSE)
  calls <- 0L
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      calls <<- calls + 1L
      if (calls == 1L) {
        stop("CAS service unavailable")
      }
      tibble::tibble(searchValue = query, dtxsid = "DTXSID3051202", preferredName = "Radium-226", rank = 5L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      tibble::tibble(dtxsid = ids, preferredName = "Radium-226")
    },
    .package = "ComptoxR"
  )
  data <- expand_isotope_shortcodes(
    tibble::tibble(chemical = "Ra226", registry = c("13982-63-3", NA, "invalid")),
    "chemical"
  )$cleaned_data
  state <- list(
    cleaning_result = list(cleaned_data = data),
    clean_data = data,
    merged_chemical_tags = list(chemical = "Name", registry = "CASRN"),
    ignored_identifier_cols = "isotope_dtxsid"
  )
  folder <- withr::local_tempdir()
  expect_warning(first <- stage_curate(state, cache_dir = folder), "cas")
  expect_true(all(is.na(first$resolution_state$dtxsid_registry)))
  expect_identical(first$resolution_state$cas_lookup_failed, c(TRUE, FALSE, FALSE))
  retried <- stage_curate(state, cache_dir = folder)$resolution_state
  expect_identical(retried$consensus_status, c("agree", "single", "single"))
  expect_identical(retried$source_tier_registry, c("cas", NA, "cas_invalid"))
  expect_identical(retried$dtxsid_registry, c("DTXSID3051202", NA, NA))
  expect_identical(retried$dtxsid_chemical, data$isotope_dtxsid)
  expect_identical(stage_curate(state, cache_dir = folder)$resolution_state, retried)
  expect_identical(calls, 2L)
})

test_that("an exact match to an expanded isotope label cannot overrule an independent CAS", {
  tags <- list(chemical = "Name", registry = "CASRN")
  input <- data.frame(
    chemical = "Carbon-13",
    registry = "629-50-5",
    dtxsid_chemical = "DTXSID20912297",
    preferredName_chemical = "Carbon-13",
    source_tier_chemical = "isotope_match",
    rank_chemical = 0L,
    dtxsid_registry = "DTXSID6027266",
    preferredName_registry = "Tridecane",
    source_tier_registry = "cas",
    rank_registry = 5L
  )
  cols <- c("dtxsid_chemical", "dtxsid_registry")
  for (order in list(cols, rev(cols))) {
    result <- classify_auto_resolve(classify_consensus(input, cols), NULL, order, tags)
    expect_identical(result$consensus_status, "disagree")
    expect_match(result$.resolution_reason, "^held: .*isotope.*CAS")
    expect_true(is.na(apply_priority_chain(result, order, cols)$consensus_dtxsid))
    picked <- resolve_row(result, 1L, "dtxsid_registry", cols)
    expect_identical(identity_review_state(picked)$accepted_dtxsid, "DTXSID6027266")
  }
})
