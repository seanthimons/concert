# wqx_matching.R
# Three-tier WQX Characteristic Name matcher
#
# Tier 1: exact canonical lookup (O(1) named vector)
# Tier 2: alias lookup resolving to canonical_name (O(1) named vector)
# Tier 3: Jaro-Winkler fuzzy fallback against canonical names only

#' Normalize WQX lookup keys
#'
#' WQX includes PAH locant variants that differ only by whitespace or bracket
#' style, e.g. `benzo (a) anthracene`, `benzo(a) anthracene`, and
#' `Benzo[a]anthracene`. Normalize those variants before exact/alias lookup so
#' they do not fall through to isotope-adjacent fuzzy matches.
#'
#' @param x Character vector of raw WQX/name values.
#' @return Character vector normalized for WQX dictionary key lookup.
#' @keywords internal
normalize_wqx_key <- function(x) {
  x <- tolower(trimws(x))
  x <- gsub("\\s*&\\s*", " and ", x, perl = TRUE)

  # Normalize comma spacing inside locant groups only:
  # "(a, h)" -> "(a,h)", "[g, h, i]" -> "[g,h,i]".
  spaced <- grepl("\\s,|,\\s", x, perl = TRUE)
  x[spaced] <- stringr::str_replace_all(
    x[spaced],
    "([\\(\\[])([a-z0-9]+(?:\\s*,\\s*[a-z0-9]+)*)([\\)\\]])",
    function(m) gsub("\\s*,\\s*", ",", m, perl = TRUE)
  )

  # Collapse whitespace before locant groups:
  # "benzo (a)" -> "benzo(a)", "dibenz [g,h,i]" -> "dibenz[g,h,i]".
  x <- gsub(
    "\\s+([\\(\\[])([a-z0-9]+(?:,[a-z0-9]+)*)([\\)\\]])",
    "\\1\\2\\3",
    x,
    perl = TRUE
  )

  # Treat square-bracket and parenthetical locants as lookup-equivalent.
  x <- gsub(
    "\\[([a-z0-9]+(?:,[a-z0-9]+)*)\\]",
    "(\\1)",
    x,
    perl = TRUE
  )

  # Collapse optional space after a locant group:
  # "benzo(a) anthracene" -> "benzo(a)anthracene".
  x <- gsub(
    "\\(([a-z0-9]+(?:,[a-z0-9]+)*)\\)\\s+",
    "(\\1)",
    x,
    perl = TRUE
  )

  x
}

# Isotope labels and congener codes are identity, so fuzzy similarity must not
# bridge them: Prochloraz-d4 is not Prochloraz, PCB 153 is not PCB 138.
identity_token_key <- function(x) {
  tokens <- stringr::str_extract_all(x, IDENTITY_QUALIFIER_PATTERN)
  vapply(tokens, function(t) paste(sort(unique(toupper(gsub("[^[:alnum:]]", "", t)))), collapse = "|"), character(1))
}

# Alphanumeric word tokens, lowercased, in order and with repeats. Locants
# ("1,2-" and "1 2-" alike), o/m/p prefixes and numbers fall out as short or
# digit-bearing tokens. Greek stereo prefixes are spelled out so they survive.
fuzzy_name_tokens <- function(x) {
  x <- stringr::str_replace_all(
    tolower(x),
    c("\u03b1" = "alpha", "\u03b2" = "beta", "\u03b3" = "gamma", "\u03b4" = "delta")
  )
  lapply(strsplit(x, "[^a-z0-9]+"), function(t) t[nzchar(t)])
}

# A multiplier prefix or -ane/-ene/-yne ending that is the only difference
# between two words is substance identity, not a typo: dichlorobenzene is not
# chloro- or trichlorobenzene, ethane is not ethene. Multiplier differences are
# caught even beside a typo; a dropped saturation vowel (benzne) stays a typo.
FUZZY_MULTIPLIER <- "^(?:mono|di|tri|tetra|penta|hexa|hepta|octa|nona|deca)(?=[a-z]{4})"
FUZZY_SATURATION <- "[aey](?=ne$)"
fuzzy_feature_swapped <- function(tok, words, pattern, both_present = TRUE, token_cutoff = 0.15) {
  features <- stringi::stri_extract_first_regex(c(tok, words), pattern)
  features[is.na(features)] <- ""
  differs <- features[-1L] != features[1L]
  if (both_present) {
    differs <- differs & nzchar(features[-1L]) & nzchar(features[1L])
  }
  if (any(differs)) {
    rest <- stringi::stri_replace_first_regex(c(tok, words[differs]), pattern, "")
    differs[differs] <- stringdist::stringdist(rest[1L], rest[-1L], method = "jw", nthread = 1L) <= token_cutoff
  }
  differs
}

