test_that("resolver retries unresolved source CAS aliases and preserves row attribution", {
  df <- tibble::tibble(
    original_row_id = c(19L, 7L),
    name = c("(S)-Emtricitabine-3'-sulfoxide", "Hydroxydarunavir"),
    cas = c("1160303-44-5", "1809154-88-8"),
    consensus_status = "error",
    consensus_dtxsid = NA_character_
  )
  expected <- c("DTXSID90747694", "DTXSID20857750")
  queried <- NULL
  lookup <- function(ids, tidy) {
    queried <<- ids
    c(
      lapply(df$name, function(q) list(query = q, result = "NOT_RESOLVED")),
      lapply(seq_len(nrow(df)), function(i) {
        list(
          query = df$cas[i],
          result = "FOUND",
          resolvedBy = "CAS",
          chemical = list(sid = expected[i], name = df$name[i])
        )
      })
    )
  }
  out <- add_resolver_candidates(df, "name", cas_cols = "cas", lookup_fn = lookup, public_fn = identity)
  expect_setequal(queried, c(df$name, df$cas))
  expect_identical(out$resolver_dtxsid_candidate, expected)
  expect_identical(out$resolver_lookup_status, c("public", "public"))
  expect_identical(out$consensus_dtxsid, df$consensus_dtxsid)
  expect_identical(out$consensus_status, df$consensus_status)
  expect_identical(out$original_row_id, df$original_row_id)
  for (i in seq_len(nrow(df))) {
    details <- jsonlite::fromJSON(out$resolver_query_details[i])
    cas <- details[details$role == "source_cas", ]
    expect_identical(cas$query, df$cas[i])
    expect_identical(cas$source_column, "cas")
    expect_identical(cas$original_row_id, as.character(df$original_row_id[i]))
    expect_identical(unlist(cas$candidates, use.names = FALSE), expected[i])
  }
})

test_that("resolver CAS queries require whole valid identifiers on unresolved rows", {
  df <- tibble::tibble(
    name = NA_character_,
    cas = c(" 1160303-44-5 ", "1809154-88-8", "67-56-2", "NOCAS_1", "67-56-1; 64-17-5", "C(1160303-44-5)", NA),
    arbitrary_metadata = "64-17-5",
    consensus_status = c("error", "single", rep("error", 5)),
    consensus_dtxsid = c(NA, "DTXSID1", rep(NA_character_, 5))
  )
  queried <- NULL
  out <- add_resolver_candidates(
    df,
    character(),
    cas_cols = "cas",
    lookup_fn = function(ids, tidy) {
      queried <<- ids
      list(list(
        query = "1160303-44-5",
        result = "FOUND",
        resolvedBy = "CAS",
        chemical = list(sid = "DTXSID90747694", name = "Sulfoxide")
      ))
    },
    public_fn = identity
  )
  expect_identical(queried, "1160303-44-5")
  expect_identical(out$resolver_dtxsid_candidate, c("DTXSID90747694", rep(NA_character_, 6)))
  expect_identical(out$consensus_dtxsid, df$consensus_dtxsid)
})

test_that("resolver retains conflicting name and CAS candidates without choosing one", {
  df <- tibble::tibble(
    name = "Source name",
    cas = "67-56-1",
    consensus_status = "error",
    consensus_dtxsid = NA_character_
  )
  out <- add_resolver_candidates(
    df,
    "name",
    cas_cols = "cas",
    lookup_fn = function(ids, tidy) {
      list(
        list(
          query = "Source name",
          result = "FOUND",
          resolvedBy = "Name",
          chemical = list(sid = "DTXSID1", name = "A")
        ),
        list(query = "67-56-1", result = "DUPLICATE", resolvedBy = "CAS", chemical = list(sid = "DTXSID2", name = "B"))
      )
    },
    public_fn = identity
  )
  expect_identical(out$resolver_dtxsid_candidate, "DTXSID1; DTXSID2")
  expect_true(is.na(out$consensus_dtxsid))
  expect_identical(out$consensus_status, "error")
})

