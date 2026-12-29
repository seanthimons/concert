# Only pipeline-owned projections provide WQX review evidence. Raw input columns
# with matching names do not acquire an evidence role through their names.
wqx_review_columns <- function(df, fields = wqx_candidate_fields()) {
  cols <- unlist(
    lapply(find_dtxsid_cols(df), function(col) {
      vapply(fields, function(field) source_field_column(col, field), character(1))
    }),
    use.names = FALSE
  )
  intersect(unique(cols), names(df))
}

wqx_pending_field <- function(df, rows, field) {
  cols <- wqx_review_columns(df, field)
  out <- rep(NA_character_, length(rows))
  if (!length(cols)) {
    return(out)
  }

  # Test presence by column. Preserve the original text, including spaces.
  values <- lapply(cols, function(col) as.character(df[[col]][rows]))
  present <- lapply(values, function(x) !is.na(x) & nzchar(trimws(x)))
  count <- Reduce(`+`, present)
  for (j in seq_along(cols)) {
    single <- present[[j]] & count == 1L
    out[single] <- values[[j]][single]
  }

  # Only rows with competing sources need column labels.
  many <- which(count > 1L)
  out[many] <- vapply(
    many,
    function(i) {
      keep <- vapply(present, `[`, logical(1), i)
      paste(paste0(cols[keep], "=", vapply(values[keep], `[`, character(1), i)), collapse = "; ")
    },
    character(1)
  )
  out
}

# Registry membership of a vocabulary-derived candidate does not establish
# correspondence with the source. An explicit scoped decision can establish it.
wqx_correspondence_blockers <- function(df) {
  selected <- as.character(identity_col(df, "consensus_dtxsid"))
  required <- !is.na(selected) & nzchar(trimws(selected)) & !identity_decision_current_rows(df)
  evidence <- independent <- rep(FALSE, nrow(df))
  # WQX-only evidence has no ID. An independent match must have one, so
  # the same column cannot count as both kinds of evidence on a given row.
  for (col in find_dtxsid_cols(df)) {
    value <- as.character(df[[col]])
    tier <- identity_col(df, source_field_column(col, "source_tier"))
    pref <- as.character(identity_col(df, source_field_column(col, "preferredName")))
    evidence <- evidence | is_wqx_evidence_only(value, tier, pref)
    independent <- independent |
      (!is.na(value) & value == selected & !is.na(tier) & !tier %in% c("manual", "manual_entry", "source_metadata"))
  }
  required & evidence & !independent
}