# Every token on each side needs a counterpart on the other. Tokens that carry
# positional identity (digits as in locants, or <= 3 characters as in o/m/p,
# cis, E/Z) must match exactly; longer words may differ by a typo. The ordered
# digit tokens must also be identical, so 1,1,2,2- is not 1,1,1,2- and
# 1,2-dichloro-4-nitro is not 1,4-dichloro-2-nitro. This stops dropped or
# different locants, alpha/beta and a shared word hiding a different substance
# (Ethylene bromide vs Ethylene oxide).
fuzzy_tokens_aligned <- function(input, candidate, token_cutoff = 0.15) {
  has_digit <- function(x) grepl("[0-9]", x)
  covered <- function(x, y) {
    y_words <- y[!has_digit(y) & nchar(y) > 3L]
    all(vapply(
      unique(x),
      function(tok) {
        if (tok %in% y) {
          return(TRUE)
        }
        if (has_digit(tok) || nchar(tok) <= 3L || length(y_words) == 0L) {
          return(FALSE)
        }
        y_words <- y_words[
          !fuzzy_feature_swapped(tok, y_words, FUZZY_MULTIPLIER, both_present = FALSE, token_cutoff = token_cutoff) &
            !fuzzy_feature_swapped(tok, y_words, FUZZY_SATURATION, token_cutoff = token_cutoff)
        ]
        length(y_words) > 0L && min(stringdist::stringdist(tok, y_words, method = "jw", nthread = 1L)) <= token_cutoff
      },
      logical(1)
    ))
  }
  a <- fuzzy_name_tokens(input)
  b <- fuzzy_name_tokens(candidate)
  vapply(
    seq_along(a),
    function(i) {
      if (is.na(input[i]) || is.na(candidate[i])) {
        return(FALSE)
      }
      identical(a[[i]][has_digit(a[[i]])], b[[i]][has_digit(b[[i]])]) &&
        covered(a[[i]], b[[i]]) &&
        covered(b[[i]], a[[i]])
    },
    logical(1)
  )
}

# A shared label inflates similarity (Testosterone-13C3 vs Progesterone-13C3),
# so labelled names fuzzy-match only on case/punctuation differences.
# ponytail: drops reordered synonyms like N-ethyl-d5 FOSAA; they go to review.
# Unlabelled names must also agree token by token, so a whole-string JW score
# cannot cross isomers or compounds (see fuzzy_tokens_aligned()).
fuzzy_identity_ok <- function(input, candidate, token_cutoff = 0.15) {
  squash <- function(x) tolower(gsub("[^[:alnum:]]", "", x))
  key <- identity_token_key(input)
  same_text <- squash(input) == squash(candidate)
  key == identity_token_key(candidate) &
    (same_text | (key == "" & fuzzy_tokens_aligned(input, candidate, token_cutoff)))
}

