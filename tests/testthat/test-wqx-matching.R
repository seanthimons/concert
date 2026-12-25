# Test file for wqx_matching.R
# Tests MATCH-01 through MATCH-04 requirements

# Shared minimal mock dictionary — used across all tests
mock_dict <- tibble::tibble(
  name = c(
    "Arsenic",
    "Dissolved oxygen",
    "Lead",
    "Mercury",
    "DO",
    "Arsenic, Total",
    "Quicksilver"
  ),
  canonical_name = c(
    "Arsenic",
    "Dissolved oxygen",
    "Lead",
    "Mercury",
    "Dissolved oxygen",
    "Arsenic",
    "Mercury"
  ),
  type = c(
    "canonical",
    "canonical",
    "canonical",
    "canonical",
    "synonym",
    "standardize",
    "retired"
  ),
  cas_number = c(
    "7440-38-2",
    "7782-44-7",
    "7439-92-1",
    "7439-97-6",
    NA_character_,
    NA_character_,
    NA_character_
  ),
  group_name = c(
    "Metals",
    "Inorganics",
    "Metals",
    "Metals",
    NA_character_,
    NA_character_,
    NA_character_
  ),
  description = rep(NA_character_, 7)
)

pah_dict <- tibble::tibble(
  name = c(
    "Benz[a]anthracene",
    "Benzo(a)anthracene-D12",
    "Benzo(a) anthracene",
    "Benzo[a]anthracene",
    "Dibenz[a,h]anthracene",
    "Dibenz(g,h,i)perylene",
    "Dibenz (a,h) anthracene",
    "Dibenz (g,h,i) perylene"
  ),
  canonical_name = c(
    "Benz[a]anthracene",
    "Benzo(a)anthracene-D12",
    "Benz[a]anthracene",
    "Benz[a]anthracene",
    "Dibenz[a,h]anthracene",
    "Dibenz(g,h,i)perylene",
    "Dibenz[a,h]anthracene",
    "Dibenz(g,h,i)perylene"
  ),
  type = c(
    "canonical",
    "canonical",
    "synonym",
    "synonym",
    "canonical",
    "canonical",
    "synonym",
    "synonym"
  ),
  cas_number = rep(NA_character_, 8),
  group_name = rep(NA_character_, 8),
  description = rep(NA_character_, 8)
)

test_that("normalize_wqx_key canonicalizes single, paired, and triple locants", {
  inputs <- c(
    "benzo (a) anthracene",
    "benzo(a) anthracene",
    "BENZO[A]ANTHRACENE",
    "dibenz (a, h) anthracene",
    "dibenz [g, h, i] perylene"
  )

  expect_equal(
    normalize_wqx_key(inputs),
    c(
      "benzo(a)anthracene",
      "benzo(a)anthracene",
      "benzo(a)anthracene",
      "dibenz(a,h)anthracene",
      "dibenz(g,h,i)perylene"
    )
  )
})

# Test 1 (MATCH-01): Exact canonical name match
test_that("match_wqx returns exact tier for canonical name match", {
  result <- match_wqx("Arsenic", mock_dict)

  expect_equal(nrow(result), 1L)
  expect_equal(result$match_tier, "exact")
  expect_equal(result$wqx_name, "Arsenic")
  expect_true(is.na(result$match_distance))
  expect_true(is.na(result$alias_type))
})

test_that("match_wqx normalizes spaced single locants before fuzzy isotope fallback", {
  result <- match_wqx("benzo (a) anthracene", pah_dict)

  expect_equal(result$match_tier, "alias")
  expect_equal(result$wqx_name, "Benz[a]anthracene")
  expect_equal(result$alias_type, "synonym")
})

test_that("match_wqx normalizes comma-separated locants with spaces", {
  result <- match_wqx(c("dibenz (a, h) anthracene", "dibenz [g, h, i] perylene"), pah_dict)

  expect_equal(result$match_tier, c("exact", "exact"))
  expect_equal(result$wqx_name, c("Dibenz[a,h]anthracene", "Dibenz(g,h,i)perylene"))
})

