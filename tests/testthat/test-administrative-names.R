test_that("CAS rescue fills missing evidence without losing previous extractions or retagging them (#221)", {
  tags <- list(name = "Name", cas_extract_name = "CASRN")
  source <- data.frame(name = c("", "Test 67-64-1"), cas_extract_name = c("67-56-1", NA))
  out <- run_cleaning_pipeline(source, tags)
  expect_identical(out$cleaned_data$original_row_id, 1:2)
  expect_identical(out$cleaned_data$cas_extract_name, c("67-56-1", "67-64-1"))
  expect_identical(out$cleaned_data$multi_cas_count, c(1L, 1L))
  expect_length(out$new_tags, 0L)
  again <- run_cleaning_pipeline(out$cleaned_data, tags)$cleaned_data
  expect_identical(again$cas_extract_name, out$cleaned_data$cas_extract_name)
  expect_identical(again$multi_cas_count, c(1L, 1L))
})

test_that("model numbers never supply CAS evidence or hide a separate embedded CAS (#221)", {
  source <- c("67-56-1", "NFIDB:Model 2-2822", "NFIDB:Model 67-56-1 (67-64-1)", "Model 2-2822 (67-56-1)")
  expected <- c("67-56-1", NA, "67-64-1", "67-56-1")
  tags <- list(name = "Name")
  for (idx in list(1L, 2L, 1:4, rep(4:1, 3))) {
    first <- run_cleaning_pipeline(data.frame(name = source[idx]), tags)
    again <- run_cleaning_pipeline(first$cleaned_data, c(tags, first$new_tags))
    for (out in list(first, again)) {
      clean <- out$cleaned_data
      expect_identical(clean$original_row_id, seq_along(idx))
      expect_identical(clean$name, c("", "NFIDB:Model 2-2822", "NFIDB:Model 67-56-1", "Model 2-2822")[idx])
      expect_identical(clean$multi_cas_count, as.integer(!is.na(expected[idx])))
      if (all(is.na(expected[idx]))) {
        expect_false("cas_extract_name" %in% names(clean))
      } else {
        expect_identical(clean$cas_extract_name, expected[idx])
      }
    }
  }
})

test_that("anchored disclosure fields survive generic word removal and abstain from name searches (#221)", {
  placeholders <- c(
    "Listed Below",
    "No Hazardous Ingredients",
    "Non-hazardous Ingredients",
    "Proprietary Chemical",
    "Part B: Trade Secret",
    "NFIDB:NA",
    "NFIDB:Model 2-2822",
    "NFIDB:FDP-S1047-12",
    "N/A",
    "MSDS and Non-MSDS Ingredients Listed Below",
    "Other components below reportable levels",
    "Not listed",
    "Confidential business information",
    "Propietary",
    "Miscellaneous",
    "Undisclosed",
    "TradeSecret",
    "Not supplied",
    "Inerts",
    "Base fluid"
  )
  input <- data.frame(name = c(placeholders, "Na", "NAD", "Listed Below Acid"))
  tags <- list(name = "Name")
  cleaned <- run_cleaning_pipeline(input, tags)$cleaned_data
  expect_identical(cleaned$name, input$name)
  expect_identical(cleaned$original_row_id, seq_along(input$name))
  expect_false("cas_extract_name" %in% names(cleaned))
  asked <- resolved <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = query, rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) {
      resolved <<- c(resolved, ids)
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    .package = "ComptoxR"
  )
  out <- run_curation_pipeline(cleaned, tags, original_data = input)$results
  expect_identical(asked, c("Na", "NAD", "Listed Below Acid"))
  expect_length(resolved, 0)
  expect_true(all(is.na(out$consensus_dtxsid[seq_along(placeholders)])))
  expect_identical(out$name, input$name)
})

test_that("disclosure names do not block independent registry and source evidence (#221)", {
  x <- data.frame(
    name = c("Proprietary Chemical", "No Hazardous Ingredients", "NFIDB:NA"),
    cas = c("67-64-1", NA, NA),
    source = c(NA, NA, "DTXSID123")
  )
  tags <- list(name = "Name", cas = "CASRN", source = "DTXSID")
  refs <- list(
    strip_terms = data.frame(term = "chemical", source = "app_default", active = TRUE),
    block_patterns = data.frame(term = "^proprietary", source = "app_default", active = TRUE)
  )
  cleaned <- run_cleaning_pipeline(x, tags, refs, mask = list(reference_flags = TRUE))$cleaned_data
  asked <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      tibble::tibble(searchValue = query, dtxsid = "DTXSID8021482", preferredName = "Acetone", rank = 9L)
    },
    .package = "ComptoxR"
  )
  state <- run_curation_pipeline(cleaned, tags, source_lookup_fn = function(ids) {
    tibble::tibble(dtxsid = ids, preferredName = "Acetone")
  })$results
  expect_identical(asked, "67-64-1")
  expect_identical(state$consensus_dtxsid, c("DTXSID8021482", NA, NA))
  expect_true(all(is.na(state$dtxsid_name)))
  expect_identical(state$source_id_source_validation_status[3], "validated")
  expect_identical(state$source_id_source_identity_status[3], "identity_unconfirmed")
})