test_that("the curation pipeline passes CASRN-tagged columns to the resolver", {
  actual_resolver <- add_resolver_candidates
  queried <- NULL
  local_mocked_bindings(
    search_exact = function(query) {
      tibble::tibble(
        searchValue = character(),
        dtxsid = character(),
        preferredName = character(),
        searchName = character(),
        rank = integer()
      )
    },
    validate_and_lookup_cas = function(query, ...) {
      tibble::tibble(
        original_cas = query,
        validated_cas = query,
        is_valid = FALSE,
        dtxsid = NA_character_,
        preferredName = NA_character_,
        rank = NA_integer_
      )
    },
    resolve_curation_reference_cache_dir = function() tempdir(),
    load_wqx_dictionary = function(...) NULL,
    match_wqx = function(query, ...) tibble::tibble(input_name = query, match_tier = "none", match_distance = NA_real_),
    add_resolver_candidates = function(df, name_cols, original_data = NULL, cas_cols = character()) {
      expect_identical(cas_cols, "cas")
      actual_resolver(
        df,
        name_cols,
        original_data,
        cas_cols = cas_cols,
        lookup_fn = function(ids, tidy) {
          queried <<- ids
          list(list(
            query = "1809154-88-8",
            result = "FOUND",
            resolvedBy = "CAS",
            chemical = list(sid = "DTXSID20857750", name = "Hydroxy Darunavir")
          ))
        },
        public_fn = identity
      )
    }
  )
  raw <- tibble::tibble(original_row_id = 31L, name = "Hydroxydarunavir", cas = "1809154-88-8")
  out <- run_curation_pipeline(raw, list(name = "Name", cas = "CASRN"))$results
  expect_setequal(queried, c(raw$name, raw$cas))
  expect_identical(out$resolver_dtxsid_candidate, "DTXSID20857750")
  expect_true(is.na(out$consensus_dtxsid))
})

test_that("resolver handles an empty CAS search pool without making requests", {
  for (status in c("single", "error")) {
    df <- tibble::tibble(
      cas = if (status == "single") "67-56-1" else NA_character_,
      consensus_status = status,
      consensus_dtxsid = if (status == "single") "DTXSID1" else NA_character_
    )
    called <- FALSE
    out <- add_resolver_candidates(df, character(), cas_cols = "cas", lookup_fn = function(...) {
      called <<- TRUE
      stop("must not query")
    })
    expect_false(called)
    expect_true(is.na(out$resolver_query))
    expect_identical(out$consensus_dtxsid, df$consensus_dtxsid)
  }
})

test_that("repeated CAS queries are deduplicated without losing row or column evidence", {
  df <- tibble::tibble(
    original_row_id = c(9L, 3L, 6L),
    cas = "67-56-1",
    alternate_cas = "67-56-1",
    consensus_status = c("error", "unresolvable", "wqx"),
    consensus_dtxsid = c(NA, "", " ")
  )
  queried <- NULL
  out <- add_resolver_candidates(
    df,
    character(),
    cas_cols = c("cas", "alternate_cas"),
    lookup_fn = function(ids, tidy) {
      queried <<- ids
      list(list(
        query = "67-56-1",
        result = "FOUND",
        resolvedBy = "CAS",
        chemical = list(sid = "DTXSID1020323", name = "Methanol")
      ))
    },
    public_fn = identity
  )
  expect_identical(queried, "67-56-1")
  # The WQX row shares the CAS but is never queried (#203).
  expect_identical(out$resolver_dtxsid_candidate, c(rep("DTXSID1020323", 2L), NA))
  expect_true(is.na(out$resolver_query_details[3]))
  for (i in 1:2) {
    details <- jsonlite::fromJSON(out$resolver_query_details[i])
    expect_identical(details$source_column, c("cas", "alternate_cas"))
    expect_identical(details$original_row_id, rep(as.character(df$original_row_id[i]), 2L))
    expect_identical(details$role, rep("source_cas", 2L))
  }
})