# Test 2 (MATCH-01): Case-insensitive and whitespace-trimmed exact match
test_that("match_wqx is case-insensitive and trims whitespace for exact tier", {
  result <- match_wqx(c("ARSENIC", " Arsenic "), mock_dict)

  expect_equal(nrow(result), 2L)
  expect_true(all(result$match_tier == "exact"))
  expect_equal(result$input_name, c("ARSENIC", " Arsenic "))
})

# Test 3 (MATCH-02): Synonym alias resolves to canonical
test_that("match_wqx returns alias tier for synonym match", {
  result <- match_wqx("DO", mock_dict)

  expect_equal(nrow(result), 1L)
  expect_equal(result$match_tier, "alias")
  expect_equal(result$wqx_name, "Dissolved oxygen")
  expect_equal(result$alias_type, "synonym")
})

# Test 4 (MATCH-02): Standardize alias resolves to canonical
test_that("match_wqx returns alias tier for standardize match", {
  result <- match_wqx("Arsenic, Total", mock_dict)

  expect_equal(nrow(result), 1L)
  expect_equal(result$match_tier, "alias")
  expect_equal(result$wqx_name, "Arsenic")
  expect_equal(result$alias_type, "standardize")
})

# Test 5 (MATCH-03): Near-match returns fuzzy tier with distance <= 0.15
test_that("match_wqx returns fuzzy tier for near-match (Arsenick)", {
  result <- match_wqx("Arsenick", mock_dict)

  expect_equal(nrow(result), 1L)
  expect_equal(result$match_tier, "fuzzy")
  expect_false(is.na(result$match_distance))
  expect_true(result$match_distance <= 0.15)
  expect_equal(result$wqx_name, "Arsenic")
})

# Test 6 (MATCH-03): Distant name returns none tier
test_that("match_wqx returns none tier for distant name", {
  result <- match_wqx("XYZZY_NONEXISTENT_CHEMICAL", mock_dict)

  expect_equal(nrow(result), 1L)
  expect_equal(result$match_tier, "none")
  expect_true(is.na(result$wqx_name))
  expect_false(is.na(result$match_distance))
  expect_true(result$match_distance > 0.15)
})

# Test 7 (MATCH-04): Verbose logging behavior
test_that("match_wqx verbose=TRUE produces per-name output; verbose=FALSE does not", {
  # verbose=FALSE: no per-name messages should appear
  msgs_quiet <- character(0)
  withCallingHandlers(
    match_wqx("Arsenic", mock_dict, verbose = FALSE),
    message = function(m) {
      msgs_quiet <<- c(msgs_quiet, conditionMessage(m))
      invokeRestart("muffleMessage")
    }
  )

  # verbose=TRUE: per-name messages should appear
  msgs_verbose <- character(0)
  withCallingHandlers(
    match_wqx("Arsenic", mock_dict, verbose = TRUE),
    message = function(m) {
      msgs_verbose <<- c(msgs_verbose, conditionMessage(m))
      invokeRestart("muffleMessage")
    }
  )

  # verbose=FALSE: only the summary line (no per-name detail lines)
  # Summary line is always emitted; per-name lines only in verbose mode
  expect_gte(length(msgs_verbose), length(msgs_quiet))
  expect_true(length(msgs_verbose) > 0)
})

# Test 8: Empty character vector input returns zero-row tibble with correct schema
test_that("match_wqx returns zero-row tibble for empty input", {
  result <- match_wqx(character(0), mock_dict)

  expect_equal(nrow(result), 0L)
  expect_named(
    result,
    c(
      "input_name",
      "wqx_name",
      "match_tier",
      "match_distance",
      "alias_type",
      "wqx_cas",
      "wqx_cas_status",
      "wqx_cas_raw",
      "wqx_cas_provenance"
    )
  )
  expect_s3_class(result, "tbl_df")
})

# Test 9: NA and empty-string inputs return none tier
test_that("match_wqx handles NA and empty string inputs returning none tier", {
  result <- match_wqx(c("Arsenic", NA_character_, ""), mock_dict)

  expect_equal(nrow(result), 3L)
  expect_equal(result$match_tier[1], "exact")
  expect_equal(result$match_tier[2], "none")
  expect_equal(result$match_tier[3], "none")
})

