# Bind grouped decisions to pre-edit evidence, including the raw spelling and
# split lineage. Only row identifiers and check timestamps can vary.
review_group_ids <- function(state, idx) {
  if (!length(idx)) {
    return(character())
  }
  # Harmonization rewrites the script baseline after decisions are applied.
  rs <- state$review_automated_state %||% state$script_baseline_state %||% state$resolution_state
  original <- rs$original_row_id[idx] %||% idx
  raw <- state$clean_data
  if ("original_row_id" %in% names(raw)) {
    original <- match(original, raw$original_row_id)
  }
  fields <- setdiff(names(rs), c("id", "original_row_id", grep("^source_id_.*_checked_at$", names(rs), value = TRUE)))
  key <- rs[idx, fields, drop = FALSE]
  for (field in intersect(c("pubchem_query_details", "resolver_query_details"), fields)) {
    key[[field]] <- gsub('"original_row_id":("[0-9]+"|[0-9]+)', '"original_row_id":null', key[[field]], perl = TRUE)
  }
  for (field in intersect(names(state$tag_map), names(raw))) {
    key[[paste0(".raw.", field)]] <- raw[[field]][original]
  }
  groups <- vctrs::vec_group_id(key)
  first <- which(!duplicated(groups))
  cols <- as.list(key[sort(names(key))])
  # Transpose bounded batches to preserve the exact named list used for
  # persisted decisions. Classed columns require their own [[ methods.
  plain <- vapply(
    cols,
    function(x) is.null(attributes(x)) && typeof(x) %in% c("character", "integer", "logical", "double"),
    logical(1)
  )
  # A scope hold on one row adds this optional column to the whole table.
  # Keep earlier group keys for rows where no scope evidence was added.
  hash_key <- function(row) {
    if (identical(row[["identity_scope"]], NA_character_)) {
      row$identity_scope <- NULL
    }
    digest::digest(row, algo = "sha256")
  }
  if (length(cols) && all(plain)) {
    hashes <- character(length(first))
    for (batch in split(seq_along(first), ceiling(seq_along(first) / 256L))) {
      rows <- purrr::transpose(lapply(cols, `[`, first[batch]))
      hashes[batch] <- vapply(rows, hash_key, character(1), USE.NAMES = FALSE)
    }
  } else {
    hashes <- vapply(first, function(i) hash_key(lapply(cols, `[[`, i)), character(1))
  }
  hashes[groups]
}

summarize_review_groups <- function(pending) {
  ids <- pending$review_group
  first <- which(!duplicated(ids))
  members <- split(pending$row_index, factor(ids, levels = ids[first]))
  rows <- vapply(members, paste, character(1), collapse = "; ", USE.NAMES = FALSE)
  summary <- pending[first, setdiff(names(pending), "row_index"), drop = FALSE]
  summary$n_rows <- unname(lengths(members))
  summary$source_rows <- rows
  priority <- match(summary$priority, c("critical", "high", "medium", "low"))
  summary[order(priority, -summary$n_rows), ]
}

similarity_groups <- function(state) {
  low <- low_similarity_rows(state)
  idx <- low$position
  rs <- state$resolution_state
  cas <- first_tag_col(state$merged_chemical_tags, "CASRN")
  low$casrn <- if (is.na(cas)) rep(NA_character_, length(idx)) else as.character(rs[[cas]][idx])
  low$review_group <- review_group_ids(state, idx)
  low$position <- NULL
  # This is a ranking hint only. Never split registry names or confirm a match here.
  parts <- strsplit(tolower(low$name), ";|,[[:space:]]+")
  owner <- rep(seq_along(parts), lengths(parts))
  matches <- trimws(unlist(parts, use.names = FALSE)) == tolower(low$preferred_name)[owner]
  alias <- tabulate(owner[which(matches)], nbins = length(parts)) > 0L
  low$priority <- ifelse(alias, "low", "medium")
  summarize_review_groups(low)
}

review_details <- function(summary) {
  esc <- function(x) htmltools::htmlEscape(dplyr::coalesce(as.character(x), ""))
  if (nrow(summary)) {
    with(
      summary,
      paste0(
        "<details><summary>",
        esc(priority),
        " &middot; ",
        n_rows,
        " &times; ",
        esc(name),
        " &nbsp; ",
        esc(casrn),
        " &middot; ",
        esc(pending_type),
        "</summary><p>",
        esc(candidates),
        "</p><p>",
        esc(identity_blockers),
        " ",
        esc(verification_status),
        " ",
        esc(verification_reason),
        "</p><p>Source rows ",
        source_rows,
        "</p><code>",
        review_group,
        "</code></details>"
      )
    )
  }
}

summarize_pending_groups <- function(pending, state) {
  if (!nrow(pending)) {
    pending$review_group <- character()
  }
  fields <- c(
    "review_group",
    "pending_type",
    "name",
    "casrn",
    "candidates",
    "identity_blockers",
    "verification_status",
    "verification_reason"
  )
  held <- pending$row_index[pending$verification_reason %in% "cas_family_conflict"]
  high <- high_priority_cas_rows(state, held)
  priority_groups <- pending$review_group[pending$row_index %in% high]
  pending$priority <- dplyr::case_when(
    pending$review_group %in% priority_groups ~ "high",
    pending$verification_reason %in% "generic_description" ~ "critical",
    pending$verification_reason %in%
      "cas_lookup_failed" |
      pending$verification_status %in% "conflicting_identity" ~ "high",
    TRUE ~ "medium"
  )
  summarize_review_groups(pending[c("row_index", fields, "priority")])
}

write_review_groups <- function(summary, low, out_dir) {
  readr::write_csv(summary, file.path(out_dir, "review_groups.csv"), na = "")
  readr::write_csv(low, file.path(out_dir, "similarity_groups.csv"), na = "")
  writeLines(
    c(
      '<!doctype html><meta charset="utf-8"><title>Grouped chemical review</title>',
      "<style>body{font:16px system-ui;max-width:68rem;margin:auto;padding:2rem;overflow-wrap:anywhere}
    details{padding:.65rem;border-bottom:1px solid #ddd}summary{cursor:pointer}code{font-size:13px}</style>",
      "<h1>Grouped chemical review</h1>",
      sprintf(
        "<p>%d pending rows in %d groups. Expand a group for its source rows and decision key.</p>",
        sum(summary$n_rows),
        nrow(summary)
      ),
      review_details(summary),
      sprintf("<h2>Accepted low-similarity matches (%d groups)</h2>", nrow(low)),
      if (nrow(low)) {
        review_details(dplyr::mutate(
          low,
          pending_type = "low_similarity",
          candidates = paste(dtxsid, preferred_name),
          identity_blockers = "",
          verification_status = "",
          verification_reason = ""
        ))
      }
    ),
    file.path(out_dir, "review_groups.html"),
    useBytes = TRUE
  )
}