test_that("name-only search caches are bypassed and refreshed results are reused", {
  cache_dir <- withr::local_tempdir()
  cleaned <- tibble::tibble(name = "Hydroxydarunavir", cas = "1809154-88-8")
  state <- list(
    cleaning_result = list(cleaned_data = cleaned),
    merged_chemical_tags = list(name = "Name", cas = "CASRN"),
    clean_data = cleaned
  )
  old_key <- digest::digest(list(
    cleaned,
    state$merged_chemical_tags,
    state$ignored_identifier_cols,
    "source-id-v1",
    "synonym-list-v1",
    identity_policy_version(),
    as.character(utils::packageVersion("ComptoxR")),
    NULL,
    0.85,
    FALSE,
    FALSE,
    FALSE
  ))
  saveRDS(list(results = "stale name-only results"), file.path(cache_dir, paste0("curation_", old_key, ".rds")))
  calls <- 0L
  fresh <- tibble::tibble(resolver_dtxsid_candidate = "DTXSID20857750")
  local_mocked_bindings(run_curation_pipeline = function(...) {
    calls <<- calls + 1L
    list(results = fresh)
  })
  first <- stage_curate(state, cache_dir = cache_dir)
  second <- stage_curate(state, cache_dir = cache_dir)
  expect_identical(first$resolution_state, fresh)
  expect_identical(second$resolution_state, fresh)
  expect_identical(calls, 1L)
  expect_length(list.files(cache_dir, pattern = "^curation_", recursive = TRUE), 2L)
})

# A failed resolver batch falls back to one exact-match CTX GET per query; these tests have no
# local DSSTox copy.
no_local <- function(...) stop("no local copy")
ctx_stub <- function(asked) {
  fanout_stub(function(query) {
    asked$queries <- c(asked$queries, query)
    switch(
      query,
      GenX = tibble::tibble(
        searchValue = "genx",
        dtxsid = c("DTXSID70880215", "DTXSID40108559", "DTXSID70880215", "DTXSID9"),
        rank = c(15L, 15L, 15L, 20L),
        preferredName = c("Acid", "Ammonium salt", "Acid", "Lower rank"),
        smiles = NA
      ),
      Flaky = {
        warning("Request for Flaky failed: HTTP 502 text/html response", call. = FALSE)
        data.frame()
      },
      Broken = stop("timeout"),
      {
        warning(sprintf("Request for %s failed: HTTP 400 application/problem+json response", query), call. = FALSE)
        data.frame()
      }
    )
  })
}

test_that("a failed resolver batch is answered per query by the CTX exact search", {
  .search_failures$rows <- list()
  df <- tibble::tibble(
    name = c("GenX", "Tantalum", "Flaky", "Broken", "A/B", "Solved"),
    consensus_status = c(rep("error", 5), "resolved"),
    consensus_dtxsid = c(rep(NA_character_, 5), "DTXSID1")
  )
  asked <- new.env()
  expect_message(
    out <- add_resolver_candidates(
      df,
      "name",
      lookup_fn = function(...) stop("502"),
      ctx_fn = ctx_stub(asked),
      local_fn = no_local
    ),
    "CTX answered 2 of the 5 failed queries left"
  )
  expect_identical(out$resolver_lookup_status, c("ctx_public", "ctx_no_hit", "error", "error", "error", NA))
  # Every hit at the best rank is a candidate; none is chosen and the consensus is untouched.
  expect_identical(out$resolver_dtxsid_candidate[1], "DTXSID70880215; DTXSID40108559")
  expect_identical(out$resolver_name[1], "Acid; Ammonium salt")
  expect_true(all(is.na(out$resolver_dtxsid_candidate[-1])))
  expect_identical(out$consensus_dtxsid, df$consensus_dtxsid)
  expect_identical(jsonlite::fromJSON(out$resolver_query_details[1])$status, "ctx_public")
  # The "/" name is never sent, and only the two failed requests are tried again.
  expect_false("A/B" %in% asked$queries)
  expect_identical(sort(asked$queries), c("Broken", "Broken", "Flaky", "Flaky", "GenX", "Tantalum"))
  failures <- collected_search_failures()
  expect_identical(failures$n_queries[failures$lookup == "resolver_ctx"], 2L)
  summary <- search_failure_summary(list(results = out, search_failures = NULL))
  expect_identical(summary$n[summary$lookup == "resolver"], 3L)
  .search_failures$rows <- list()
})