#' Match chemical names against WQX Characteristic Name dictionary
#'
#' Runs a three-tier lookup: (1) exact canonical, (2) alias crosswalk,
#' (3) Jaro-Winkler fuzzy against canonical names only. Returns a tibble
#' with one row per input name.
#'
#' Fuzzy searches reuse nearest distances and ties from the user chemical
#' cache for the same ordered canonical keys. The current input, threshold
#' and dictionary always determine acceptance and CAS evidence. Set
#' `options(concert.chemical_cache = FALSE)` to disable sharing.
#'
#' @param names Character vector of analyte names to match
#' @param dictionary Tibble from load_wqx_dictionary() with columns: name, canonical_name, type,
#'   and optionally cas_number. CAS evidence comes only from canonical entries.
#' @param threshold Numeric similarity threshold for fuzzy acceptance (default 0.85).
#'   Internally converted to JW distance cutoff: distance <= (1 - threshold).
#' @param verbose Logical. If TRUE, emits per-name cli output (default FALSE).
#' @return Tibble with columns: input_name, wqx_name, match_tier, match_distance, alias_type,
#'   wqx_cas, wqx_cas_status, wqx_cas_raw, and wqx_cas_provenance.
#'   wqx_cas contains a single format/checksum-valid canonical-entry CAS, never
#'   an accepted input identity. Status is valid, missing, invalid, or ambiguous.
#'   Distinct nonempty raw canonical values are retained in wqx_cas_raw, separated
#'   by ` | `. Conflicting values yield ambiguous status and missing wqx_cas.
#'   Provenance records `canonical:` followed by the normalized canonical key.
#'   Unmatched inputs have missing CAS status and no provenance.
#' @export
match_wqx <- function(names, dictionary, threshold = 0.85, verbose = FALSE) {
  # --- Empty-input guard ---
  if (length(names) == 0) {
    return(tibble::tibble(
      input_name = character(0),
      wqx_name = character(0),
      match_tier = character(0),
      match_distance = numeric(0),
      alias_type = character(0),
      wqx_cas = character(0),
      wqx_cas_status = character(0),
      wqx_cas_raw = character(0),
      wqx_cas_provenance = character(0)
    ))
  }

  n <- length(names)

  # --- Pre-allocate result vectors ---
  input_name <- names
  wqx_name <- rep(NA_character_, n)
  match_tier <- rep("none", n)
  match_distance <- rep(NA_real_, n)
  alias_type <- rep(NA_character_, n)

  # --- Identify valid inputs (non-NA, non-empty after trimming) ---
  valid_idx <- which(!is.na(names) & trimws(names) != "")

  # --- Normalize once for dictionary key lookup ---
  names_clean <- normalize_wqx_key(names)

  index <- wqx_dictionary_index(dictionary)
  canonical_rows <- index$canonical_rows
  canonical_keys <- index$canonical_keys
  tier1_map <- index$tier1_map
  tier2_map <- index$tier2_map
  tier2_type_map <- index$tier2_type_map
  ambiguous_alias_keys <- index$ambiguous_alias_keys

  # --- Tier 1: Exact canonical match ---
  tier1_hits <- tier1_map[names_clean[valid_idx]]
  tier1_resolved <- valid_idx[!is.na(tier1_hits)]
  unresolved_idx <- valid_idx[is.na(tier1_hits)]

  if (length(tier1_resolved) > 0) {
    wqx_name[tier1_resolved] <- tier1_hits[!is.na(tier1_hits)]
    match_tier[tier1_resolved] <- "exact"
    match_distance[tier1_resolved] <- NA_real_
    alias_type[tier1_resolved] <- NA_character_
  }

  # --- Tier 2: Alias lookup ---
  tier2_hits <- tier2_map[names_clean[unresolved_idx]]
  tier2_types <- tier2_type_map[names_clean[unresolved_idx]]
  tier2_resolved <- unresolved_idx[!is.na(tier2_hits)]
  # Ambiguous aliases remain unresolved rather than escaping their tie through
  # a fuzzy match to one of the competing canonical names.
  still_unresolved_idx <- unresolved_idx[
    is.na(tier2_hits) &
      !names_clean[unresolved_idx] %in% ambiguous_alias_keys
  ]

  if (length(tier2_resolved) > 0) {
    resolved_hits <- tier2_hits[!is.na(tier2_hits)]
    resolved_types <- tier2_types[!is.na(tier2_hits)]
    wqx_name[tier2_resolved] <- resolved_hits
    match_tier[tier2_resolved] <- "alias"
    match_distance[tier2_resolved] <- NA_real_
    alias_type[tier2_resolved] <- resolved_types
  }

  # --- Tier 3: Fuzzy Jaro-Winkler match (canonical names only) ---
  # Only runs on unresolved remainder after tiers 1 and 2.
  nearest_candidate <- rep(NA_character_, n)

  if (length(still_unresolved_idx) > 0 && nrow(canonical_rows) > 0) {
    nearest <- nearest_wqx_keys(names_clean[still_unresolved_idx], canonical_keys)
    best_dist <- nearest$distance
    best_match <- canonical_rows$name[nearest$position]
    # Identity checks use the original spelling, even for identical distance keys.
    accepted <- best_dist <= (1 - threshold) & !nearest$tied
    eligible <- which(accepted)
    accepted[eligible] <- fuzzy_identity_ok(
      names[still_unresolved_idx[eligible]],
      best_match[eligible],
      token_cutoff = min(1 - threshold, 0.15)
    )

    # Vectorized assignment: all unresolved positions get distance and nearest candidate
    match_distance[still_unresolved_idx] <- best_dist
    nearest_candidate[still_unresolved_idx] <- best_match

    # Accepted fuzzy matches: assign wqx_name and tier in one batch operation
    fuzzy_pos <- still_unresolved_idx[accepted]
    if (length(fuzzy_pos) > 0) {
      wqx_name[fuzzy_pos] <- best_match[accepted]
      match_tier[fuzzy_pos] <- "fuzzy"
    }
    # Rejected positions: match_tier stays "none", wqx_name stays NA
  }

  # Canonical-entry CAS is lookup evidence only. Resolve aliases by the selected
  # normalized canonical key, and inspect every canonical row for that key.
  # Never take the first CAS from duplicated/conflicting dictionary entries.
  wqx_cas <- rep(NA_character_, n)
  wqx_cas_status <- rep("missing", n)
  wqx_cas_raw <- rep(NA_character_, n)
  wqx_cas_provenance <- rep(NA_character_, n)
  matched_idx <- which(!is.na(wqx_name))
  selected_keys <- normalize_wqx_key(wqx_name[matched_idx])
  canonical_groups <- split(seq_len(nrow(canonical_rows)), canonical_keys)
  canonical_cas <- if ("cas_number" %in% colnames(canonical_rows)) {
    trimws(as.character(canonical_rows$cas_number))
  } else {
    rep(NA_character_, nrow(canonical_rows))
  }
  # Work once per selected key, then assign all matching inputs together.
  for (key in unique(selected_keys)) {
    positions <- matched_idx[selected_keys == key]
    wqx_cas_provenance[positions] <- paste0("canonical:", key)
    values <- canonical_cas[canonical_groups[[key]]]
    values <- sort(unique(values[!is.na(values) & nzchar(values)]))
    if (length(values) == 0) {
      next
    }
    wqx_cas_raw[positions] <- paste(values, collapse = " | ")
    if (length(values) > 1) {
      wqx_cas_status[positions] <- "ambiguous"
    } else if (isTRUE(is_cas(values))) {
      wqx_cas[positions] <- values
      wqx_cas_status[positions] <- "valid"
    } else {
      wqx_cas_status[positions] <- "invalid"
    }
  }

  # --- Verbose per-name logging ---
  # Emit one cli message per valid input; extract subsets by tier for batch processing.
  if (verbose && length(valid_idx) > 0) {
    exact_idx <- valid_idx[match_tier[valid_idx] == "exact"]
    alias_idx <- valid_idx[match_tier[valid_idx] == "alias"]
    fuzzy_idx <- valid_idx[match_tier[valid_idx] == "fuzzy"]
    none_idx <- valid_idx[match_tier[valid_idx] == "none"]

    # cli glue interpolation operates on vectors: each element becomes one message line
    if (length(exact_idx) > 0) {
      mapply(
        function(inp, wqx) cli::cli_alert_success("'{inp}' -> '{wqx}' [exact]"),
        input_name[exact_idx],
        wqx_name[exact_idx]
      )
    }
    if (length(alias_idx) > 0) {
      mapply(
        function(inp, wqx, atype) cli::cli_alert_success("'{inp}' -> '{wqx}' [alias/{atype}]"),
        input_name[alias_idx],
        wqx_name[alias_idx],
        alias_type[alias_idx]
      )
    }
    if (length(fuzzy_idx) > 0) {
      mapply(
        function(inp, wqx, dist) {
          cli::cli_alert_success("'{inp}' -> '{wqx}' [fuzzy, dist={sprintf('%.3f', dist)}]")
        },
        input_name[fuzzy_idx],
        wqx_name[fuzzy_idx],
        match_distance[fuzzy_idx]
      )
    }
    if (length(none_idx) > 0) {
      mapply(
        function(inp, cand, dist) {
          if (!is.na(dist)) {
            cli::cli_alert_warning("'{inp}' -> unresolved (nearest: '{cand}', dist={sprintf('%.3f', dist)})")
          } else {
            cli::cli_alert_warning("'{inp}' -> unresolved (no candidates)")
          }
        },
        input_name[none_idx],
        nearest_candidate[none_idx],
        match_distance[none_idx]
      )
    }
  }

  # --- Summary logging (always emitted) ---
  n_exact <- sum(match_tier == "exact", na.rm = TRUE)
  n_alias <- sum(match_tier == "alias", na.rm = TRUE)
  n_fuzzy <- sum(match_tier == "fuzzy", na.rm = TRUE)
  n_none <- sum(match_tier == "none", na.rm = TRUE)
  cli::cli_inform(c(
    "v" = "WQX match complete: {n_exact} exact, {n_alias} alias, {n_fuzzy} fuzzy, {n_none} unresolved"
  ))

  # --- Return tibble ---
  tibble::tibble(
    input_name = names,
    wqx_name = wqx_name,
    match_tier = match_tier,
    match_distance = match_distance,
    alias_type = alias_type,
    wqx_cas = wqx_cas,
    wqx_cas_status = wqx_cas_status,
    wqx_cas_raw = wqx_cas_raw,
    wqx_cas_provenance = wqx_cas_provenance
  )
}