test_that("source prefixes get one conditional fallback, held until independent CAS agrees (#221)", {
  names <- c(
    "Part A: Heptane",
    "Part B: Heptane",
    "Part A: Heptane",
    "NFIDB:Acetone",
    "Water (1:2)",
    "Complex: Heptane",
    "NFIDB:Pure ethanol"
  )
  input <- data.frame(name = names, cas = c(NA, "142-82-5", "67-64-1", NA, NA, NA, NA))
  tags <- list(name = "Name", cas = "CASRN")
  cleaned <- run_cleaning_pipeline(input, tags)$cleaned_data
  asked <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      ids <- c(
        "Heptane" = "DTXSID1",
        "142-82-5" = "DTXSID1",
        "67-64-1" = "DTXSID2",
        "NFIDB:Acetone" = "DTXSID2",
        "Pure ethanol" = "DTXSID3"
      )
      tibble::tibble(searchValue = query, dtxsid = unname(ids[query]), preferredName = query, rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  out <- run_curation_pipeline(cleaned, tags)$results
  expect_identical(asked, c(unique(names), "Heptane", "Pure ethanol", "142-82-5", "67-64-1"))
  expect_identical(out$name, names)
  expect_identical(out$searchName_name[c(1:3, 7)], c(rep("Heptane", 3), "Pure ethanol"))
  expect_identical(out$source_tier_name[1:4], c(rep("qualifier_fallback", 3), "exact"))
  expect_identical(out$consensus_dtxsid, c(NA, "DTXSID1", NA, "DTXSID2", NA, NA, NA))
  expect_match(out$.resolution_reason[c(1, 3, 7)], "^held: .*CAS", all = TRUE)
})

test_that("prefix retries and offline replay keep component-specific review decisions (#221)", {
  dir <- withr::local_tempdir()
  withr::local_options(list(concert.cichem_path = FALSE, concert.chemical_cache = file.path(dir, "shared")))
  input <- file.path(dir, "input.csv")
  writeLines(c("chemical,id", "Part A: Heptane,1", "Part B: Heptane,2", "Part A: Heptane,3", "Listed Below,4"), input)
  file <- file.path(dir, "decisions.R")
  writeLines(
    c(sprintf("input_path <- %s", deparse(input)), 'tag_map <- list(chemical="Name")', "header_row <- 1L"),
    file
  )
  fail <- TRUE
  asked <- resolved <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      asked <<- c(asked, query)
      if (!"Heptane" %in% query) {
        return(bulk_no_hits(query))
      }
      if (fail) {
        return(tibble::tibble())
      }
      tibble::tibble(searchValue = query, dtxsid = "DTXSID1", preferredName = query, rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) {
      resolved <<- c(resolved, ids)
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    .package = "ComptoxR"
  )
  run <- function(offline = FALSE) {
    suppressWarnings(curate_iterate(file, group_review = TRUE, offline = offline, verbose = FALSE))
  }
  failed <- run()
  rows <- failed$state$resolution_state
  expect_true("Heptane" %in% failed$recovery$query)
  expect_identical(rows$verification_status[1:3], rep("lookup_failed", 3))
  expect_identical(rows$searchName[1:3], rep("Heptane", 3))
  fail <- FALSE
  asked <- character()
  online <- run()
  expect_identical(asked, "Heptane")
  expect_identical(online$pending$row_index, 1:4)
  keys <- online$pending$review_group
  expect_identical(keys[1], keys[3])
  expect_false(keys[1] == keys[2])
  cat(
    sprintf(
      '\nrow_flags <- data.frame(name="Part A: Heptane", review_group="%s", flag="FOLLOW-UP", reason="Later")\n',
      keys[1]
    ),
    file = file,
    append = TRUE
  )
  asked <- resolved <- character()
  replay <- run(TRUE)
  expect_length(c(asked, resolved), 0)
  expect_identical(replay$pending$row_index, c(2L, 4L))
})

test_that("source text cannot reintroduce disclosures into fallback queries (#221)", {
  input <- data.frame(
    name = c(
      "Non Hazardous (OSHA 29 CFR 1910.1200)",
      "TRADE SECRET*",
      "Non-hazardous ingredient(s)",
      "Non-hazardous ingredients (non-MSDS level ingredients are disclosed as dissociated components)",
      "Compound (annotation)"
    )
  )
  tags <- list(name = "Name")
  cleaned <- run_cleaning_pipeline(input, tags)$cleaned_data
  resolved <- searched <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = bulk_no_hits,
    chemi_resolver_lookup_bulk = function(ids, ...) {
      resolved <<- c(resolved, ids)
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    pubchem_search = function(query, ...) {
      searched <<- c(searched, query)
      tibble::tibble(cid = integer())
    },
    .package = "ComptoxR"
  )
  run_curation_pipeline(cleaned, tags, original_data = input, pubchem = TRUE)
  expect_identical(resolved, "Compound (annotation)")
  expect_identical(searched, "Compound (annotation)")
})

test_that("CAS rescue leaves source punctuation and word boundaries intact (#221)", {
  input <- data.frame(name = c("Example 67-64-1, ammonium salt", "Example 67-64-1 salt"))
  cleaned <- run_cleaning_pipeline(input, list(name = "Name"))$cleaned_data
  expect_identical(cleaned$name, c("Example, ammonium salt", "Example salt"))
  expect_identical(cleaned$cas_extract_name, rep("67-64-1", 2))
})
