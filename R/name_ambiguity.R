# Read the versioned local evidence before the live search's uniqueness filter.
# A shadow read must never invalidate cache entries, including during a refresh.
ambiguity_local_hits <- function(queries) {
  path <- cichem_path()
  queries <- unique(queries[!is.na(queries)])
  hits <- NULL
  checked <- character()
  if (!is.null(path) && length(queries)) {
    cache <- chemical_cache_path("cichem", cichem_version(path))
    stored <- read_chemical_cache(cache, queries, refresh = FALSE)
    checked <- stored$queried
    hits <- stored$rows
    missing <- setdiff(queries, checked)
    if (length(missing)) {
      fresh <- tryCatch(cipher_lookup(missing, path = path), error = function(e) NULL)
      if (!is.null(fresh)) {
        checked <- queries
        names(fresh)[names(fresh) == "query"] <- ".query"
        hits <- dplyr::bind_rows(hits, fresh[c(".query", "preferred_name", "dtxsids", "matched_by")])
      }
    }
  }
  out <- tibble::tibble(
    query = queries,
    status = dplyr::if_else(queries %in% checked, "miss", "unavailable"),
    n = 0L,
    ids = NA_character_,
    labels = NA_character_,
    methods = NA_character_
  )
  if (!NROW(hits)) {
    return(out)
  }
  out$status[out$query %in% hits$.query] <- "no_active_id"
  candidates <- tibble::tibble(
    query = hits$.query,
    id = hits$dtxsids,
    label = hits$preferred_name,
    method = hits$matched_by
  ) |>
    tidyr::unnest_longer(id) |>
    dplyr::filter(grepl("^DTXSID[0-9]+$", id)) |>
    dplyr::distinct(query, id, .keep_all = TRUE)
  if (!nrow(candidates)) {
    return(out)
  }
  summary <- candidates |>
    dplyr::summarise(
      n = dplyr::n(),
      ids = paste(id, collapse = "; "),
      labels = paste(label, collapse = "; "),
      methods = paste(method, collapse = "; "),
      .by = query
    )
  i <- match(summary$query, out$query)
  out$status[i] <- "hit"
  out[i, c("n", "ids", "labels", "methods")] <- summary[-1]
  out
}

# Require the same family, not just two labels ending in a plural.
# Plurals and inverted word order can describe the same registry class.
ambiguity_family <- function(x) {
  x <- tolower(trimws(x))
  x <- sub("^([a-z]+)s?, ([a-z]+)$", r"(\2 \1)", x)
  x <- sub("^polyacrylates?$", "acrylic polymer", x)
  x <- sub("^alcohol ethoxylates?$", "ethoxylated alcohol", x)
  sub("s$", "", x)
}

name_scope <- function(name, preferred) {
  broad <- grepl(
    r"((?i)^(?:[a-z]+(?:ates|ides|ites)|distillates?|(?:ethoxylated |aliphatic )?alcohols?|alcohol ethoxylates?|glycol(?: ethers?)?|ammonium salts?|fatty acids?|acrylic polymers?)$)",
    name,
    perl = TRUE
  )
  dplyr::case_when(
    !broad ~ NA_character_,
    is.na(preferred) ~ "unknown",
    ambiguity_family(name) == ambiguity_family(preferred) ~ "class_match",
    TRUE ~ "narrower"
  )
}