# Keep only the last dictionary. A different dictionary (including changed CAS
# evidence) replaces it, even within the same session.
wqx_dictionary_index <- local({
  previous <- NULL
  index <- NULL
  function(dictionary) {
    if (!is.null(index) && identical(previous, dictionary)) {
      return(index)
    }
    # --- Build hash tables from dictionary ---
    # Tier 1: canonical rows only
    canonical_rows <- dictionary[dictionary$type == "canonical", ]

    priority <- c(standardize = 1L, synonym = 2L, retired = 3L)
    aliases <- dictionary[dictionary$type %in% names(priority), ]
    aliases <- aliases[order(priority[as.character(aliases$type)]), ]

    # Many aliases have the same canonical target. Normalize each distinct
    # spelling once, retaining the dictionary's original canonical order.
    spellings <- unique(c(canonical_rows$name, aliases$name, aliases$canonical_name))
    keys <- normalize_wqx_key(spellings)
    canonical_keys <- keys[match(canonical_rows$name, spellings)]
    alias_keys <- keys[match(aliases$name, spellings)]
    targets <- keys[match(aliases$canonical_name, spellings)]

    # Compare each alias with the first row at its highest priority.
    # Conflicting top targets cannot resolve through a lower tier or fuzzy hit.
    first <- match(alias_keys, alias_keys)
    top <- aliases$type == aliases$type[first]
    different <- targets != targets[first] | xor(is.na(targets), is.na(targets[first]))
    ambiguous_alias_keys <- unique(alias_keys[which(top & different)])
    keep <- !duplicated(alias_keys) & !alias_keys %in% ambiguous_alias_keys
    tier1_map <- stats::setNames(canonical_rows$name, canonical_keys)
    tier2_map <- stats::setNames(aliases$canonical_name[keep], alias_keys[keep])
    tier2_type_map <- stats::setNames(aliases$type[keep], alias_keys[keep])

    previous <<- dictionary
    index <<- list(
      canonical_rows = canonical_rows,
      canonical_keys = canonical_keys,
      tier1_map = tier1_map,
      tier2_map = tier2_map,
      tier2_type_map = tier2_type_map,
      ambiguous_alias_keys = ambiguous_alias_keys
    )
    index
  }
})

