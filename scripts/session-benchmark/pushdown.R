source("inst/scripts/curation_snapshots.R", local = TRUE)

# Compare the same keys via a relation. Preserve the position in the filtered
# input separately from source IDs (which can be nonconsecutive or repeated).
sql_partitions <- function(db, df, columns) {
  projection <- df[columns]
  stopifnot(!"bench_position" %in% names(projection))
  projection$bench_position <- seq_len(nrow(df))
  duckdb::duckdb_register(db, "bench_input", projection)
  on.exit(duckdb::duckdb_unregister(db, "bench_input"))
  sql <- paste(
    "SELECT min(bench_position) AS first_row, list(bench_position ORDER BY bench_position) AS positions
     FROM bench_input GROUP BY",
    paste(sql_name(db, columns), collapse = ", "),
    "ORDER BY first_row"
  )
  groups <- DBI::dbGetQuery(db, sql)
  members <- unlist(groups$positions, use.names = FALSE)
  counts <- lengths(groups$positions)
  mapping <- integer(nrow(df))
  mapping[members] <- rep(seq_len(nrow(groups)), counts)
  list(first = groups$first_row, counts = counts, mapping = mapping)
}

sql_review_groups <- function(db, df, original_indices, group_cols) {
  keys <- intersect(group_cols, names(df))
  if (!nrow(df) || !length(keys)) {
    return(concert:::deduplicate_review_rows(df, original_indices, keys))
  }
  groups <- sql_partitions(db, df, keys)
  representative <- original_indices[groups$first]
  display <- df[groups$first, , drop = FALSE]
  display$n_rows <- groups$counts
  list(
    df_display = display,
    dedup_group_map = split(original_indices, groups$mapping),
    display_row_map = representative,
    rep_indices = representative
  )
}

release_cas <- function(df) {
  concert:::dedup_step(concert:::normalize_cas_fields, df, list(casrn = "CASRN"), dedup_cols = "casrn")
}

# Only the repeated CAS projection crosses the boundary. Let the package
# normalize each distinct value and expand its audit back to all parents.
sql_cas_projection <- function(db, df) {
  groups <- sql_partitions(db, df, "casrn")
  unique <- df[groups$first, "casrn", drop = FALSE]
  unique$original_row_id <- seq_len(nrow(unique))
  result <- concert:::normalize_cas_fields(unique, list(casrn = "CASRN"))
  stopifnot(nrow(result$cleaned_data) == nrow(unique))
  for (name in setdiff(names(result$cleaned_data), "original_row_id")) {
    df[[name]] <- result$cleaned_data[[name]][groups$mapping]
  }
  result$cleaned_data <- df
  result$audit_trail <- concert:::remap_audit_to_parent(result$audit_trail, split(df$original_row_id, groups$mapping))
  result
}
