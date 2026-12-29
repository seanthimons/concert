# Project the existing result. No acceptance or lookup work happens here.
snapshot_json <- function(value) {
  as.character(jsonlite::toJSON(value, auto_unbox = TRUE, null = "null", na = "null", digits = NA))
}

snapshot_frame <- function(df) {
  if (
    !is.data.frame(df) || anyDuplicated(tolower(names(df))) || any(tolower(names(df)) %in% c("run_id", "snapshot_row"))
  ) {
    stop("Ambiguous snapshot columns")
  }
  columns <- lapply(df, function(col) {
    if (is.list(col)) {
      return(vapply(col, snapshot_json, character(1), USE.NAMES = FALSE))
    }
    if (is.factor(col)) {
      return(as.character(col))
    }
    if (is.object(col) && !inherits(col, c("Date", "POSIXct"))) {
      stop("Unsupported snapshot type")
    }
    col
  })
  as.data.frame(columns, optional = TRUE, stringsAsFactors = FALSE)
}

# The release normalizer understands paired PubChem IDs, WQX attribution,
# structured query details, ties and parent suggestions. Apply it once per
# distinct vector of evidence. Direct lookup columns are projected in SQL.
snapshot_candidates <- function(rows, tags) {
  ids <- names(tags)[unlist(tags, use.names = FALSE) %in% "DTXSID"]
  wqx <- concert:::wqx_review_columns(rows, "wqx_cas_dtxsid_candidates")
  token <- intersect(
    names(rows),
    c(
      ids,
      wqx,
      grep("^tied_dtxsids($|_)", names(rows), value = TRUE),
      "resolver_dtxsid_candidate",
      "resolver_query_details",
      "pubchem_dtxsid_candidates",
      "pubchem_query_details",
      "parent_dtxsid_candidates"
    )
  )
  active <- rep(FALSE, nrow(rows))
  for (field in token) {
    value <- rows[[field]]
    active <- active | (!is.na(value) & nzchar(value))
  }
  selected <- which(active)
  template <- cbind(data.frame(source_key = character()), concert:::review_candidate_table())
  if (!length(selected)) {
    return(template)
  }
  fields <- intersect(
    names(rows),
    c(
      token,
      "resolver_query",
      "pubchem_query",
      "parent_name_candidate",
      "lookup_evidence_columns",
      sub("^wqx_cas_dtxsid_candidates", "wqx_cas", wqx)
    )
  )
  group <- vctrs::vec_group_loc(rows[selected, fields, drop = FALSE])$loc
  projection <- rows[unique(c(fields, concert::find_dtxsid_cols(rows)))]
  answers <- lapply(group, function(index) {
    source <- projection[selected[index[1]], , drop = FALSE]
    record <- concert:::normalize_review_candidates(source, 1L, ids)
    if (!nrow(record)) {
      return(NULL)
    }
    take <- rep(seq_len(nrow(record)), times = length(index))
    cbind(source_key = rep(rows$source_key[selected[index]], each = nrow(record)), record[take, , drop = FALSE])
  })
  dplyr::bind_rows(template, answers)
}

snapshot_decisions <- function(rows) {
  field <- function(name) {
    if (name %in% names(rows)) rows[[name]] else rep(NA_character_, nrow(rows))
  }
  method <- field(".resolution_method")
  flag <- field("row_flag")
  record <- field("identity_decision_record")
  # The same legacy pick and suggestion methods recognized by mapping_table().
  methods <- c("manual", "manual_wqx", "user-pick", "bulk-accept", "suggested-accept")
  keep <- which(!is.na(flag) | !is.na(record) | field(".pinned") %in% TRUE | method %in% methods)
  data.frame(
    source_key = rows$source_key[keep],
    method = method[keep],
    reason = field(".resolution_reason")[keep],
    row_flag = flag[keep],
    row_flag_reason = field("row_flag_reason")[keep],
    review_note = field("review_note")[keep],
    wqx_override_name = field("wqx_override_name")[keep],
    identity_decision_record = record[keep],
    consensus_dtxsid = rows$consensus_dtxsid[keep],
    accepted_dtxsid = rows$accepted_dtxsid[keep]
  )
}