# Each bit says whether a character occurs at least k times. The dot product
# counts shared occurrences. Grouping non-ASCII characters and allowing all
# excess occurrences to match can only overestimate the number of matches.
wqx_character_counts <- function(keys) {
  vapply(
    enc2utf8(keys),
    function(key) tabulate(pmin.int(utf8ToInt(key), 128L), nbins = 128L),
    integer(128L),
    USE.NAMES = FALSE
  )
}

wqx_character_index <- function(canonical) {
  counts <- wqx_character_counts(canonical)
  limits <- pmin.int(apply(counts, 1L, max), 8L)
  bins <- rep.int(seq_along(limits), limits)
  levels <- sequence(limits)
  bits <- counts[bins, , drop = FALSE] >= levels
  n <- nchar(canonical)
  storage.mode(bits) <- "double"
  list(bits = bits, bins = bins, levels = levels, extra = n - colSums(bits), inverse = 1 / n)
}

wqx_possible_matches <- function(queries, canonical, index) {
  counts <- wqx_character_counts(queries)
  bits <- counts[index$bins, , drop = FALSE] >= index$levels
  n <- nchar(queries)
  extra <- n - colSums(bits)
  shared <- crossprod(index$bits, bits)

  lapply(seq_along(queries), function(i) {
    # With stringdist's default p = 0, Jaro similarity is at most
    # (m / len1 + m / len2 + 1) / 3 for at most m shared characters.
    m <- shared[, i] + pmin.int(index$extra, extra[i])
    lower <- (2 - m * (index$inverse + 1 / n[i])) / 3
    # A small sample establishes an attainable score. Keep every candidate
    # that can beat or tie it, in dictionary order, including rounding slack.
    seed <- order(lower, method = "radix")[seq_len(32L)]
    score <- min(stringdist::stringdist(queries[i], canonical[seed], method = "jw", nthread = 1L))
    which(lower <= score + 2e-12)
  })
}

