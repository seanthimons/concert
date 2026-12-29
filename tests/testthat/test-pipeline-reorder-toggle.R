# Tests for Phase 47: pipeline reorder, threshold passthrough, starts-with toggle
# Covers ORD-01, ORD-02, CONF-02, TOG-02

make_test_data <- function(names_vec) {
  df <- data.frame(Chemical = names_vec, stringsAsFactors = FALSE)
  tags <- c(Chemical = "Name")
  list(df = df, tags = tags)
}

mock_wqx_dict <- tibble::tibble(
  name = c("Arsenic", "Dissolved oxygen", "DO", "Phosphorus"),
  canonical_name = c(
    "Arsenic",
    "Dissolved oxygen",
    "Dissolved oxygen",
    "Phosphorus"
  ),
  type = c("canonical", "canonical", "synonym", "canonical"),
  cas_number = c("7440-38-2", "7782-44-7", NA_character_, "7723-14-0"),
  group_name = c("Metals", "Inorganics", NA_character_, "Nutrients"),
  description = rep(NA_character_, 4)
)

empty_exact <- function(...) {
  tibble::tibble(
    searchValue = character(0),
    dtxsid = character(0),
    preferredName = character(0),
    searchName = character(0),
    rank = integer(0)
  )
}

empty_cas <- function(...) {
  tibble::tibble(
    original_cas = character(0),
    validated_cas = character(0),
    is_valid = logical(0),
    dtxsid = character(0),
    preferredName = character(0),
    rank = integer(0)
  )
}

empty_sw <- function(...) {
  tibble::tibble(
    searchValue = character(0),
    dtxsid = character(0),
    preferredName = character(0),
    searchName = character(0),
    rank = integer(0)
  )
}

mock_wqx_resolves_arsenic <- function(
  names_vec,
  dict,
  threshold = 0.85,
  ...
) {
  tibble::tibble(
    input_name = names_vec,
    wqx_name = ifelse(
      names_vec == "Arsenic",
      "Arsenic",
      NA_character_
    ),
    match_tier = ifelse(
      names_vec == "Arsenic",
      "exact",
      "none"
    ),
    match_distance = ifelse(
      names_vec == "Arsenic",
      0,
      NA_real_
    ),
    alias_type = NA_character_
  )
}

mock_wqx_resolves_none <- function(
  names_vec,
  dict,
  threshold = 0.85,
  ...
) {
  tibble::tibble(
    input_name = names_vec,
    wqx_name = NA_character_,
    match_tier = "none",
    match_distance = NA_real_,
    alias_type = NA_character_
  )
}

# Helper to mock pipeline dependencies at namespace level
with_pipeline_mocks <- function(
  mock_match_wqx,
  mock_sw = empty_sw,
  code
) {
  local_mocked_bindings(add_resolver_candidates = function(df, ...) df)
  ns <- asNamespace("concert")
  fns <- c(
    "search_exact",
    "validate_and_lookup_cas",
    "load_wqx_dictionary",
    "match_wqx",
    "search_starts_with"
  )
  originals <- lapply(fns, function(f) ns[[f]])
  names(originals) <- fns
  for (f in fns) {
    unlockBinding(f, ns)
  }

  on.exit(
    {
      for (f in fns) {
        assign(f, originals[[f]], envir = ns)
        lockBinding(f, ns)
      }
    },
    add = TRUE
  )

  assign("search_exact", empty_exact, envir = ns)
  assign("validate_and_lookup_cas", empty_cas, envir = ns)
  assign("load_wqx_dictionary", function(...) mock_wqx_dict, envir = ns)
  assign("match_wqx", mock_match_wqx, envir = ns)
  assign("search_starts_with", mock_sw, envir = ns)

  force(code)
}

test_that("WQX tier resolves names before starts-with (ORD-01)", {
  td <- make_test_data(c("Arsenic", "UnknownChemXYZ"))

  with_pipeline_mocks(
    mock_match_wqx = mock_wqx_resolves_arsenic,
    code = {
      result <- run_curation_pipeline(
        td$df,
        td$tags,
        starts_with = TRUE
      )
      tiers <- result$results$source_tier
      expect_true("wqx_exact" %in% tiers)
      arsenic_tier <- tiers[result$results$Chemical == "Arsenic"]
      expect_equal(arsenic_tier, "wqx_exact")
    }
  )
})

test_that("Names resolved by WQX never reach starts-with (ORD-02)", {
  td <- make_test_data(c("Arsenic", "UnknownChemXYZ"))
  sw_received <- character(0)

  with_pipeline_mocks(
    mock_match_wqx = mock_wqx_resolves_arsenic,
    mock_sw = function(names_vec, ...) {
      sw_received <<- names_vec
      empty_sw()
    },
    code = {
      result <- run_curation_pipeline(
        td$df,
        td$tags,
        starts_with = TRUE
      )
      expect_false("Arsenic" %in% sw_received)
    }
  )
})

test_that("wqx_threshold parameter passes through to match_wqx (CONF-02)", {
  td <- make_test_data(c("Arsenic"))
  captured_threshold <- NULL

  with_pipeline_mocks(
    mock_match_wqx = function(names_vec, dict, threshold = 0.85, ...) {
      captured_threshold <<- threshold
      mock_wqx_resolves_none(names_vec, dict, threshold, ...)
    },
    code = {
      run_curation_pipeline(td$df, td$tags, wqx_threshold = 0.60)
      expect_equal(captured_threshold, 0.60)
    }
  )
})

test_that("starts_with=FALSE skips starts-with entirely (TOG-02)", {
  td <- make_test_data(c("Arsenic", "UnknownChemXYZ"))
  sw_called <- FALSE

  with_pipeline_mocks(
    mock_match_wqx = mock_wqx_resolves_none,
    mock_sw = function(names_vec, ...) {
      sw_called <<- TRUE
      empty_sw()
    },
    code = {
      result <- run_curation_pipeline(
        td$df,
        td$tags,
        starts_with = FALSE
      )
      expect_false(sw_called)
      expect_false(
        "starts_with" %in% result$results$source_tier
      )
    }
  )
})

test_that("starts_with=TRUE allows starts-with on post-WQX misses (TOG-02)", {
  td <- make_test_data(c("Arsenic", "UnknownChemXYZ"))
  sw_called <- FALSE

  with_pipeline_mocks(
    mock_match_wqx = mock_wqx_resolves_none,
    mock_sw = function(names_vec, ...) {
      sw_called <<- TRUE
      empty_sw()
    },
    code = {
      run_curation_pipeline(
        td$df,
        td$tags,
        starts_with = TRUE
      )
      expect_true(sw_called)
    }
  )
})
