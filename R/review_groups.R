# Bind grouped decisions to pre-edit evidence, including the raw spelling and
# split lineage. Only row identifiers and check timestamps can vary.
review_group_ids <- function(state, idx) {
  if (!length(idx)) {
    return(character())
  }
  rs <- state$script_baseline_state %||% state$resolution_state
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
  hashes <- vapply(first, function(i) digest::digest(lapply(cols, `[[`, i), algo = "sha256"), character(1))
  hashes[groups]
}

write_review_groups <- function(pending, out_dir) {
  ids <- pending$review_group
  first <- which(!duplicated(ids))
  members <- split(pending$row_index, factor(ids, levels = ids[first]))
  rows <- vapply(members, paste, character(1), collapse = "; ", USE.NAMES = FALSE)
  summary <- pending[first, c("review_group", "pending_type", "name", "casrn", "candidates", "identity_blockers")]
  summary$n_rows <- unname(lengths(members))
  summary$source_rows <- rows
  summary <- summary[order(-summary$n_rows), ]
  readr::write_csv(summary, file.path(out_dir, "review_groups.csv"), na = "")
  esc <- function(x) htmltools::htmlEscape(dplyr::coalesce(as.character(x), ""))
  entries <- if (nrow(summary)) {
    with(
      summary,
      paste0(
        "<details><summary>",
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
        "</p><p>Source rows ",
        source_rows,
        "</p><code>",
        review_group,
        "</code></details>"
      )
    )
  }
  writeLines(
    c(
      '<!doctype html><meta charset="utf-8"><title>Grouped chemical review</title>',
      "<style>body{font:16px system-ui;max-width:68rem;margin:auto;padding:2rem;overflow-wrap:anywhere}
    details{padding:.65rem;border-bottom:1px solid #ddd}summary{cursor:pointer}code{font-size:13px}</style>",
      "<h1>Grouped chemical review</h1>",
      sprintf(
        "<p>%d pending rows in %d groups. Expand a group for its source rows and decision key.</p>",
        nrow(pending),
        nrow(summary)
      ),
      entries
    ),
    file.path(out_dir, "review_groups.html"),
    useBytes = TRUE
  )
}