nearest_wqx_keys <- function(keys, canonical) {
  queries <- unique(keys)
  # Positions depend on key order. CAS evidence, aliases, spelling checks
  # and thresholds are applied outside this cache, even for repeat queries.
  path <- chemical_cache_path("wqx", list("jw-v1", utils::packageVersion("stringdist"), canonical))
  hashes <- if (!is.null(path)) {
    utf8 <- enc2utf8(queries)
    if ("getVDigest" %in% getNamespaceExports("digest")) {
      digest::getVDigest("sha256")(utf8, serialize = FALSE)
    } else {
      vapply(utf8, digest::digest, character(1), algo = "sha256", serialize = FALSE, USE.NAMES = FALSE)
    }
  }
  cached <- read_chemical_cache(path, hashes)$rows
  pending <- if (NROW(cached)) which(!hashes %in% cached$.query) else seq_along(queries)
  if (length(pending)) {
    fresh <- score_wqx_keys(queries[pending], canonical)
    if (!is.null(path)) {
      fresh$.query <- hashes[pending]
      checkpoint_chemicals(path, fresh$.query, fresh)
    }
    cached <- dplyr::bind_rows(cached, fresh)
  }
  idx <- match(keys, queries)
  if (!is.null(path)) {
    idx <- match(hashes[idx], cached$.query)
  }
  list(position = cached$position[idx], distance = cached$distance[idx], tied = cached$tied[idx])
}

score_wqx_keys <- function(queries, canonical) {
  position <- integer(length(queries))
  distance <- numeric(length(queries))
  tied <- logical(length(queries))
  # Skip index construction for small requests or empty strings.
  large <-
    length(canonical) >= 256L &&
    length(queries) >= 64L &&
    all(nzchar(canonical)) &&
    all(nzchar(queries)) &&
    !anyNA(canonical) &&
    !anyNA(queries)
  # The native shortlist uses one byte per position. Keep the general
  # Unicode path for names outside that range.
  compact <- function(x) nchar(x, type = "bytes") <= 255L & stringi::stri_enc_isascii(x)
  # A long or Unicode name should not disqualify its neighbours. Keep
  # original indices so both paths write results in the caller's order.
  native <- if (large && all(compact(canonical))) compact(queries) else rep(FALSE, length(queries))
  blocks <- function(i) split(i, ceiling(seq_along(i) / 128L))
  general <- which(!native)
  index <- NULL
  for (rows in c(blocks(which(native)), blocks(general))) {
    candidates <- if (native[rows[1L]]) {
      .Call(C_wqx_candidates, queries[rows], canonical, getOption("sd_num_thread", 1L))
    } else if (!large || length(general) < 64L) {
      rep(list(seq_along(canonical)), length(rows))
    } else {
      if (is.null(index)) {
        index <- wqx_character_index(canonical)
      }
      wqx_possible_matches(queries[rows], canonical, index)
    }
    sizes <- lengths(candidates)
    distances <- stringdist::stringdist(
      rep.int(queries[rows], sizes),
      canonical[unlist(candidates, use.names = FALSE)],
      method = "jw"
    )
    offset <- 0L
    for (i in seq_along(rows)) {
      values <- distances[offset + seq_len(sizes[i])]
      offset <- offset + sizes[i]
      j <- which.min(values)
      best <- candidates[[i]][j]
      position[rows[i]] <- best
      distance[rows[i]] <- values[j]
      close <- candidates[[i]][abs(values - values[j]) <= 1e-12]
      tied[rows[i]] <- any(canonical[close] != canonical[best])
    }
  }
  tibble::tibble(position = position, distance = distance, tied = tied)
}