# Test 10: Return tibble has the stable additive evidence schema
test_that("match_wqx return tibble has the stable additive evidence columns", {
  result <- match_wqx("Arsenic", mock_dict)

  expect_s3_class(result, "tbl_df")
  expect_named(
    result,
    c(
      "input_name",
      "wqx_name",
      "match_tier",
      "match_distance",
      "alias_type",
      "wqx_cas",
      "wqx_cas_status",
      "wqx_cas_raw",
      "wqx_cas_provenance"
    )
  )
  expect_equal(ncol(result), 9L)
})

# Test 11: Multiple names in single call, one per tier, all resolve correctly
test_that("match_wqx resolves multiple names in single call across all tiers", {
  inputs <- c("Arsenic", "DO", "Arsenick", "XYZZY_NONEXISTENT_CHEMICAL")
  result <- match_wqx(inputs, mock_dict)

  expect_equal(nrow(result), 4L)
  expect_equal(result$input_name, inputs)

  # Tier assignments
  expect_equal(result$match_tier[1], "exact")
  expect_equal(result$match_tier[2], "alias")
  expect_equal(result$match_tier[3], "fuzzy")
  expect_equal(result$match_tier[4], "none")

  # Alias type for alias row
  expect_equal(result$alias_type[2], "synonym")

  # Fuzzy distance within threshold
  expect_true(result$match_distance[3] <= 0.15)
})

test_that("match_wqx fuzzy tier never bridges isotope labels or congener codes", {
  dict <- tibble::tibble(
    name = c("Prochloraz", "PCB 138", "Diazepam-D5", "Progesterone-2,3,4-13C3"),
    canonical_name = c("Prochloraz", "PCB 138", "Diazepam-D5", "Progesterone-2,3,4-13C3"),
    type = "canonical"
  )
  inputs <- c("Prochloraz-d4", "PCB 153", "Diazepam d5", "Testosterone-2,3,4-13C3", "Diazepm-D5", "Prochloraze")
  result <- match_wqx(inputs, dict)

  expect_equal(result$match_tier, c("none", "none", "fuzzy", "none", "none", "fuzzy"))
  expect_equal(result$wqx_name, c(NA, NA, "Diazepam-D5", NA, NA, "Prochloraz"))
})


test_that("WQX CAS evidence comes from canonical rows across match tiers", {
  dict <- mock_dict
  # A populated, conflicting alias CAS must never replace canonical evidence.
  dict$cas_number[dict$name == "DO"] <- "50-00-0"
  result <- match_wqx(c("Arsenic", "DO", "Arsenick"), dict)

  expect_equal(result$wqx_cas, c("7440-38-2", "7782-44-7", "7440-38-2"))
  expect_equal(result$wqx_cas_status, rep("valid", 3))
  expect_equal(result$wqx_cas_raw, result$wqx_cas)
  expect_equal(result$wqx_cas_provenance, c("canonical:arsenic", "canonical:dissolved oxygen", "canonical:arsenic"))
})

test_that("aliases resolve CAS using normalized canonical keys and priority", {
  alias <- mock_dict[mock_dict$name == "DO", ]
  alias$canonical_name <- "  DISSOLVED OXYGEN "
  retired <- alias
  retired$type <- "retired"
  retired$canonical_name <- "Mercury"
  retired$cas_number <- "7439-97-6"
  dict <- dplyr::bind_rows(retired, mock_dict[mock_dict$type == "canonical", ], alias)

  result <- match_wqx("DO", dict)
  expect_equal(result$alias_type, "synonym")
  expect_equal(result$wqx_cas, "7782-44-7")
  expect_equal(result$wqx_cas_provenance, "canonical:dissolved oxygen")
})