snapshot_tables <- function(iteration, key) {
  state <- iteration$state
  rows <- state$resolution_state
  identity <- state$accepted_identity_state
  if (
    !is.data.frame(rows) ||
      !nrow(rows) ||
      !is.data.frame(identity) ||
      nrow(identity) != nrow(rows) ||
      !is.data.frame(iteration$recovery) ||
      !ncol(iteration$recovery) ||
      !all(c("original_row_id", "consensus_status", "consensus_dtxsid") %in% names(rows)) ||
      !"accepted_dtxsid" %in% names(identity)
  ) {
    stop("Incomplete resolution state")
  }
  accepted <- iteration$accepted_identity_rows
  if (!is.null(accepted) && !isTRUE(accepted == sum(identity$identity_eligible))) {
    stop("Inconsistent accepted identity count")
  }
  if (
    length(key) != 1L ||
      !key %in% names(rows) ||
      key == "original_row_id" ||
      ("source_key" %in% names(rows) && key != "source_key")
  ) {
    stop("Specify a stable source key")
  }
  keys <- as.character(rows[[key]])
  if (anyNA(keys) || any(!nzchar(trimws(keys))) || anyDuplicated(keys)) {
    stop("Missing or duplicate source key")
  }
  rows$source_key <- keys
  for (field in names(identity)) {
    if (field %in% names(rows) && !identical(rows[[field]], identity[[field]])) {
      stop("Conflicting identity projection")
    }
    rows[[field]] <- identity[[field]]
  }
  link <- function(df, column) {
    if (!is.data.frame(df) || !column %in% names(df)) {
      stop("Missing review lineage")
    }
    id <- df[[column]]
    # Pending rows in the release carry the original source ID, not an R index.
    index <- match(id, rows$original_row_id)
    if (anyNA(index) || anyNA(id) || anyDuplicated(rows$original_row_id[rows$original_row_id %in% id])) {
      stop("Ambiguous review lineage")
    }
    df$source_key <- keys[index]
    df
  }
  pending <- link(iteration$pending, "row_index")
  drift <- iteration$identity_drift
  if (!NROW(drift)) {
    drift <- data.frame(
      original_row_id = integer(),
      multi_analyte_part_index = integer(),
      action = character(),
      scope = character(),
      selected_dtxsid = character(),
      reason = character(),
      evidence_reference = character(),
      recorded_fingerprint = character(),
      current_fingerprint = character(),
      changed_columns = character(),
      decision = character(),
      current_evidence = character()
    )
  }
  tables <- list(
    rows = rows,
    candidate_details = snapshot_candidates(rows, state$merged_chemical_tags),
    decisions_applied = snapshot_decisions(rows),
    pending = pending,
    drift = link(drift, "original_row_id"),
    recovery = iteration$recovery,
    raw = state$raw_df,
    clean = state$clean_data,
    cleaned = state$cleaning_result$cleaned_data,
    cleaning_audit = state$cleaning_result$audit_trail,
    harmonized = state$harmonization_runtime_result$data,
    harmonization_audit = state$harmonization_runtime_result$harmonize_audit,
    toxval = state$toxval_output
  )
  extra <- intersect(
    names(state),
    c(
      "cas_evidence",
      "source_identifier_evidence",
      "identifier_diagnostics",
      "tie_shadow",
      "candidate_evidence",
      "candidate_validation",
      "candidate_review",
      "review_reconciliation",
      "cas_shadow",
      "cas_only_shadow",
      "name_ambiguity",
      "scope_shadow",
      "review_row_flags"
    )
  )
  # A reviewer may have recorded evidence for a pick, a flag, or an
  # acknowledgment even if there is no row-scoped identity override.
  evidence <- state$review_decision_evidence
  if (length(evidence$decisions) || length(evidence$acknowledgments)) {
    tables$review_evidence <- data.frame(record = snapshot_json(evidence))
  }
  tables <- c(tables, state[extra])
  lapply(Filter(function(x) !is.null(x) && NCOL(x) > 0L, tables), snapshot_frame)
}

# Keep the wide inputs once. These views expose queryable long form.
snapshot_views <- function(con, lookup, evidence, temporary = FALSE) {
  create <- if (temporary) "CREATE TEMP VIEW" else "CREATE VIEW"
  unpivot <- function(fields, label) {
    cols <- sql_name(con, fields)
    paste0(
      "(UNPIVOT (SELECT run_id, source_key, snapshot_row, ",
      paste0(cols, "::VARCHAR AS ", cols, collapse = ", "),
      ' FROM "rows") ON ',
      # DuckDB persists the UNPIVOT list as string literals on checkpoint.
      paste(sql_string(con, fields), collapse = ", "),
      " INTO NAME field VALUE ",
      label,
      ")"
    )
  }
  DBI::dbExecute(con, paste(create, "evidence AS SELECT * FROM", unpivot(evidence, "value")))
  candidates <- "SELECT run_id, source_key, source, query, cid, dtxsid, role FROM candidate_details"
  if (length(lookup)) {
    candidates <- paste(
      candidates,
      "UNION ALL SELECT run_id, source_key, field, NULL, NULL, dtxsid, 'lookup' FROM",
      unpivot(lookup, "dtxsid"),
      "WHERE dtxsid <> ''"
    )
  }
  DBI::dbExecute(con, paste(create, "candidates AS", candidates))
}