test_that("the CTX search is not asked when the resolver answers", {
  df <- tibble::tibble(name = "GenX", consensus_status = "error", consensus_dtxsid = NA_character_)
  out <- add_resolver_candidates(
    df,
    "name",
    lookup_fn = function(ids, tidy) list(list(query = "GenX", result = "NOT_RESOLVED")),
    ctx_fn = function(...) stop("must not be called")
  )
  expect_identical(out$resolver_lookup_status, "no_hit")
})

test_that("CTX fallback answers, misses included, are cached; failed queries are asked again", {
  withr::defer({
    .lookup_cache$enabled <- FALSE
    .lookup_cache$lookups <- list()
    .search_failures$rows <- list()
  })
  .lookup_cache$enabled <- TRUE
  .lookup_cache$lookups <- list()
  df <- tibble::tibble(
    name = c("GenX", "Tantalum", "Flaky"),
    consensus_status = "error",
    consensus_dtxsid = NA_character_
  )
  run <- function(asked) {
    down <- function(...) stop("502")
    suppressMessages(add_resolver_candidates(
      df,
      "name",
      lookup_fn = down,
      ctx_fn = ctx_stub(asked),
      local_fn = no_local
    ))
  }
  first <- run(new.env())
  asked <- new.env()
  second <- run(asked)
  expect_identical(asked$queries, c("Flaky", "Flaky"))
  expect_identical(second, first)
  expect_identical(second$resolver_lookup_status, c("ctx_public", "ctx_no_hit", "error"))
  # The tie check reads the same store.
  ties <- suppressMessages(find_name_ties("GenX", get_fn = function(...) stop("must come from cache")))
  expect_identical(ties$tied_dtxsids, "DTXSID40108559; DTXSID70880215")
})

test_that("resolver and CTX candidates on one row keep separate statuses", {
  df <- tibble::tibble(
    name = c("GenX", paste0("chem", 1:1000)),
    cas = c("7732-18-5", rep(NA, 1000)),
    consensus_status = "error",
    consensus_dtxsid = NA_character_
  )
  hit <- function(q) list(result = "FOUND", query = q, resolvedBy = "Name", chemical = list(sid = "DTXSID1", name = q))
  # GenX is in the first chunk of 1000, which fails; its source CAS is answered in the second.
  lookup <- function(ids, tidy) if ("GenX" %in% ids) stop("502") else lapply(ids, hit)
  out <- suppressMessages(add_resolver_candidates(
    df,
    "name",
    cas_cols = "cas",
    lookup_fn = lookup,
    public_fn = function(ids) character(),
    ctx_fn = ctx_stub(new.env()),
    local_fn = no_local
  ))
  expect_identical(out$resolver_dtxsid_candidate[1], "DTXSID70880215; DTXSID40108559; DTXSID1")
  expect_identical(out$resolver_lookup_status[1], "not_public; ctx_public")
  expect_identical(out$resolver_lookup_status[c(2, 1001)], c("ctx_no_hit", "not_public"))
})