test_that("missing and malformed canonical CAS remain distinct evidence", {
  dict <- mock_dict
  dict$cas_number[1:4] <- c(NA, "", "50-00-1", "NOCAS_1355346")
  result <- match_wqx(c("Arsenic", "DO", "Lead", "Mercury", "XYZZY_NONEXISTENT_CHEMICAL"), dict)

  expect_true(all(is.na(result$wqx_cas)))
  expect_equal(result$wqx_cas_status, c("missing", "missing", "invalid", "invalid", "missing"))
  expect_equal(result$wqx_cas_raw, c(NA, NA, "50-00-1", "NOCAS_1355346", NA))
  expect_true(is.na(result$wqx_cas_provenance[5]))

  dict$cas_number <- NULL
  expect_equal(match_wqx(c("Arsenic", "DO"), dict)$wqx_cas_status, rep("missing", 2))
})

test_that("duplicate canonical entries never choose conflicting CAS values", {
  duplicate <- mock_dict[1, ]
  same <- match_wqx("Arsenic", dplyr::bind_rows(mock_dict, duplicate))
  expect_equal(same$wqx_cas, "7440-38-2")
  expect_equal(same$wqx_cas_status, "valid")

  duplicate$name <- " ARSENIC "
  duplicate$cas_number <- "50-00-0"
  conflicting <- dplyr::bind_rows(mock_dict, duplicate)
  result <- match_wqx(c("Arsenic", "Arsenic, Total", "Arsenick"), conflicting)
  expect_true(all(is.na(result$wqx_cas)))
  expect_equal(result$wqx_cas_status, rep("ambiguous", 3))
  expect_equal(result$wqx_cas_raw, rep("50-00-0 | 7440-38-2", 3))
  reversed <- match_wqx("Arsenic", conflicting[nrow(conflicting):1, ])
  expect_equal(reversed$wqx_cas_status, "ambiguous")
  expect_equal(reversed$wqx_cas_raw, result$wqx_cas_raw[1])
})

test_that("empty dictionaries and dangling aliases preserve stable CAS evidence", {
  empty <- mock_dict[FALSE, ]
  result <- match_wqx(c("Arsenic", NA, ""), empty)
  expect_equal(result$match_tier, rep("none", 3))
  expect_equal(result$wqx_cas_status, rep("missing", 3))
  expect_true(all(is.na(result$wqx_cas)))
  expect_true(all(is.na(result$wqx_cas_provenance)))
  expect_identical(names(result), names(match_wqx(character(), mock_dict)))

  dangling <- mock_dict[mock_dict$name == "DO", ]
  dangling$cas_number <- "50-00-0"
  alias_result <- match_wqx("DO", dangling)
  expect_equal(alias_result$match_tier, "alias")
  expect_equal(alias_result$wqx_cas_status, "missing")
  expect_true(is.na(alias_result$wqx_cas))
})


test_that("fuzzy distance ties do not arbitrarily select canonical CAS evidence", {
  dict <- tibble::tibble(
    name = c("ABCD", "ABCE"),
    canonical_name = c("ABCD", "ABCE"),
    type = "canonical",
    cas_number = c("50-00-0", "7732-18-5")
  )
  result <- match_wqx("ABCF", dict, threshold = 0.8)
  reversed <- match_wqx("ABCF", dict[2:1, ], threshold = 0.8)
  expect_equal(result$match_tier, "none")
  expect_true(is.na(result$wqx_name))
  expect_true(is.na(result$wqx_cas))
  expect_identical(result, reversed)
})


test_that("equal-priority conflicting aliases never choose a canonical identity", {
  dict <- tibble::tibble(
    name = c("Arsenic", "Water", "Arsenick", " ARSENICK "),
    canonical_name = c("Arsenic", "Water", "Arsenic", "Water"),
    type = c("canonical", "canonical", "synonym", "synonym"),
    cas_number = c("7440-38-2", "7732-18-5", NA, NA)
  )
  # Arsenick would ordinarily fuzzy-match Arsenic. That must not conceal its
  # explicit equal-priority alias conflict.
  forward <- match_wqx("Arsenick", dict)
  reversed <- match_wqx("Arsenick", dict[nrow(dict):1, ])
  expect_identical(forward, reversed)
  expect_equal(forward$match_tier, "none")
  expect_true(is.na(forward$wqx_name))
  expect_true(is.na(forward$wqx_cas))
  expect_true(is.na(forward$wqx_cas_provenance))
  expect_true(is.na(forward$match_distance))
})