name_ambiguity_report <- function(state) {
  rs <- state$resolution_state
  tags <- unlist(state$tag_map)
  names_in <- intersect(names(tags)[tags == "Name"], names(rs))
  if (!length(names_in)) {
    return(NULL)
  }
  fields <- find_dtxsid_cols(rs)
  sources <- vapply(fields, tagged_lookup_source, character(1), column_tags = tags)
  sources[fields == "dtxsid"] <- names_in[1]
  rows <- lapply(names_in, function(col) {
    field <- fields[match(col, sources)]
    lookup <- function(prefix) identity_col(rs, source_field_column(field, prefix))
    tibble::tibble(
      position = seq_len(nrow(rs)),
      original_row_id = rs$original_row_id %||% seq_len(nrow(rs)),
      column = col,
      name = as.character(rs[[col]]),
      dtxsid = lookup("dtxsid"),
      preferred = lookup("preferredName"),
      match_type = lookup("searchName"),
      name_lookup_audit = lookup("name_lookup_audit"),
      name_tier = lookup("source_tier"),
      consensus = identity_col(rs, "consensus_status"),
      accepted_dtxsid = state$accepted_identity_state$accepted_dtxsid
    )
  }) |>
    dplyr::bind_rows()
  # Use the audit's pre-strip spelling, keeping each tagged field and synonym separate.
  audit <- state$cleaning_result$audit_trail
  audit <- audit[which(audit$step == "strip_terminal_enclosures"), ]
  key <- function(row, field, name) paste(row, field, sub("[,;*_-]+$", "", trimws(name)), sep = "\r")
  a <- match(key(rows$original_row_id, rows$column, rows$name), key(audit$row_id, audit$field, audit$new_value))
  rows$original_query <- audit$original_value[a]
  content <- stringr::str_match(rows$original_query, r"(.*[\[(]([^()\[\]]+)[)\]]\s*$)")[, 2]
  qualifies <- grepl(
    r"((?i)\b(?:petroleum|naphtha|hydrotreated|hydrocracked|dewaxed|refined|paraffinic|naphthenic|cracked|fraction|crystalline|amorphous|copolymer|ethoxylated|propoxylated|mineral oil)\b)",
    content,
    perl = TRUE
  )
  rows$original_query[!qualifies] <- NA_character_
  # A registry can put the process outside the feedstock parentheses.
  variant <- sub(r"((?i)\((petroleum),\s*([^()]+)\)$)", r"((\1), \2)", rows$original_query, perl = TRUE)
  variant[variant == rows$original_query] <- NA_character_
  local <- ambiguity_local_hits(c(rows$original_query, variant, searchable_name(rows$name)))
  first <- match(rows$original_query, local$query)
  second <- match(variant, local$query)
  rows$original_status <- local$status[first]
  # Only an explicit miss permits the next lookup. An ambiguous result stops here.
  chosen <- first
  missing <- which(rows$original_status == "miss")
  chosen[missing] <- second[missing]
  fallback <- which(is.na(chosen) | local$status[chosen] == "miss")
  chosen[fallback] <- match(rows$name[fallback], local$query)
  rows$shadow_status <- local$status[chosen]
  rows$shadow_query <- local$query[chosen]
  rows$shadow_query[local$status[chosen] %in% "unavailable"] <- NA_character_
  rows$shadow_ids <- local$ids[chosen]
  rows$shadow_labels <- local$labels[chosen]
  rows$shadow_methods <- local$methods[chosen]
  i <- match(rows$name, local$query)
  rows$local_status <- local$status[i]
  rows$local_n <- local$n[i]
  rows$local_ids <- local$ids[i]
  rows$local_labels <- local$labels[i]
  rows$local_methods <- local$methods[i]
  skeleton <- rows$match_type %in% "InChIKey Skeleton" | !is.na(rows$name_lookup_audit)
  rows$scope <- name_scope(rows$name, rows$preferred)
  unavailable <- rows$local_status %in% "unavailable" & rows$name_tier %in% "exact"
  rows <- rows[
    which(
      rows$local_n > 1L |
        skeleton |
        unavailable |
        !is.na(rows$original_query) |
        (!is.na(rows$scope) & !is.na(rows$dtxsid))
    ),
  ]
  rows$in_local <- stringr::str_detect(
    paste0("; ", rows$local_ids, "; "),
    stringr::fixed(paste0("; ", rows$dtxsid, "; "))
  )
  rows$in_local[is.na(rows$dtxsid) | rows$local_status != "hit"] <- NA
  rows$evidence <- dplyr::case_when(
    !is.na(rows$name_lookup_audit) & is.na(rows$dtxsid) ~ "identifier_mismatch",
    !is.na(rows$name_lookup_audit) ~ "lowercase_retry",
    !is.na(rows$original_query) & is.na(rows$shadow_query) ~ "original_unavailable",
    !is.na(rows$original_query) & rows$shadow_query != rows$name ~ "qualified_name",
    is.na(rows$dtxsid) ~ "no_unique_name_hit",
    !rows$in_local ~ "outside_local_set",
    rows$match_type %in% "Approved Name" & tolower(rows$name) == tolower(rows$preferred) ~ "approved_name",
    rows$match_type %in% c("Expert Validated Synonym", "Synonym from Valid Source") ~ "validated_alias",
    TRUE ~ "alias"
  )
  protected <- identity_col(rs, ".pinned", FALSE) %in%
    TRUE |
    identity_col(rs, ".manual_entry", FALSE) %in% TRUE |
    identity_col(rs, ".resolution_method") %in% c("manual", "user-pick", "bulk-accept") |
    !is.na(identity_col(rs, "row_flag")) |
    identity_decision_current_rows(rs)
  rows$verification <- identity_col(rs, "verification_status")[rows$position]
  rows$action <- dplyr::case_when(
    protected[rows$position] ~ "protected",
    rows$verification %in% "lookup_failed" ~ "retry_lookup",
    is.na(rows$accepted_dtxsid) ~ "pending",
    is.na(rows$dtxsid) | rows$accepted_dtxsid != rows$dtxsid | !rows$consensus %in% "single" ~ "review_evidence",
    rows$evidence %in% c("identifier_mismatch", "outside_local_set") ~ "would_hold",
    rows$shadow_status %in% "unavailable" ~ "check_local",
    rows$scope == "narrower" ~ "would_hold",
    !is.na(rows$original_query) ~ "review_qualifier",
    rows$scope == "class_match" & rows$in_local ~ "retain_class",
    rows$evidence == "approved_name" ~ "retain",
    TRUE ~ "review_alias"
  )
  rows
}