test_that("the vector search keys rows, misses and failures to the asked names as one GET per name did", {
  single <- function(query) {
    switch(
      query,
      AMMONIA = ,
      Ammonia = tibble::tibble(
        searchValue = "Ammonia",
        dtxsid = "DTXSID0023872",
        rank = 15L,
        preferredName = "Ammonia"
      ),
      FLAKY = ,
      Flaky = {
        warning(sprintf("Request for %s failed: HTTP 502 text/html response", query), call. = FALSE)
        data.frame()
      },
      Broken = stop("timeout"),
      # An echo that differs from the asked name by more than case.
      Odd = tibble::tibble(searchValue = "Odd ", dtxsid = "DTXSID1", rank = 15L),
      # The API matches a space to a hyphen, so this answer echoes another asked name.
      `M-6` = tibble::tibble(searchValue = "M-6", dtxsid = "DTXSID2", rank = 15L),
      `M 6` = tibble::tibble(searchValue = "M-6", dtxsid = c("DTXSID2", "DTXSID3"), rank = c(15L, 16L)),
      Empty = tibble::tibble(),
      {
        warning(sprintf("Request for %s failed: HTTP 400 application/problem+json response", query), call. = FALSE)
        data.frame()
      }
    )
  }
  queries <- c("AMMONIA", "Ammonia", "Tantalum", "Flaky", "FLAKY", "Broken", "Odd", "M-6", "M 6", "Empty")
  sent <- list()
  vector_fn <- function(words) {
    sent[[length(sent) + 1]] <<- words
    fanout_stub(single)(words)
  }
  old <- suppressWarnings(search_equal_singly(queries, single))
  new <- suppressWarnings(search_equal_each(queries, vector_fn))
  expect_identical(new, old)
  expect_identical(new$searchValue, c("AMMONIA", "Ammonia", "Odd", "M-6", "M 6", "M 6"))
  # A failure marks every case variant of the name, as one GET each did.
  expect_identical(attr(new, "failed"), c("Flaky", "FLAKY", "Broken"))
  # One vector call, Ammonia asked once; then the colliding names and those the call left
  # unexplained, one by one.
  expect_identical(
    sent,
    list(c("AMMONIA", "Tantalum", "Flaky", "Broken", "Odd", "Empty"), "M-6", "M 6", "Odd", "Empty")
  )
  # A miss raises no warning; a failure does.
  expect_warning(search_equal_each("Tantalum", vector_fn), NA)
  expect_warning(search_equal_each("Flaky", vector_fn), "Flaky failed")
})

test_that("a call-level error in the vector search falls back to one GET per name", {
  fn <- function(words) {
    if (length(words) > 1) {
      stop(errorCondition("unreadable response", class = "specmill_call_error"))
    }
    if (words == "Bad") {
      stop("HTTP 401")
    }
    tibble::tibble(searchValue = words, dtxsid = "DTXSID1", rank = 15L)
  }
  out <- expect_message(
    expect_warning(search_equal_each(c("Good", "Bad"), fn), "Bad failed: HTTP 401"),
    "one name at a time"
  )
  expect_identical(out$searchValue, "Good")
  expect_identical(attr(out, "failed"), "Bad")
})

test_that("a name without an exact match is a miss for the tie check, not a failed lookup", {
  .search_failures$rows <- list()
  expect_equal(nrow(suppressMessages(find_name_ties("Tantalum", get_fn = ctx_stub(new.env())))), 0)
  expect_equal(nrow(collected_search_failures()), 0)
})

# The local DSSTox build is asked first; the CTX search only gets what it does not hold.
local_stub <- function(queries) {
  tibble::tibble(
    searchValue = c("GenX", "GenX", "GenX", "A/B"),
    dtxsid = c("DTXSID70880215", "DTXSID40108559", "DTXSID9", "DTXSID5"),
    rank = c(7L, 7L, 8L, 1L),
    preferredName = c("Acid", "Ammonium salt", "Lower rank", "Mixture")
  )[c("GenX", "GenX", "GenX", "A/B") %in% queries, ]
}