test_that("alias precedence and duplicate normalized targets remain usable", {
  dict <- tibble::tibble(
    name = c("Arsenic", "Water", "Alias X", "Alias X", "Alias X", "Alias X"),
    canonical_name = c("Arsenic", "Water", "Arsenic", "Water", "Water", " WATER "),
    type = c("canonical", "canonical", "retired", "synonym", "standardize", "standardize"),
    cas_number = c("7440-38-2", "7732-18-5", NA, NA, NA, NA)
  )
  for (rows in list(seq_len(nrow(dict)), nrow(dict):1)) {
    result <- match_wqx("Alias X", dict[rows, ])
    expect_equal(result$match_tier, "alias")
    expect_equal(normalize_wqx_key(result$wqx_name), "water")
    expect_equal(result$alias_type, "standardize")
    expect_equal(result$wqx_cas, "7732-18-5")
    expect_equal(result$wqx_cas_status, "valid")
  }
})

test_that("match_wqx fuzzy tier never crosses isomers or compounds", {
  dict <- tibble::tibble(
    name = c(
      "Dichlorobenzene",
      "1,1-Dichloroethane",
      "3,4,5-Trichlorocatechol",
      "Ethylene oxide",
      "total PCNs",
      "Methylene chloride + Chlorobenzene",
      "Formation code",
      "Arsenic"
    ),
    canonical_name = name,
    type = "canonical"
  )
  inputs <- c(
    "1 2-Dichlorobenzene",
    "3,4,6-trichlorocatechol",
    "Ethylene bromide",
    "Total phenols",
    "Methylene chloride (Dichloromethane)",
    "Formation oil"
  )
  result <- match_wqx(inputs, dict, threshold = 0.85)

  expect_equal(result$match_tier, rep("none", length(inputs)))
  expect_true(all(is.na(result$wqx_name)))

  # Positive controls: spacing/punctuation and typos still resolve.
  ok <- match_wqx(c("1 1-Dichloroethane", "Arsenick", "3 4 5-trichlorocatechol"), dict, threshold = 0.85)
  expect_equal(ok$wqx_name, c("1,1-Dichloroethane", "Arsenic", "3,4,5-Trichlorocatechol"))
  expect_true(all(ok$match_tier %in% c("fuzzy", "exact")))
})

test_that("fuzzy_identity_ok keeps positional tokens exact", {
  expect_false(fuzzy_identity_ok("alpha-Endosulfan", "beta-Endosulfan"))
  expect_false(fuzzy_identity_ok("o-Xylene", "Xylene"))
  expect_false(fuzzy_identity_ok("cis-1,2-Dichloroethene", "trans-1,2-Dichloroethene"))
  expect_true(fuzzy_identity_ok("Carbon tetrachlorid", "Carbon tetrachloride"))
})

test_that("fuzzy_identity_ok compares locant order and multiplicity", {
  expect_false(fuzzy_identity_ok("1,1,2,2-Tetrachloroethane", "1,1,1,2-Tetrachloroethane"))
  expect_false(fuzzy_identity_ok("1,2-dichloro-4-nitrobenzene", "1,4-dichloro-2-nitrobenzene"))
  expect_false(fuzzy_identity_ok("p-Cresol", "m-Cresol"))
  expect_false(fuzzy_identity_ok("Dichlorobenzene", "Trichlorobenzene"))
  expect_false(fuzzy_identity_ok("Dichloroethane", "Dichloroethene"))
  expect_false(fuzzy_identity_ok("Dichlorethene", "Dichloroethane"))
  expect_false(fuzzy_identity_ok("Chlorobenzene", "Dichlorobenzene"))
  expect_false(fuzzy_identity_ok("Dichlorobenzne", "Trichlorobenzene"))
  expect_false(fuzzy_identity_ok("\u03b1-Endosulfan", "beta-Endosulfan"))
  expect_true(fuzzy_identity_ok("Dichlorobenzne", "Dichlorobenzene"))
  expect_true(fuzzy_identity_ok("1 1 2 2-Tetrachloroethane", "1,1,2,2-Tetrachloroethane"))
  expect_true(fuzzy_identity_ok("Nitrate nitrogen", "Nitrogen nitrate"))
})

