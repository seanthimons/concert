test_that("direct retry matches original IDs, protects pins and rejects stale selections", {
  local_inline_curation()
  source <- tibble::tibble(name = c("AName", "BName", "CName"), original_row_id = c(11L, 22L, 33L))
  tags <- list(name = "Name")
  state <- withr::with_options(
    list(concert.lookup_session = lookup_session(TRUE, FALSE)),
    suppressWarnings(run_curation_pipeline(source, tags, original_data = source)$results)
  )
  state$.pinned[1] <- TRUE
  state$row_flag[3] <- "FOLLOW-UP"
  calls <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      calls <<- c(calls, query)
      tibble::tibble(searchValue = query, dtxsid = "DTXSID90000003", preferredName = query, rank = 9L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(query, ...) {
      tibble::tibble(dtxsid = query, preferredName = "CName", rank = 9L)
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(dtxsid) tibble::tibble(dtxsid = dtxsid),
    .package = "ComptoxR"
  )
  store <- shiny::reactiveValues(
    clean = source[3:1, ],
    column_tags = tags,
    resolution_state = state,
    script_baseline_state = state,
    dtxsid_cols = find_dtxsid_cols(state),
    consensus_summary = recalc_consensus_summary(state)
  )
  shiny::testServer(mod_review_results_server, args = list(data_store = store), {
    session$flushReact()
    session$setInputs(filter_errors = 1L)
    session$setInputs(curation_table_selected_rows = c(1L, 3L))
    session$setInputs(retag_selected = 1L)
    session$setInputs(curation_table_selected_rows = 2L)
    session$setInputs(apply_retag_trigger = list(tags = tags, t = 1L))
    expect_identical(store$resolution_state, state)
    session$setInputs(curation_table_selected_rows = c(1L, 3L))
    session$setInputs(retag_selected = 2L)
    session$setInputs(apply_retag_trigger = list(tags = tags, t = 2L))
    expect_identical(calls, "CName")
    expect_identical(store$resolution_state$consensus_dtxsid, c(NA, NA, "DTXSID90000003"))
    expect_true(store$resolution_state$.pinned[1])
    expect_identical(store$resolution_state$row_flag[3], "FOLLOW-UP")
    expect_false(store$resolution_state$name_lookup_failed[3])
  })
})

test_that("unanswered retries stay retryable and refresh only the selected enrichment", {
  source <- tibble::tibble(name = c("Alpha synthetic", "Beta synthetic"), original_row_id = 1:2)
  tags <- list(name = "Name")
  state <- withr::with_options(
    list(concert.lookup_session = lookup_session(TRUE, FALSE)),
    suppressWarnings(run_curation_pipeline(source, tags, original_data = source)$results)
  )
  store <- new.env(parent = emptyenv())
  store$clean <- source
  store$column_tags <- tags
  store$script_baseline_state <- store$resolution_state <- state
  ids <- c("DTXSID90000001", "DTXSID90000002")
  store$enrichment_cache <- tibble::tibble(dtxsid = ids, preferredName = c("A", "B"))
  store$enrichment_failed <- ids
  request <- retry_request(store, 1L, tags)
  fresh <- state[1L, ]
  expect_true(fresh$name_lookup_failed)
  post <- empty_postprocess_result(fresh, NULL, character())
  apply_curation_retry(store, request, list(results = fresh), post)
  expect_identical(store$resolution_state$consensus_status[1], "error")
  expect_identical(store$enrichment_cache$preferredName, c("A", "B"))
  request <- retry_request(store, 1L, tags)
  fresh$name_lookup_failed <- FALSE
  fresh$consensus_dtxsid <- ids[1L]
  fresh$consensus_status <- "single"
  post <- empty_postprocess_result(fresh, tibble::tibble(dtxsid = ids[1L], preferredName = "updated"), character())
  apply_curation_retry(store, request, list(results = fresh), post)
  expect_identical(store$enrichment_failed, ids[2L])
  cache <- store$enrichment_cache
  expect_identical(cache$preferredName[match(ids, cache$dtxsid)], c("updated", "B"))
})