test_that("a failed resolver batch is answered by the local DSSTox build before the CTX search", {
  .search_failures$rows <- list()
  df <- tibble::tibble(
    name = c("GenX", "A/B", "Tantalum", "Flaky", "C/D"),
    consensus_status = "error",
    consensus_dtxsid = NA_character_
  )
  asked <- new.env()
  run <- function(local_fn) {
    down <- function(...) stop("502")
    add_resolver_candidates(df, "name", lookup_fn = down, ctx_fn = ctx_stub(asked), local_fn = local_fn)
  }
  expect_message(out <- run(local_stub), "Local DSSTox answered 2 of the 5 failed queries")
  # Local hits are final, "/" names included; a local miss still goes to the CTX search, and a
  # "/" name the build does not hold stays an error.
  expect_identical(out$resolver_lookup_status, c("dsstox_public", "dsstox_public", "ctx_no_hit", "error", "error"))
  expect_identical(out$resolver_dtxsid_candidate, c("DTXSID70880215; DTXSID40108559", "DTXSID5", NA, NA, NA))
  expect_identical(out$resolver_name[1:2], c("Acid; Ammonium salt", "Mixture"))
  expect_identical(sort(unique(asked$queries)), c("Flaky", "Tantalum"))
  summary <- search_failure_summary(list(results = out, search_failures = NULL))
  expect_identical(summary$n[summary$lookup == "resolver"], 2L)

  # Without a local copy every query without "/" goes to the CTX search.
  asked$queries <- NULL
  expect_message(out <- run(no_local), "Local DSSTox not used: no local copy")
  expect_identical(out$resolver_lookup_status, c("ctx_public", "error", "ctx_no_hit", "error", "error"))
  expect_identical(sort(unique(asked$queries)), c("Flaky", "GenX", "Tantalum"))
  .search_failures$rows <- list()
})

test_that("the CTX search is not asked when the local DSSTox build answers every failed query", {
  df <- tibble::tibble(name = "GenX", consensus_status = "error", consensus_dtxsid = NA_character_)
  out <- suppressMessages(add_resolver_candidates(
    df,
    "name",
    lookup_fn = function(...) stop("502"),
    ctx_fn = function(...) stop("must not be called"),
    local_fn = local_stub
  ))
  expect_identical(out$resolver_lookup_status, "dsstox_public")
})

test_that("local DSSTox matches ignore letter case and matches on a structure field", {
  resolve <- function(query, ignore_case, fields) {
    expect_identical(query, c("Co", "CO", "acetic acid", "nope"))
    expect_true(ignore_case)
    expect_setequal(fields, c("PREFERRED_NAME", "CASRN", "IUPAC_NAME", "IDENTIFIER"))
    tibble::tibble(
      input = c("Co", "Co", "CO", "CO", "acetic acid", "acetic acid", "nope"),
      DTXSID = c("DTXSID1", "DTXSID2", "DTXSID1", "DTXSID2", "DTXSID4", "DTXSID4", NA),
      PREFERRED_NAME = c("Cobalt", "CO", "Cobalt", "CO", "Acetic acid", "Acetic acid", NA),
      CASRN = NA_character_,
      matched_on = c("IDENTIFIER", "PREFERRED_NAME", "IDENTIFIER", "PREFERRED_NAME", "PREFERRED_NAME", "IUPAC_NAME", NA)
    )
  }
  testthat::local_mocked_bindings(ensure_dsstox = function() invisible())
  testthat::local_mocked_bindings(dss_resolve = resolve, .package = "ComptoxR")
  out <- dsstox_name_hits(c("Co", "CO", "acetic acid", "nope"))
  expect_setequal(out$searchValue, c("Co", "CO", "acetic acid"))
  expect_setequal(out$dtxsid[out$searchValue == "Co"], c("DTXSID1", "DTXSID2"))
  # An approved name that only matches "Co" in another letter case does not outrank the synonym.
  expect_identical(unique(out$rank[out$searchValue == "Co"]), 7L)
  expect_identical(out$rank[out$searchValue == "CO" & out$dtxsid == "DTXSID2"], 1L)
  # The IUPAC name still counts when the approved name differs in letter case.
  expect_identical(min(out$rank[out$searchValue == "acetic acid"]), 5L)
  expect_identical(out$preferredName[match("DTXSID2", out$dtxsid)], "CO")
})