test_that("fuzzy_identity_ok tolerates empty and missing input", {
  expect_identical(fuzzy_identity_ok(character(0), character(0)), logical(0))
  expect_false(isTRUE(fuzzy_identity_ok(NA_character_, "Arsenic")))
})

test_that("fuzzy blocks preserve nearest distances, tie rules and input order", {
  queries <- c("arsenick", sprintf("label %04d", 1:1025), "arsenick", "zzz")
  canonical <- c("arsenic", "arsenic", "lead", "mercury")
  matrix <- stringdist::stringdistmatrix(queries, canonical, method = "jw")
  best <- apply(matrix, 1L, min)
  tied <- vapply(
    seq_along(queries),
    function(i) {
      length(unique(canonical[abs(matrix[i, ] - best[i]) <= 1e-12])) > 1L
    },
    logical(1)
  )
  out <- nearest_wqx_keys(queries, canonical)
  expect_identical(out$distance, best)
  expect_identical(out$position, apply(matrix, 1L, which.min))
  expect_identical(out$tied, tied)
  expect_false(out$tied[1])
  expect_true(tail(out$tied, 1))
})

test_that("cached dictionary keys follow changed canonical evidence", {
  changed <- mock_dict
  changed$cas_number[1] <- "7732-18-5"
  expect_identical(match_wqx("Arsenic", mock_dict)$wqx_cas, "7440-38-2")
  expect_identical(match_wqx("Arsenic", changed)$wqx_cas, "7732-18-5")
})

expect_exhaustive_wqx <- function(queries, canonical) {
  distances <- stringdist::stringdistmatrix(queries, canonical, method = "jw")
  best <- apply(distances, 1L, min)
  expected <- vapply(
    seq_along(queries),
    function(i) {
      length(unique(canonical[abs(distances[i, ] - best[i]) <= 1e-12])) > 1L
    },
    logical(1)
  )
  result <- nearest_wqx_keys(queries, canonical)
  expect_identical(result$position, apply(distances, 1L, which.min))
  expect_identical(result$distance, best)
  expect_identical(result$tied, expected)
}

test_that("large fuzzy searches retain exhaustive winners, distances and ties", {
  withr::local_options(concert.chemical_cache = FALSE)
  withr::local_seed(25)
  words <- function(n) {
    alphabet <- c(letters[1:6], " ", "-", "2", "\u03b1", "\u03b2", "\u00e9")
    replicate(n, paste(sample(alphabet, sample(2:55, 1), replace = TRUE), collapse = ""))
  }
  queries <- c(words(513), "arsenick", strrep("a", 180), "zzz", "arsenick", "\u03b1\u03b2")
  canonical <- c(words(1024), "arsenic", "arsenic", strrep("a", 181), "\u03b2\u03b1")
  expect_exhaustive_wqx(queries, canonical)
})

test_that("short ASCII names retain exhaustive distances and ties through the 255-byte limit", {
  withr::local_options(concert.chemical_cache = FALSE)
  withr::local_seed(103)
  words <- function(n) {
    replicate(n, paste(sample(c("a", "b", "c", "d"), sample(1:80, 1), replace = TRUE), collapse = ""))
  }
  queries <- c("!", "a", "ba", "aba", strrep("a", 255), strrep("ab", 127), words(256))
  canonical <- c("a", "b", "b", "aab", strrep("a", 254), strrep("ba", 127), words(512))
  expect_exhaustive_wqx(queries, canonical)
  expect_exhaustive_wqx(c(queries, strrep("a", 256)), canonical)
})

test_that("native candidate selection keeps ties and rejects unsafe inputs", {
  shortlist <- function(queries, canonical) .Call(C_wqx_candidates, queries, canonical, 1L)
  expect_identical(shortlist("a", c("a", "b", "a")), list(c(1L, 3L)))
  expect_identical(shortlist("!", c("a", "b", "a")), list(1:3))
  expect_error(shortlist("a", strrep("a", 256)), "255 bytes")
  expect_error(shortlist("\u03b1", "a"), "ASCII")
  expect_error(shortlist(rep("a", 129), "a"), "128 names")
})

test_that("shared WQX distances cover only unchanged keys and never freeze acceptance or CAS evidence", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  distance <- stringdist::stringdist
  scored <- character()
  local_mocked_bindings(
    stringdist = function(a, b, ...) {
      scored <<- union(scored, a)
      distance(a, b, ...)
    },
    .package = "stringdist"
  )
  first <- match_wqx(c("Arsenick", "zzzzz"), mock_dict, threshold = 1)
  expect_identical(first$match_tier, c("none", "none"))
  scored <- character()
  changed <- mock_dict
  changed$cas_number[1] <- "7732-18-5"
  mixed <- match_wqx(c("zzzzz", " ARSENICK ", "new-key", "Arsenick"), changed, threshold = 1)
  expect_identical(scored, "new-key")
  expect_identical(mixed$match_distance[c(2, 1, 4)], first$match_distance[c(1, 2, 1)])
  hit <- match_wqx("Arsenick", changed)
  expect_identical(hit$match_tier, "fuzzy")
  expect_identical(hit$wqx_cas, "7732-18-5")
  reordered <- changed[rev(seq_len(nrow(changed))), ]
  scored <- character()
  expect_identical(match_wqx("Arsenick", reordered, threshold = 1)$match_distance, first$match_distance[1])
  expect_identical(scored, "arsenick")
  withr::local_options(concert.chemical_cache = FALSE)
  scored <- character()
  match_wqx("zzzzz", mock_dict, threshold = 1)
  expect_identical(scored, "zzzzz")
})

test_that("stage_curate refreshes fuzzy scores only when requested", {
  withr::local_options(concert.chemical_cache = withr::local_tempdir())
  local_mocked_bindings(load_wqx_dictionary = function(...) mock_dict)
  local_mocked_bindings(ct_chemical_search_equal_bulk = function(...) tibble::tibble(), .package = "ComptoxR")
  distance <- stringdist::stringdist
  scored <- 0L
  local_mocked_bindings(
    stringdist = function(a, b, ...) {
      scored <<- scored + length(a)
      distance(a, b, ...)
    },
    .package = "stringdist"
  )
  data <- tibble::tibble(chemical = "zzzzz")
  state <- list(
    cleaning_result = list(cleaned_data = data),
    clean_data = data,
    merged_chemical_tags = list(chemical = "Other")
  )
  first <- stage_curate(state)
  expect_gt(scored, 0L)
  scored <- 0L
  expect_identical(stage_curate(state)$resolution_state, first$resolution_state)
  expect_equal(scored, 0L)
  expect_identical(stage_curate(state, refresh_cache = TRUE)$resolution_state, first$resolution_state)
  expect_gt(scored, 0L)
})

test_that("mixed WQX batches keep compact names on the shortlist and restore input order", {
  withr::local_options(concert.chemical_cache = FALSE)
  canonical <- sprintf("compound%04d", seq_len(320))
  dictionary <- tibble::tibble(name = canonical, canonical_name = canonical, type = "canonical")
  plain <- paste0(canonical[1:260], "x")
  queries <- c("arsen\u00efc", plain[1:127], strrep("b", 256), plain[128:260], plain[1])
  best <- apply(stringdist::stringdistmatrix(queries, canonical, method = "jw"), 1L, min)
  distance <- stringdist::stringdist
  comparisons <- 0L
  local_mocked_bindings(
    stringdist = function(a, b, ...) {
      comparisons <<- comparisons + sum(a %in% plain)
      distance(a, b, ...)
    },
    .package = "stringdist"
  )
  out <- match_wqx(queries, dictionary, threshold = 1)
  expect_identical(out$input_name, queries)
  expect_identical(out$match_distance, best)
  expect_equal(comparisons, length(plain))
})
