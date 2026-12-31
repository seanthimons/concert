# Review Results Module
# Resolution table with validation and error recovery

# Module-internal helper: Recalculate consensus summary from resolution state (single source of truth)
recalc_consensus_summary <- function(df) {
  list(
    n_agree = sum(df$consensus_status == "agree", na.rm = TRUE),
    n_disagree = sum(df$consensus_status == "disagree" & !(!is.na(df$.pinned) & df$.pinned), na.rm = TRUE),
    n_agree_caveat = sum(df$consensus_status == "agree_caveat", na.rm = TRUE),
    n_single = sum(df$consensus_status == "single", na.rm = TRUE),
    n_error = sum(df$consensus_status == "error", na.rm = TRUE),
    n_manual = sum(df$consensus_status == "manual", na.rm = TRUE),
    n_unresolvable = sum(df$consensus_status == "unresolvable", na.rm = TRUE),
    n_wqx = sum(df$consensus_status == "wqx", na.rm = TRUE),
    n_auto_resolved = sum(df$consensus_status == "auto_resolved", na.rm = TRUE),
    n_suggested = sum(df$consensus_status == "suggested", na.rm = TRUE)
  )
}

source_to_column <- function(prefix, source) {
  if (is.na(source) || !nzchar(source)) {
    return(NA_character_)
  }
  # "dtxsid" is the legacy label for the unsuffixed Name column.
  if (source %in% c("Name", "dtxsid")) {
    return(prefix)
  }
  paste0(prefix, "_", source)
}

pick_source_aligned_values <- function(df, prefix) {
  n <- nrow(df)
  values <- rep(NA_character_, n)

  source <- if ("consensus_source" %in% names(df)) as.character(df$consensus_source) else rep(NA_character_, n)
  dtxsid <- if ("consensus_dtxsid" %in% names(df)) as.character(df$consensus_dtxsid) else rep(NA_character_, n)
  related <- names(df)[startsWith(names(df), paste0(prefix, "_"))]

  # Only loop over available fields. Explicit source values take precedence,
  # including an empty string. A missing value can still use the ID match.
  labels <- c("Name", "dtxsid", substring(related, nchar(prefix) + 2L))
  sources <- setdiff(intersect(labels, source), c("", "consensus", "manual_entry"))
  for (src in sources) {
    field <- source_to_column(prefix, src)
    if (field %in% names(df)) {
      column <- df[[field]]
      take <- which(source == src & !is.na(column))
      values[take] <- as.character(column[take])
    }
  }

  # Registry order breaks ties. Leave metadata columns out of this pass.
  for (dc in find_dtxsid_cols(df)) {
    if (!anyNA(values)) {
      break
    }
    field <- source_field_column(dc, prefix)
    if (field %in% names(df)) {
      ids <- df[[dc]]
      column <- df[[field]]
      take <- which(is.na(values) & !is.na(ids) & as.character(ids) == dtxsid & !is.na(column))
      values[take] <- as.character(column[take])
    }
  }

  # Legacy and WQX-only rows fall back to the first available field.
  for (field in c(intersect(prefix, names(df)), related)) {
    if (!anyNA(values)) {
      break
    }
    column <- df[[field]]
    take <- which(is.na(values) & !is.na(column))
    values[take] <- as.character(column[take])
  }

  values
}

comptox_dashboard_url <- function(dtxsid) {
  dtxsid <- as.character(dtxsid)
  if (length(dtxsid) != 1 || is.na(dtxsid) || trimws(dtxsid) == "") {
    return(NA_character_)
  }

  paste0("https://comptox.epa.gov/dashboard/chemical/details/", trimws(dtxsid))
}

candidate_dtxsid_heading <- function(dtxsid) {
  url <- comptox_dashboard_url(dtxsid)
  dtxsid_text <- if (length(dtxsid) == 1 && !is.na(dtxsid)) as.character(dtxsid) else ""

  heading_content <- if (!is.na(url)) {
    htmltools::tags$a(
      href = url,
      target = "_blank",
      rel = "noopener noreferrer",
      title = "Open in CompTox Dashboard",
      dtxsid_text
    )
  } else {
    dtxsid_text
  }

  htmltools::tags$h6(class = "mb-1 fw-bold d-inline", heading_content)
}

format_tagged_row_values <- function(df, row_idx, column_tags) {
  row_idx <- suppressWarnings(as.integer(row_idx)[1])
  if (
    is.null(df) ||
      is.na(row_idx) ||
      row_idx < 1L ||
      row_idx > nrow(df) ||
      is.null(column_tags) ||
      length(column_tags) == 0
  ) {
    return(character(0))
  }

  tagged_cols <- names(column_tags)
  tagged_cols <- tagged_cols[!is.na(tagged_cols) & nzchar(tagged_cols)]
  tagged_cols <- intersect(tagged_cols, names(df))
  if (length(tagged_cols) == 0) {
    return(character(0))
  }

  values <- vapply(
    tagged_cols,
    function(col) {
      val <- df[[col]][row_idx]
      if (length(val) != 1 || is.na(val)) {
        return(NA_character_)
      }
      paste0(col, " = '", as.character(val), "'")
    },
    character(1)
  )

  unname(values[!is.na(values)])
}

tagged_row_summary <- function(df, row_idx, column_tags) {
  tag_values <- format_tagged_row_values(df, row_idx, column_tags)
  if (length(tag_values) == 0) {
    return(NULL)
  }

  shiny::div(class = "mb-3 text-muted small", paste(tag_values, collapse = ", "))
}

# Vectorized match_type derivation (replaces row-by-row sapply)
derive_match_type <- function(df) {
  tier_cols <- c(intersect("source_tier", names(df)), grep("^source_tier_", names(df), value = TRUE))
  if (length(tier_cols) == 0) {
    return(rep("Unknown", nrow(df)))
  }

  tier_label_map <- c(
    "exact" = "Exact Match",
    "exact_tied" = "Exact Match (Tied)",
    "qualifier_fallback" = "Qualifier Fallback",
    "cas" = "CAS Lookup",
    "starts_with" = "Starts-With",
    "wqx_exact" = "WQX Exact",
    "wqx_alias" = "WQX Alias",
    "wqx_fuzzy" = "WQX Fuzzy",
    "isotope_match" = "Isotope Match"
  )

  raw_tier <- pick_source_aligned_values(df, "source_tier")
  result <- rep("No Match", nrow(df))
  is_known <- !is.na(raw_tier) & raw_tier %in% names(tier_label_map)
  result[is_known] <- tier_label_map[raw_tier[is_known]]

  result
}

row_flag_filter_choices <- function(flags) {
  tagged_flags <- intersect(valid_row_flags(), unique(as.character(stats::na.omit(flags))))
  c("Untagged" = "__untagged__", stats::setNames(tagged_flags, tagged_flags))
}

review_filter_domain_levels <- function(column_name) {
  switch(
    column_name,
    match_type = c(
      "Exact Match",
      "Qualifier Fallback",
      "CAS Lookup",
      "Starts-With",
      "WQX Exact",
      "WQX Alias",
      "WQX Fuzzy",
      "Isotope Match",
      "No Match"
    ),
    consensus_status = c(
      "agree",
      "agree_caveat",
      "single",
      "wqx",
      "disagree",
      "error",
      "manual",
      "unresolvable",
      "auto_resolved",
      "suggested"
    ),
    row_flag = valid_row_flags(),
    character(0)
  )
}

review_filter_value_type <- function(values) {
  if (inherits(values, "Date")) {
    return("date")
  }
  if (inherits(values, "POSIXt")) {
    return("datetime")
  }
  if (is.logical(values)) {
    return("logical")
  }
  if (is.numeric(values)) {
    return("number")
  }
  "character"
}

review_filter_blank <- function(values) {
  blank <- is.na(values)
  if (is.character(values) || is.factor(values)) {
    blank <- blank | trimws(as.character(values)) == ""
  }
  blank
}

review_filter_token <- function(type, value = NULL) {
  token <- if (identical(type, "blank")) {
    list(type = "blank")
  } else {
    list(type = type, value = unname(value))
  }
  as.character(jsonlite::toJSON(token, auto_unbox = TRUE, digits = NA, na = "null"))
}

build_review_filter_choices <- function(values, column_name, native_limit = 50L, query = "", limit = Inf) {
  blank <- review_filter_blank(values)
  if (all(blank)) {
    return(NULL)
  }

  type <- review_filter_value_type(values)
  populated <- values[!blank]
  if (identical(type, "character")) {
    populated <- as.character(populated)
  }
  populated <- unique(populated)

  if (type %in% c("number", "date", "datetime", "logical")) {
    populated <- sort(populated)
  } else {
    labels <- as.character(populated)
    domain <- review_filter_domain_levels(column_name)
    domain_values <- intersect(domain, populated)
    remaining <- setdiff(populated, domain_values)
    remaining <- remaining[order(tolower(remaining), remaining, method = "radix")]
    populated <- c(domain_values, remaining)
  }

  populated_count <- length(populated)
  if (nzchar(query)) {
    populated <- populated[grepl(tolower(query), tolower(as.character(populated)), fixed = TRUE)]
  }
  populated <- head(populated, limit)
  token_values <- switch(
    type,
    date = format(populated, "%Y-%m-%d"),
    datetime = format(populated, "%Y-%m-%dT%H:%M:%OS6%z"),
    logical = as.logical(populated),
    number = as.numeric(populated),
    as.character(populated)
  )
  labels <- switch(
    type,
    date = format(populated, "%Y-%m-%d"),
    datetime = format(populated, "%Y-%m-%d %H:%M:%S %Z"),
    as.character(populated)
  )
  tokens <- vapply(
    seq_along(token_values),
    function(i) review_filter_token(type, token_values[[i]]),
    character(1)
  )

  choices <- data.frame(label = labels, token = tokens, stringsAsFactors = FALSE)
  if (any(blank)) {
    choices <- rbind(
      data.frame(
        label = "(Blank)",
        token = review_filter_token("blank"),
        stringsAsFactors = FALSE
      ),
      choices
    )
  }

  list(
    choices = choices,
    populated_count = as.integer(populated_count),
    searchable = populated_count > as.integer(native_limit)
  )
}

review_filter_matches <- function(values, token) {
  parsed <- jsonlite::fromJSON(token, simplifyVector = TRUE)
  if (identical(parsed$type, "blank")) {
    return(review_filter_blank(values))
  }

  type <- review_filter_value_type(values)
  if (!identical(type, parsed$type)) {
    return(rep(FALSE, length(values)))
  }

  comparable <- switch(
    type,
    date = format(values, "%Y-%m-%d"),
    datetime = format(values, "%Y-%m-%dT%H:%M:%OS6%z"),
    logical = as.logical(values),
    number = as.numeric(values),
    as.character(values)
  )
  matches <- !review_filter_blank(values) & comparable == parsed$value
  matches[is.na(matches)] <- FALSE
  matches
}

review_exact_filter_method <- function() {
  htmlwidgets::JS(
    "function(rows, columnId, filterValue) {
      if (!filterValue) return rows;
      var token;
      try { token = JSON.parse(filterValue); } catch (e) { return rows; }
      return rows.filter(function(row) {
        var value = row.values[columnId];
        if (token.type === 'blank') {
          return value == null || (typeof value === 'string' && value.trim() === '');
        }
        if (token.type === 'number') {
          return typeof value === 'number' && value === token.value;
        }
        if (token.type === 'logical') {
          return typeof value === 'boolean' && value === token.value;
        }
        if (token.type === 'character') {
          return typeof value === 'string' && value === token.value;
        }
        return value === token.value;
      });
    }"
  )
}

make_review_filter_input <- function(config, table_id, column_name) {
  force(config)
  force(table_id)
  force(column_name)

  function(values, name) {
    classes <- c("review-filter-select", if (config$searchable) "review-filter-selectize")
    htmltools::tags$select(
      class = paste(classes, collapse = " "),
      `data-filter-column` = column_name,
      `data-filter-url` = config$url,
      `aria-label` = paste("Filter", column_name),
      onchange = "window.concertReviewFilters.apply(this)",
      style = "width:100%;font-size:0.85em;padding:2px;",
      htmltools::tags$option(value = "", "All"),
      lapply(seq_len(nrow(config$choices)), function(i) {
        htmltools::tags$option(
          value = config$choices$token[[i]],
          config$choices$label[[i]]
        )
      })
    )
  }
}

review_filter_response <- function(data, req) {
  query <- shiny::parseQueryString(req$QUERY_STRING)$query %||% ""
  config <- build_review_filter_choices(data$values, data$column_name, query = query, limit = 100L)
  list(
    status = 200L,
    headers = list("Content-Type" = "application/json"),
    body = as.character(jsonlite::toJSON(config$choices, dataframe = "rows", auto_unbox = TRUE))
  )
}

apply_review_filter_definitions <- function(df, col_defs, table_id, session = NULL) {
  for (column_name in names(df)) {
    definition <- col_defs[[column_name]] %||% reactable::colDef()
    config <- if (!column_name %in% c("Resolution", ".review_row")) {
      build_review_filter_choices(df[[column_name]], column_name, limit = if (is.null(session)) Inf else 100L)
    } else {
      NULL
    }

    if (is.null(config)) {
      definition$filterable <- FALSE
      definition$filterInput <- NULL
      definition$filterMethod <- NULL
    } else {
      if (config$searchable && !is.null(session)) {
        config$url <- session$registerDataObj(
          paste0("review-filter-", digest::digest(column_name)),
          list(values = df[[column_name]], column_name = column_name),
          review_filter_response
        )
      }
      definition$filterable <- TRUE
      definition$filterMethod <- review_exact_filter_method()
      definition$filterInput <- make_review_filter_input(config, table_id, column_name)
    }
    col_defs[[column_name]] <- definition
  }
  col_defs
}

review_blank_or_missing <- function(x, n) {
  if (is.null(x)) {
    return(rep(TRUE, n))
  }

  value <- trimws(as.character(x))
  is.na(value) | value == ""
}

review_truthy <- function(x, n) {
  if (is.null(x)) {
    return(rep(FALSE, n))
  }

  if (is.logical(x)) {
    value <- x
  } else {
    value <- tolower(trimws(as.character(x))) %in% c("true", "t", "1", "yes")
  }

  value[is.na(value)] <- FALSE
  value
}

is_unassigned_untagged_review_row <- function(df) {
  n <- nrow(df)
  status <- if ("consensus_status" %in% names(df)) {
    as.character(df$consensus_status)
  } else {
    rep(NA_character_, n)
  }

  status %in%
    c("disagree", "suggested", "error", "unresolvable") &
    review_blank_or_missing(df[["consensus_dtxsid"]], n) &
    review_blank_or_missing(df[["row_flag"]], n) &
    review_blank_or_missing(df[["qc_flag"]], n) &
    !review_truthy(df[[".pinned"]], n) &
    !review_truthy(df[[".manual_entry"]], n) &
    review_blank_or_missing(df[[".resolution_method"]], n)
}

filter_review_rows <- function(
  df,
  error_filter_active = FALSE,
  unassigned_untagged_filter_active = FALSE
) {
  status <- if ("consensus_status" %in% names(df)) {
    as.character(df$consensus_status)
  } else {
    rep(NA_character_, nrow(df))
  }

  if (isTRUE(error_filter_active)) {
    filter_mask <- status %in% c("error", "unresolvable")
  } else if (isTRUE(unassigned_untagged_filter_active)) {
    filter_mask <- is_unassigned_untagged_review_row(df)
  } else {
    filter_mask <- rep(TRUE, nrow(df))
  }

  list(
    df = df[filter_mask, , drop = FALSE],
    original_indices = which(filter_mask)
  )
}

deduplicate_review_rows <- function(df, original_indices, group_cols) {
  group_cols <- intersect(group_cols, names(df))

  if (length(group_cols) > 0 && nrow(df) > 0) {
    group_key <- do.call(
      paste,
      c(
        lapply(group_cols, function(col) {
          v <- df[[col]]
          ifelse(is.na(v), "\x02NA\x02", as.character(v))
        }),
        sep = "\x1F"
      )
    )

    first_idx <- which(!duplicated(group_key))
    dedup_keys <- group_key[first_idx]
    key_counts <- tabulate(match(group_key, dedup_keys))
    group_split <- split(original_indices, match(group_key, dedup_keys))
    rep_indices <- original_indices[first_idx]
    df_display <- df[first_idx, , drop = FALSE]
    df_display$n_rows <- key_counts

    return(list(
      df_display = df_display,
      dedup_group_map = group_split,
      display_row_map = rep_indices,
      rep_indices = rep_indices
    ))
  }

  df$n_rows <- rep(1L, nrow(df))
  list(
    df_display = df,
    dedup_group_map = as.list(original_indices),
    display_row_map = original_indices,
    rep_indices = original_indices
  )
}

# Vectorized Resolution column builder (replaces row-by-row sapply)
derive_resolution_html <- function(df, row_indices) {
  n <- nrow(df)
  result <- character(n)
  status <- as.character(df$consensus_status)
  dtxsid <- df$consensus_dtxsid
  pinned <- if (".pinned" %in% names(df)) df$.pinned else rep(FALSE, n)
  pinned[is.na(pinned)] <- FALSE

  pref_name <- pick_source_aligned_values(df, "preferredName")
  manual_pref <- if ("manual_preferredName" %in% names(df)) df$manual_preferredName else rep(NA_character_, n)

  # Pre-compute search icon once (used by multiple blocks below)
  search_icon <- as.character(shiny::icon("search"))
  override_icon <- as.character(shiny::icon("edit"))
  override_btn_vec <- paste0(
    ' <button class="expert-override-btn btn btn-sm btn-outline-secondary" data-row="',
    row_indices,
    '" title="Expert override">',
    override_icon,
    " Override</button>"
  )

  # WQX override: prefer user-selected name over pipeline result (per D-08)
  wqx_override <- if ("wqx_override_name" %in% names(df)) df$wqx_override_name else rep(NA_character_, n)

  # agree / agree_caveat / single
  resolved <- status %in% c("agree", "agree_caveat", "single") & !is.na(dtxsid)
  has_pref <- resolved & !is.na(pref_name)
  result[has_pref] <- paste0(
    "\u2705 ",
    htmltools::htmlEscape(dtxsid[has_pref]),
    " \u2014 ",
    htmltools::htmlEscape(pref_name[has_pref])
  )
  result[resolved & !has_pref] <- paste0("\u2705 ", htmltools::htmlEscape(dtxsid[resolved & !has_pref]))

  # manual
  manual_mask <- status == "manual" & !is.na(dtxsid)
  mpref <- manual_pref
  mpref[is.na(mpref)] <- pref_name[is.na(mpref)]
  # A scoped decision may choose a different ID from the lookup result. Its
  # lookup name must not be displayed as the name of the newly selected ID.
  scoped <- manual_mask & identity_col(df, "consensus_source") == "identity_decision"
  scoped[is.na(scoped)] <- FALSE
  mpref[scoped] <- NA_character_
  candidate_cols <- grep("^source_id_.*_source_candidate_id$", names(df), value = TRUE)
  for (col in candidate_cols) {
    stem <- sub("_source_candidate_id$", "", col)
    source_name <- identity_col(df, paste0(stem, "_preferred_name"))
    matching <- scoped &
      !is.na(df[[col]]) &
      df[[col]] == dtxsid &
      identity_col(df, paste0(stem, "_validation_status")) == "validated" &
      !is.na(source_name)
    matching[is.na(matching)] <- FALSE
    mpref[matching] <- source_name[matching]
  }
  manual_badge <- '<span class="badge bg-info ms-1" style="font-size:0.7em;">manual</span>'
  has_mp <- manual_mask & !is.na(mpref)
  result[has_mp] <- paste0(
    "\u2705 ",
    htmltools::htmlEscape(dtxsid[has_mp]),
    " \u2014 ",
    htmltools::htmlEscape(mpref[has_mp]),
    " ",
    manual_badge
  )
  result[manual_mask & !has_mp] <- paste0(
    "\u2705 ",
    htmltools::htmlEscape(dtxsid[manual_mask & !has_mp]),
    " ",
    manual_badge
  )

  # disagree + pinned
  dp <- status == "disagree" & pinned
  dp_dtx <- dp & !is.na(dtxsid)
  dp_pref <- dp_dtx & !is.na(pref_name)
  change_link <- function(idx) {
    paste0(
      ' <a href="#" class="change-resolution-link small text-primary" data-row="',
      idx,
      '" style="text-decoration:underline;cursor:pointer;">Change</a>'
    )
  }
  result[dp_pref] <- paste0(
    "\U0001F4CC ",
    htmltools::htmlEscape(dtxsid[dp_pref]),
    " \u2014 ",
    htmltools::htmlEscape(pref_name[dp_pref]),
    change_link(row_indices[dp_pref])
  )
  result[dp_dtx & !dp_pref] <- paste0(
    "\U0001F4CC ",
    htmltools::htmlEscape(dtxsid[dp_dtx & !dp_pref]),
    change_link(row_indices[dp_dtx & !dp_pref])
  )
  result[dp & is.na(dtxsid)] <- paste0(
    "\U0001F4CC (None selected)",
    change_link(row_indices[dp & is.na(dtxsid)])
  )

  # auto_resolved
  auto_mask <- status == "auto_resolved" & !is.na(dtxsid)
  auto_reasons <- if (".resolution_reason" %in% names(df)) df$.resolution_reason else rep(NA_character_, n)
  auto_title <- ifelse(!is.na(auto_reasons), paste0(' title="', htmltools::htmlEscape(auto_reasons), '"'), "")
  auto_badge_vec <- paste0(
    '<span class="badge ms-1" style="background:#0D6EFD;color:#fff;font-size:0.7em;"',
    auto_title,
    ">auto</span>"
  )
  compare_btn_vec <- paste0(
    ' <button class="compare-btn btn btn-sm btn-outline-primary" data-row="',
    row_indices,
    '">',
    search_icon,
    " Compare</button>"
  )
  auto_pref <- auto_mask & !is.na(pref_name)
  result[auto_pref] <- paste0(
    "\u2705 ",
    htmltools::htmlEscape(dtxsid[auto_pref]),
    " \u2014 ",
    htmltools::htmlEscape(pref_name[auto_pref]),
    " ",
    auto_badge_vec[auto_pref],
    compare_btn_vec[auto_pref]
  )
  auto_no_pref <- auto_mask & !auto_pref & !is.na(dtxsid)
  result[auto_no_pref] <- paste0(
    "\u2705 ",
    htmltools::htmlEscape(dtxsid[auto_no_pref]),
    " ",
    auto_badge_vec[auto_no_pref],
    compare_btn_vec[auto_no_pref]
  )

  # suggested (not yet resolved / not pinned)
  suggested_mask <- status == "suggested" & !pinned
  result[suggested_mask] <- paste0(
    '<button class="compare-btn btn btn-sm btn-outline-info" data-row="',
    row_indices[suggested_mask],
    '">',
    search_icon,
    " Review Suggestion</button>"
  )

  # suggested + pinned (accepted suggestion - show resolved display)
  suggested_pinned <- status == "suggested" & pinned & !is.na(dtxsid)
  accepted_badge <- '<span class="badge ms-1" style="background:#0DCAF0;color:#fff;font-size:0.7em;">accepted</span>'
  sp_pref <- suggested_pinned & !is.na(pref_name)
  result[sp_pref] <- paste0(
    "\u2705 ",
    htmltools::htmlEscape(dtxsid[sp_pref]),
    " \u2014 ",
    htmltools::htmlEscape(pref_name[sp_pref]),
    " ",
    accepted_badge,
    compare_btn_vec[sp_pref]
  )
  sp_no_pref <- suggested_pinned & !sp_pref
  result[sp_no_pref] <- paste0(
    "\u2705 ",
    htmltools::htmlEscape(dtxsid[sp_no_pref]),
    " ",
    accepted_badge,
    compare_btn_vec[sp_no_pref]
  )

  # disagree + not pinned
  compare_mask <- status == "disagree" & !pinned
  result[compare_mask] <- paste0(
    '<button class="compare-btn btn btn-sm btn-outline-primary" data-row="',
    row_indices[compare_mask],
    '">',
    search_icon,
    ' Compare</button>'
  )

  # unresolvable
  result[status == "unresolvable"] <- "\u26A0\uFE0F Auto-curation failed"

  # wqx
  wqx_mask <- status == "wqx"
  effective_wqx_name <- ifelse(!is.na(wqx_override), wqx_override, pref_name)
  wqx_has_pref <- wqx_mask & !is.na(effective_wqx_name)
  wqx_badge <- '<span class="badge bg-success ms-1" style="font-size:0.7em;">wqx</span>'
  review_btn <- paste0(
    ' <button class="wqx-review-btn btn btn-sm btn-outline-success" data-row="',
    row_indices,
    '">Review</button>'
  )
  result[wqx_has_pref] <- paste0(
    "\u2705 ",
    htmltools::htmlEscape(effective_wqx_name[wqx_has_pref]),
    " ",
    wqx_badge,
    review_btn[wqx_has_pref]
  )
  result[wqx_mask & !wqx_has_pref] <- paste0(
    "\u2705 WQX matched ",
    wqx_badge,
    review_btn[wqx_mask & !wqx_has_pref]
  )

  if (n > 0) {
    empty_result <- is.na(result) | !nzchar(result)
    result[empty_result] <- override_btn_vec[empty_result]
    result[!empty_result] <- paste0(result[!empty_result], override_btn_vec[!empty_result])
  }

  result
}

# Build reverse lookup: original_idx -> group index (O(n) build, O(1) lookup)
build_group_reverse_map <- function(dedup_group_map) {
  if (is.null(dedup_group_map)) {
    return(NULL)
  }
  indices <- unlist(dedup_group_map, use.names = FALSE)
  reverse <- rep(NA_integer_, max(c(0L, indices)))
  reverse[indices] <- rep.int(seq_along(dedup_group_map), lengths(dedup_group_map))
  reverse
}

# Look up all original row indices belonging to the same dedup group as `original_idx`
get_group_rows <- function(original_idx, dedup_group_map) {
  if (length(original_idx) == 0L) {
    return(integer())
  }
  if (is.null(dedup_group_map)) {
    return(original_idx)
  }
  reverse <- build_group_reverse_map(dedup_group_map)
  original_idx <- unique(original_idx)
  grp_idx <- reverse[original_idx]
  unique(unlist(
    lapply(seq_along(original_idx), function(i) {
      if (is.na(grp_idx[i])) original_idx[i] else dedup_group_map[[grp_idx[i]]]
    }),
    use.names = FALSE
  ))
}

review_empty_columns <- function(df) {
  if (nrow(df) == 0L) {
    return(character())
  }
  # Most columns are populated from the first row or consist entirely of NA.
  # Only ambiguous columns need whitespace checks down to the last row.
  is_empty <- function(values) {
    if (isFALSE(review_filter_blank(values[1L]))) {
      return(FALSE)
    }
    all(is.na(values)) || all(review_filter_blank(values))
  }
  empty <- names(df)[vapply(df, is_empty, logical(1))]
  required <- c("Resolution", ".review_row")
  if (any(df$consensus_status %in% c("error", "unresolvable"))) {
    required <- c(required, "consensus_dtxsid")
  }
  setdiff(empty, required)
}

build_review_results_table <- function(df, hidden_cols, session) {
  col_defs <- list(
    n_rows = reactable::colDef(name = "Rows", minWidth = 60),
    Resolution = reactable::colDef(html = TRUE, minWidth = 250),
    .review_row = reactable::colDef(show = FALSE, filterable = FALSE)
  )
  if ("row_flag" %in% names(df)) {
    col_defs$row_flag <- reactable::colDef(name = "Flag", minWidth = 100)
  }
  for (col in grep("^wqx_confidence|^similarity_score$", names(df), value = TRUE)) {
    col_defs[[col]] <- reactable::colDef(
      name = if (col == "similarity_score") "Sim. Score" else "WQX Conf.",
      minWidth = 80,
      align = "right",
      format = reactable::colFormat(digits = 2)
    )
  }
  if ("consensus_dtxsid" %in% names(df)) {
    col_defs$consensus_dtxsid <- reactable::colDef(
      cell = htmlwidgets::JS(
        "function(cell) {
        if (['error', 'unresolvable'].indexOf(cell.row.consensus_status) < 0) return cell.value || '';
        return React.createElement('input', {
          key: cell.row['.review_row'] + ':' + (cell.value || ''),
          type: 'text', className: 'form-control form-control-sm dtxsid-edit',
          defaultValue: cell.value || '', 'data-row': cell.row['.review_row'],
          'aria-label': 'DTXSID for row ' + cell.row['.review_row'],
          placeholder: 'DTXSID...', style: {width: '140px', fontSize: '0.85em'},
          onClick: function(event) { event.stopPropagation(); }
        });
      }"
      )
    )
  }
  for (col in intersect(hidden_cols, names(df))) {
    definition <- col_defs[[col]] %||% reactable::colDef()
    definition$show <- FALSE
    col_defs[[col]] <- definition
  }
  col_defs <- apply_review_filter_definitions(df, col_defs, session$ns("curation_table"), session)
  col_defs$.review_row$filterable <- FALSE
  col_defs$.review_row$filterInput <- NULL
  col_defs$.review_row$filterMethod <- NULL
  reactable::reactable(
    df,
    columns = col_defs,
    server = TRUE,
    filterable = TRUE,
    selection = "multiple",
    onClick = "select",
    defaultPageSize = 25,
    showPageSizeOptions = TRUE,
    pageSizeOptions = c(10, 25, 50, 100),
    language = reactable::reactableLang(selectAllRowsLabel = "Select rows on this page"),
    resizable = TRUE,
    wrap = TRUE,
    compact = TRUE,
    bordered = TRUE,
    highlight = TRUE
  )
}

normalize_review_override_type <- function(override_type) {
  override_type <- tolower(trimws(as.character(override_type)[1]))
  if (!override_type %in% c("dtxsid", "wqx")) {
    stop("override_type must be 'dtxsid' or 'wqx'.", call. = FALSE)
  }
  override_type
}

new_review_override_entry <- function(row, group_rows, override_type, value) {
  row <- suppressWarnings(as.integer(row)[1])
  if (is.na(row) || row < 1L) {
    stop("row must be a valid 1-based row index.", call. = FALSE)
  }

  group_rows <- suppressWarnings(as.integer(group_rows))
  group_rows <- unique(group_rows[!is.na(group_rows) & group_rows >= 1L])
  if (length(group_rows) == 0) {
    group_rows <- row
  }

  override_type <- normalize_review_override_type(override_type)
  value <- trimws(as.character(value)[1])
  if (is.na(value) || !nzchar(value)) {
    stop("override value must be non-empty.", call. = FALSE)
  }
  if (override_type == "dtxsid") {
    value <- toupper(value)
  }

  list(
    row = row,
    group_rows = group_rows,
    override_type = override_type,
    value = value
  )
}

normalize_review_override_queue <- function(queue) {
  if (is.null(queue) || length(queue) == 0) {
    return(list())
  }

  entries <- list()
  queue_names <- names(queue)
  for (i in seq_along(queue)) {
    item <- queue[[i]]

    if (is.list(item) && all(c("row", "group_rows", "override_type", "value") %in% names(item))) {
      entries[[length(entries) + 1L]] <- new_review_override_entry(
        row = item$row,
        group_rows = item$group_rows,
        override_type = item$override_type,
        value = item$value
      )
      next
    }

    row_name <- if (!is.null(queue_names) && length(queue_names) >= i) queue_names[[i]] else NA_character_
    row <- suppressWarnings(as.integer(row_name))
    if (is.na(row)) {
      next
    }

    entries[[length(entries) + 1L]] <- new_review_override_entry(
      row = row,
      group_rows = row,
      override_type = "dtxsid",
      value = item
    )
  }

  names(entries) <- vapply(
    entries,
    function(entry) {
      paste0(entry$override_type, ":", entry$row)
    },
    character(1)
  )
  entries
}

queue_review_override <- function(queue, row, group_rows, override_type, value) {
  entry <- new_review_override_entry(row, group_rows, override_type, value)
  entries <- normalize_review_override_queue(queue)

  entries <- Filter(
    function(existing) {
      length(intersect(existing$group_rows, entry$group_rows)) == 0
    },
    entries
  )

  entries[[length(entries) + 1L]] <- entry
  names(entries) <- vapply(
    entries,
    function(item) {
      paste0(item$override_type, ":", item$row)
    },
    character(1)
  )
  entries
}

review_override_queue_length <- function(queue) {
  length(normalize_review_override_queue(queue))
}

queued_dtxsid_values <- function(queue) {
  entries <- normalize_review_override_queue(queue)
  dtxsid_entries <- Filter(function(entry) identical(entry$override_type, "dtxsid"), entries)
  values <- unname(unlist(lapply(dtxsid_entries, function(entry) entry$value), use.names = FALSE))
  unique(values[!is.na(values) & nzchar(values)])
}

has_wqx_overrides <- function(queue) {
  entries <- normalize_review_override_queue(queue)
  any(vapply(entries, function(entry) identical(entry$override_type, "wqx"), logical(1)))
}

build_wqx_override_choices <- function(wqx_dictionary) {
  if (is.null(wqx_dictionary) || !all(c("name", "canonical_name") %in% names(wqx_dictionary))) {
    return(character(0))
  }

  canonical <- as.character(wqx_dictionary$canonical_name)
  names_vec <- as.character(wqx_dictionary$name)
  keep <- !is.na(canonical) & nzchar(canonical) & !is.na(names_vec) & nzchar(names_vec)
  if (!any(keep)) {
    return(character(0))
  }

  display_type <- if ("type" %in% names(wqx_dictionary)) {
    ifelse(wqx_dictionary$type == "canonical", "canonical", "alias")
  } else {
    rep("canonical", nrow(wqx_dictionary))
  }
  labels <- paste0(names_vec[keep], " (", display_type[keep], ")")
  stats::setNames(canonical[keep], labels)
}

validate_wqx_override_name <- function(value, wqx_dictionary) {
  if (is.null(wqx_dictionary) || !all(c("name", "canonical_name") %in% names(wqx_dictionary))) {
    return(NA_character_)
  }

  value <- trimws(as.character(value)[1])
  if (is.na(value) || !nzchar(value)) {
    return(NA_character_)
  }

  canonical <- trimws(as.character(wqx_dictionary$canonical_name))
  names_vec <- trimws(as.character(wqx_dictionary$name))

  canonical_match <- which(!is.na(canonical) & canonical == value)
  if (length(canonical_match) > 0) {
    return(canonical[canonical_match[1]])
  }

  name_match <- which(!is.na(names_vec) & names_vec == value & !is.na(canonical) & nzchar(canonical))
  if (length(name_match) > 0) {
    return(canonical[name_match[1]])
  }

  NA_character_
}

apply_queued_review_overrides <- function(resolution_state, queue, validation_results = NULL, wqx_dictionary = NULL) {
  entries <- normalize_review_override_queue(queue)
  updated_df <- init_resolution_state(resolution_state)

  valid_entries <- 0L
  valid_rows <- 0L
  invalid_entries <- 0L
  invalid_details <- character(0)

  for (entry in entries) {
    target_rows <- unique(as.integer(entry$group_rows))
    target_rows <- target_rows[!is.na(target_rows) & target_rows >= 1L & target_rows <= nrow(updated_df)]
    if (length(target_rows) == 0) {
      invalid_entries <- invalid_entries + 1L
      invalid_details <- c(invalid_details, sprintf("Row %d: invalid row target", entry$row))
      next
    }

    if (identical(entry$override_type, "dtxsid")) {
      val_row <- NULL
      if (
        !is.null(validation_results) &&
          all(c("searchValue", "dtxsid", "preferredName", "is_valid") %in% names(validation_results))
      ) {
        val_row <- validation_results[as.character(validation_results$searchValue) == entry$value, , drop = FALSE]
      }

      if (!is.null(val_row) && nrow(val_row) > 0 && isTRUE(val_row$is_valid[1])) {
        if (!"consensus_dtxsid" %in% names(updated_df)) {
          updated_df$consensus_dtxsid <- NA_character_
        }
        if (!"consensus_source" %in% names(updated_df)) {
          updated_df$consensus_source <- NA_character_
        }
        if (!"manual_preferredName" %in% names(updated_df)) {
          updated_df$manual_preferredName <- NA_character_
        }

        updated_df$consensus_status[target_rows] <- "manual"
        updated_df$consensus_dtxsid[target_rows] <- val_row$dtxsid[1]
        updated_df$consensus_source[target_rows] <- "manual_entry"
        updated_df$.manual_entry[target_rows] <- TRUE
        updated_df$.pinned[target_rows] <- TRUE
        updated_df$.resolution_method[target_rows] <- "manual"
        updated_df$manual_preferredName[target_rows] <- val_row$preferredName[1]
        if ("wqx_override_name" %in% names(updated_df)) {
          updated_df$wqx_override_name[target_rows] <- NA_character_
        }

        valid_entries <- valid_entries + 1L
        valid_rows <- valid_rows + length(target_rows)
      } else {
        invalid_entries <- invalid_entries + 1L
        invalid_details <- c(invalid_details, sprintf("Row %d: %s", entry$row, entry$value))
      }
      next
    }

    canonical_name <- validate_wqx_override_name(entry$value, wqx_dictionary)
    if (!is.na(canonical_name) && nzchar(canonical_name)) {
      if (!"consensus_dtxsid" %in% names(updated_df)) {
        updated_df$consensus_dtxsid <- NA_character_
      }
      if (!"consensus_source" %in% names(updated_df)) {
        updated_df$consensus_source <- NA_character_
      }
      if (!"wqx_override_name" %in% names(updated_df)) {
        updated_df$wqx_override_name <- NA_character_
      }

      updated_df$consensus_status[target_rows] <- "wqx"
      updated_df$consensus_dtxsid[target_rows] <- NA_character_
      updated_df$consensus_source[target_rows] <- "manual_wqx"
      updated_df$wqx_override_name[target_rows] <- canonical_name
      # reviewed_wqx_rows() and mapping_table() read consensus_name.
      if (!"consensus_name" %in% names(updated_df)) {
        updated_df$consensus_name <- NA_character_
      }
      updated_df$consensus_name[target_rows] <- canonical_name
      updated_df$.pinned[target_rows] <- TRUE
      updated_df$.resolution_method[target_rows] <- "manual_wqx"
      updated_df$.manual_entry[target_rows] <- FALSE
      if ("manual_preferredName" %in% names(updated_df)) {
        updated_df$manual_preferredName[target_rows] <- NA_character_
      }

      valid_entries <- valid_entries + 1L
      valid_rows <- valid_rows + length(target_rows)
    } else {
      invalid_entries <- invalid_entries + 1L
      invalid_details <- c(invalid_details, sprintf("Row %d: WQX '%s'", entry$row, entry$value))
    }
  }

  list(
    resolution_state = updated_df,
    valid_entries = valid_entries,
    valid_rows = valid_rows,
    invalid_entries = invalid_entries,
    invalid_details = invalid_details
  )
}

gui_flag_review_evidence <- function(
  evidence,
  automated,
  final,
  rows,
  column_tags,
  disposition,
  flag,
  reason,
  raw_data = NULL
) {
  if (is.null(automated) || nrow(automated) != nrow(final)) {
    stop("Review baseline unavailable; re-run curation before capturing a new flag decision.", call. = FALSE)
  }
  columns <- setdiff(
    intersect(
      unique(c(
        names(raw_data),
        names(column_tags),
        "multi_analyte_source_value",
        "multi_analyte_source_cas",
        "multi_analyte_part_index",
        "multi_analyte_part_count"
      )),
      names(final)
    ),
    "original_row_id"
  )
  source_cols <- names(column_tags)[unlist(column_tags) %in% "DTXSID"]
  name_col <- names(column_tags)[unlist(column_tags) %in% "Name"][1]
  cas_col <- names(column_tags)[unlist(column_tags) %in% "CASRN"][1]
  if (is.na(name_col)) {
    stop("Flag evidence requires a Name-tagged source column.", call. = FALSE)
  }
  names <- as.character(final[[name_col]][rows])
  cas <- if (!is.na(cas_col)) as.character(final[[cas_col]][rows]) else rep(NA_character_, length(rows))
  decision_keys <- mapply(review_decision_key, names, cas, USE.NAMES = FALSE)
  result <- evidence
  for (key in unique(decision_keys)) {
    selected <- rows[decision_keys == key]
    scope <- review_evidence_scope(automated, selected, columns)
    if (isTRUE(scope$ambiguous)) {
      stop(
        "Review scope is ambiguous across source rows; preserve source lineage before recording a decision.",
        call. = FALSE
      )
    }
    current <- review_evidence_snapshot(
      automated,
      final,
      selected,
      source_id_cols = unique(c("source_dtxsid", source_cols)),
      scope_cols = columns
    )
    result <- capture_review_decision(
      result,
      decision_id = key,
      scope = scope,
      current = current,
      disposition = disposition,
      flag = flag,
      reason = reason
    )
  }
  result
}

source_identifier_review_panel <- function(df, row, column_tags) {
  cols <- names(column_tags)[unlist(column_tags) %in% "DTXSID"]
  parts <- lapply(cols, function(col) {
    fields <- paste0(
      "source_id_",
      col,
      "_",
      c(
        "source_raw_id",
        "source_candidate_id",
        "validation_status",
        "identity_status",
        "preferred_name",
        "casrn",
        "authority",
        "checked_at",
        "validation_reason"
      )
    )
    fields <- intersect(fields, names(df))
    if (!length(fields)) {
      return(NULL)
    }
    tags$div(
      class = "border rounded p-2 mb-2",
      tags$strong(paste("Source DTXSID:", col)),
      tags$dl(lapply(fields, function(field) {
        tagList(
          tags$dt(sub(paste0("source_id_", col, "_"), "", field, fixed = TRUE)),
          tags$dd(as.character(df[[field]][row]) %||% "Unknown")
        )
      }))
    )
  })
  wqx_fields <- wqx_review_columns(df)
  wqx_labels <- c(
    wqx_input_name = "Lookup input",
    wqx_name = "Canonical WQX name",
    wqx_match_tier = "Vocabulary match",
    wqx_match_distance = "Match distance",
    wqx_alias_type = "Alias type",
    wqx_cas = "Canonical-entry CAS",
    wqx_cas_status = "CAS quality",
    wqx_cas_raw = "Dictionary CAS values",
    wqx_cas_provenance = "Dictionary entry",
    wqx_cas_dtxsid_candidates = "Candidate DTXSIDs",
    wqx_cas_candidate_names = "Candidate names",
    wqx_cas_lookup_status = "CAS lookup outcome"
  )
  wqx_parts <- lapply(wqx_fields, function(field) {
    value <- as.character(df[[field]][row])
    if (is.na(value) || !nzchar(trimws(value))) {
      return(NULL)
    }
    stems <- names(wqx_labels)[vapply(
      names(wqx_labels),
      function(stem) {
        identical(field, stem) || startsWith(field, paste0(stem, "_"))
      },
      logical(1)
    )]
    stem <- stems[which.max(nchar(stems))]
    suffix <- substring(field, nchar(stem) + 1L)
    label <- paste0(wqx_labels[[stem]], if (nzchar(suffix)) paste0(" (", sub("^_lookup_|^_", "", suffix), ")") else "")
    tagList(tags$dt(label), tags$dd(value))
  })
  wqx_panel <- if (any(vapply(wqx_parts, function(x) !is.null(x), logical(1)))) {
    div(
      class = "border rounded p-2 mb-2",
      tags$strong("WQX vocabulary and identifier candidates"),
      p(
        class = "small text-muted",
        "Dictionary CAS and lookup hits are review evidence. They do not establish the source identity."
      ),
      tags$dl(wqx_parts)
    )
  }
  state <- identity_review_state(df[row, , drop = FALSE])
  tagList(
    parts,
    wqx_panel,
    div(
      class = "text-muted small mb-2",
      paste(
        "Identity:",
        state$identity_status,
        if (nzchar(state$identity_blockers)) paste("\u2014", state$identity_blockers) else ""
      )
    )
  )
}

gui_review_row_flags <- function(df, column_tags) {
  name_col <- names(column_tags)[unlist(column_tags) %in% "Name"][1]
  cas_col <- names(column_tags)[unlist(column_tags) %in% "CASRN"][1]
  if (is.na(name_col)) {
    return(NULL)
  }
  rows <- which(!is.na(df$row_flag) & nzchar(df$row_flag))
  names <- as.character(df[[name_col]][rows])
  cas <- if (!is.na(cas_col)) as.character(df[[cas_col]][rows]) else rep(NA_character_, length(rows))
  unique(tibble::tibble(
    name = names,
    casrn = cas,
    flag = df$row_flag[rows],
    reason = df$row_flag_reason[rows],
    decision_id = mapply(review_decision_key, names, cas, USE.NAMES = FALSE)
  ))
}

review_disposition_choices <- function() {
  c(
    "Other / unspecified" = "other",
    "Deferred" = "deferred",
    "No identity hit" = "no_hit",
    "Candidate rejected" = "rejected",
    "Scope conflict" = "scope_conflict",
    "Identity reviewed" = "accepted"
  )
}

row_flag_review_controls <- function(session, current_flag = "", current_reason = "") {
  current_flag <- if (!is.na(current_flag) && nzchar(current_flag)) current_flag else ""
  current_reason <- if (!is.na(current_reason) && nzchar(current_reason)) current_reason else ""

  div(
    class = "border rounded p-2 mb-3",
    radioButtons(
      session$ns("modal_row_flag"),
      "Row Flag",
      choices = c("Unset" = "", "BAD" = "BAD", "FOLLOW-UP" = "FOLLOW-UP", "VERIFIED" = "VERIFIED"),
      selected = current_flag,
      inline = TRUE
    ),
    textAreaInput(
      session$ns("modal_row_flag_reason"),
      "Reason",
      value = current_reason,
      rows = 2,
      placeholder = "Reason for BAD or FOLLOW-UP"
    ),
    selectInput(
      session$ns("modal_review_disposition"),
      "Decision basis",
      choices = review_disposition_choices(),
      selected = "other"
    ),
    actionButton(
      session$ns("modal_apply_row_flag"),
      "Apply Flag",
      icon = icon("tags"),
      class = "btn-sm btn-outline-primary"
    )
  )
}

review_override_controls <- function(session) {
  div(
    class = "border rounded p-3 mt-3 bg-light",
    tags$h6(class = "mb-3", "Expert Override"),
    div(
      class = "row g-3",
      div(
        class = "col-md-6",
        textInput(
          session$ns("expert_override_dtxsid"),
          "CompTox DTXSID",
          value = "",
          placeholder = "DTXSID..."
        ),
        actionButton(
          session$ns("queue_dtxsid_override"),
          "Queue DTXSID",
          class = "btn-outline-primary"
        )
      ),
      div(
        class = "col-md-6",
        selectizeInput(
          session$ns("expert_override_wqx"),
          "WQX Characteristic",
          choices = NULL,
          options = list(
            placeholder = "Type to search WQX names...",
            maxOptions = 20
          )
        ),
        actionButton(
          session$ns("queue_wqx_override"),
          "Queue WQX",
          class = "btn-outline-success"
        )
      )
    ),
    div(
      class = "border-top mt-3 pt-3",
      actionButton(
        session$ns("find_related_parent"),
        "Find Related Parent",
        icon = icon("sitemap"),
        class = "btn-outline-secondary"
      )
    )
  )
}

format_related_markush_status <- function(value) {
  if (length(value) != 1 || is.na(value)) {
    return("Unknown")
  }
  if (isTRUE(value)) {
    "Yes"
  } else {
    "No"
  }
}

format_related_source_dtxsids <- function(value) {
  values <- unlist(value, use.names = FALSE)
  values <- values[!is.na(values) & nzchar(values)]
  if (length(values) == 0) {
    return("N/A")
  }
  paste(values, collapse = ", ")
}

related_parent_cards <- function(parents) {
  if (is.null(parents) || nrow(parents) == 0) {
    return(div(class = "alert alert-warning mb-3", "No shared related parent candidates found."))
  }

  cards <- lapply(seq_len(nrow(parents)), function(i) {
    parent <- parents[i, , drop = FALSE]
    source_dtxsids <- format_related_source_dtxsids(parent$source_dtxsids[[1]])
    markush_status <- format_related_markush_status(parent$isMarkush[[1]])

    div(
      class = "candidate-card card mb-2",
      style = "border: 2px solid #dee2e6; border-radius: 8px; transition: border-color 0.2s;",
      div(
        class = "card-body",
        div(
          class = "d-flex justify-content-between align-items-start",
          div(
            div(
              class = "d-flex align-items-center",
              candidate_dtxsid_heading(parent$parent_dtxsid[[1]]),
              tags$span(class = "badge bg-secondary ms-2", "Experimental related-substance result")
            ),
            if (!is.na(parent$preferredName[[1]])) {
              tags$p(class = "mb-1 text-muted", parent$preferredName[[1]])
            } else {
              NULL
            }
          ),
          tags$button(
            class = "related-parent-select-btn btn btn-sm btn-outline-success",
            `data-dtxsid` = parent$parent_dtxsid[[1]],
            "Queue Parent"
          )
        ),
        tags$hr(class = "my-2"),
        div(
          class = "row small",
          div(class = "col-4", tags$strong("Markush"), tags$br(), markush_status),
          div(class = "col-4", tags$strong("Support"), tags$br(), parent$support_n[[1]]),
          div(class = "col-4", tags$strong("Relationship"), tags$br(), parent$relationship[[1]])
        ),
        div(
          class = "row small mt-2",
          div(
            class = "col-4",
            tags$strong("CASRN"),
            tags$br(),
            if (!is.na(parent$casrn[[1]])) parent$casrn[[1]] else "N/A"
          ),
          div(
            class = "col-4",
            tags$strong("Formula"),
            tags$br(),
            if (!is.na(parent$molecular_formula[[1]])) parent$molecular_formula[[1]] else "N/A"
          ),
          div(
            class = "col-4",
            tags$strong("Mol. Weight"),
            tags$br(),
            if (!is.na(parent$molecular_weight[[1]])) round(parent$molecular_weight[[1]], 2) else "N/A"
          )
        ),
        div(
          class = "row small mt-2",
          div(
            class = "col-4",
            tags$strong("Rank"),
            tags$br(),
            if (!is.na(parent$rank[[1]])) parent$rank[[1]] else "N/A"
          ),
          div(class = "col-8", tags$strong("Supporting DTXSIDs"), tags$br(), source_dtxsids)
        )
      )
    )
  })

  div(style = "max-height: 60vh; overflow-y: auto;", cards)
}

clean_column_names <- function(x) {
  x <- unique(as.character(x %||% character(0)))
  x[!is.na(x) & nzchar(x)]
}

review_required_visible_cols <- function(df_names) {
  intersect("Resolution", clean_column_names(df_names))
}

derive_review_display_column_names <- function(df_names, qc_results = NULL) {
  df_names <- clean_column_names(df_names)
  computed_cols <- c("match_type", "n_rows", "Resolution")
  if (!is.null(qc_results) && length(qc_results$row_indices %||% integer(0)) > 0) {
    computed_cols <- c(computed_cols, "qc_flag")
  }

  unique(c(df_names, computed_cols))
}

review_internal_hidden_cols <- function(df_names, dtxsid_cols = character(0)) {
  unique(c(
    dtxsid_cols,
    grep("^preferredName_", df_names, value = TRUE),
    grep("^searchName_", df_names, value = TRUE),
    grep("^rank_", df_names, value = TRUE),
    grep("^source_tier_", df_names, value = TRUE),
    ".review_row",
    ".pinned",
    ".manual_entry",
    "manual_preferredName",
    "identity_decision_record",
    "identity_decision_fingerprint"
  ))
}

derive_review_column_choices <- function(upload_col_names, df_names, internal_hidden_cols = character(0)) {
  upload_col_names <- clean_column_names(upload_col_names)
  df_names <- clean_column_names(df_names)
  internal_hidden_cols <- clean_column_names(internal_hidden_cols)

  upload_choices <- upload_col_names[upload_col_names %in% df_names]
  curated_choices <- setdiff(df_names, upload_col_names)
  required_visible_cols <- review_required_visible_cols(df_names)

  setdiff(unique(c(upload_choices, curated_choices)), unique(c(internal_hidden_cols, required_visible_cols)))
}

derive_default_visible_review_columns <- function(
  upload_col_names,
  column_tags,
  df_names,
  internal_hidden_cols = character(0)
) {
  choices <- derive_review_column_choices(upload_col_names, df_names, internal_hidden_cols)
  upload_col_names <- clean_column_names(upload_col_names)
  tagged_col_names <- clean_column_names(names(column_tags %||% character(0)))

  untagged_upload_cols <- setdiff(upload_col_names[upload_col_names %in% df_names], tagged_col_names)
  # Detailed query records remain available on demand and in exports. Showing
  # long JSON records by default makes ordinary source rows difficult to read.
  detail_cols <- intersect(c("resolver_query_details", "pubchem_query_details"), choices)
  unique(c(setdiff(choices, c(untagged_upload_cols, detail_cols)), review_required_visible_cols(df_names)))
}

reconcile_visible_review_columns <- function(
  selected_cols,
  upload_col_names,
  column_tags,
  df_names,
  internal_hidden_cols = character(0)
) {
  choices <- derive_review_column_choices(upload_col_names, df_names, internal_hidden_cols)
  required_visible_cols <- review_required_visible_cols(df_names)

  if (is.null(selected_cols)) {
    selected_cols <- derive_default_visible_review_columns(
      upload_col_names,
      column_tags,
      df_names,
      internal_hidden_cols
    )
  } else {
    selected_cols <- clean_column_names(selected_cols)
  }

  unique(c(intersect(selected_cols, choices), required_visible_cols))
}

derive_hidden_review_columns <- function(
  selected_cols,
  upload_col_names,
  column_tags,
  df_names,
  internal_hidden_cols = character(0)
) {
  choices <- derive_review_column_choices(upload_col_names, df_names, internal_hidden_cols)
  selected_cols <- reconcile_visible_review_columns(
    selected_cols,
    upload_col_names,
    column_tags,
    df_names,
    internal_hidden_cols
  )

  setdiff(choices, intersect(selected_cols, choices))
}

#' Review Results Module - UI
#'
#' @param id Module namespace ID
#'
#' @return UI elements for review results tab
#' @export
mod_review_results_ui <- function(id) {
  ns <- NS(id)

  # Filter persistence JavaScript - saves/restores reactable filters across re-renders
  filter_persist_js <- tags$script(HTML(sprintf(
    "
    (function() {
      var tableId = '%s';
      var savedFilters = [];
      var savedPageSize = 25;
      var unsubscribeSelection;
      var api = window.concertReviewFilters || {};

      api.tableId = tableId;
      api.apply = function(select) {
        var columnId = select.getAttribute('data-filter-column');
        Reactable.setFilter(tableId, columnId, select.value || undefined);
      };
      api.initialize = function(root) {
        var scope = root || document;
        var selects = scope.querySelectorAll ? scope.querySelectorAll('select.review-filter-selectize') : [];
        selects.forEach(function(select) {
          if (select.selectize || !window.jQuery || !jQuery.fn.selectize) return;
          jQuery(select).selectize({
            create: false,
            maxItems: 1,
            allowEmptyOption: true,
            closeAfterSelect: true,
            dropdownParent: 'body',
            maxOptions: 100,
            placeholder: 'Search all values',
            loadThrottle: 150,
            valueField: 'token', labelField: 'label', searchField: ['label'],
            load: function(query, callback) {
              var url = select.getAttribute('data-filter-url');
              if (!url) return callback();
              jQuery.getJSON(url, {query: query}).done(callback).fail(function() { callback(); });
            },
            onChange: function() {
              api.apply(select);
            }
          });
        });
      };
      api.setControlValue = function(select, value) {
        if (select.selectize) {
          if (value && !select.selectize.options[value]) {
            try {
              var token = JSON.parse(value);
              select.selectize.addOption({token: value, label: token.type === 'blank' ? '(Blank)' : String(token.value)});
            } catch (e) {}
          }
          select.selectize.setValue(value || '', true);
        } else {
          select.value = value || '';
        }
      };
      api.restoreControls = function(filters) {
        var container = document.getElementById(tableId);
        if (!container) return;
        container.querySelectorAll('select.review-filter-select').forEach(function(select) {
          var columnId = select.getAttribute('data-filter-column');
          var match = filters.find(function(filter) { return filter.id === columnId; });
          api.setControlValue(select, match ? match.value : '');
        });
      };
      api.clear = function() {
        try {
          var state = Reactable.getState(tableId);
          var filters = (state && state.filters) ? state.filters.slice() : [];
          filters.forEach(function(filter) {
            Reactable.setFilter(tableId, filter.id, undefined);
          });
        } catch (e) {}
        api.restoreControls([]);
      };
      window.concertReviewFilters = api;
      Shiny.addCustomMessageHandler('review-columns', function(message) {
        Reactable.setHiddenColumns(message.id, message.columns);
        api.initialize(document.getElementById(message.id));
      });

      // Before Shiny recalculates the output, save current filters
      $(document).on('shiny:recalculating', function(event) {
        if (event.target && event.target.id === tableId) {
          try {
            var state = Reactable.getState(tableId);
            savedPageSize = state.pageSize || 25;
            savedFilters = (state && state.filters) ? state.filters.slice() : [];
          } catch(e) {
            savedFilters = [];
          }
        }
      });

      // After the output is recalculated, initialize controls and restore filters
      $(document).on('shiny:value', function(event) {
        if (event.target && event.target.id === tableId) {
          var filtersToRestore = savedFilters.slice();
          savedFilters = [];
          setTimeout(function() {
            var container = document.getElementById(tableId);
            if (container) api.initialize(container);
            if (unsubscribeSelection) unsubscribeSelection();
            Shiny.setInputValue(tableId + '_selected_rows', []);
            unsubscribeSelection = Reactable.onStateChange(tableId, function(state) {
              // The experimental server backend reports only visible selected rows.
              // Row IDs retain selections on other pages and use original table indices.
              var rows = Object.keys(state.selectedRowIds).filter(function(id) {
                return state.selectedRowIds[id];
              }).map(function(id) { return Number(id) + 1; });
              Shiny.setInputValue(tableId + '_selected_rows', rows);
            });
            Reactable.setPageSize(tableId, savedPageSize);
            filtersToRestore.forEach(function(filter) {
              try {
                Reactable.setFilter(tableId, filter.id, filter.value);
              } catch(e) {}
            });
            api.restoreControls(filtersToRestore);
          }, 50);
        }
      });
    })();
  ",
    ns("curation_table")
  )))

  # Resolution dropdown JavaScript (namespace-aware)
  resolution_js <- tags$script(HTML(sprintf(
    "
    $(document).on('change', '.resolve-select', function() {
      var row = $(this).data('row');
      var column = $(this).val();
      if (column && column !== '') {
        Shiny.setInputValue('%s', {row: row, column: column}, {priority: 'event'});
      }
    });
  ",
    ns("resolve_row_choice")
  )))

  # Compare button JavaScript (for modal-based resolution)
  compare_js <- tags$script(HTML(sprintf(
    "
    $(document).on('click', '.compare-btn', function() {
      var row = $(this).data('row');
      Shiny.setInputValue('%s', {row: row, t: Math.random()}, {priority: 'event'});
    });

    $(document).on('click', '.change-resolution-link', function() {
      var row = $(this).data('row');
      Shiny.setInputValue('%s', {row: row, t: Math.random()}, {priority: 'event'});
    });

    $(document).on('click', '.modal-select-btn', function() {
      var column = $(this).data('column');
      Shiny.setInputValue('%s', {column: column, t: Math.random()}, {priority: 'event'});
      // Highlight selected card, unhighlight others
      $('.candidate-card').css({'border-color': '#dee2e6', 'background-color': '#fff'});
      $(this).closest('.candidate-card').css({'border-color': '#0d6efd', 'background-color': '#f0f7ff'});
      // Show confirm button
      $('#%s').show();
    });

    $(document).on('click', '.wqx-review-btn', function() {
      var row = $(this).data('row');
      Shiny.setInputValue('%s', {row: row, t: Math.random()}, {priority: 'event'});
    });

    $(document).on('click', '.expert-override-btn', function() {
      var row = $(this).data('row');
      Shiny.setInputValue('%s', {row: row, t: Math.random()}, {priority: 'event'});
    });

    $(document).on('click', '.related-parent-select-btn', function() {
      var dtxsid = $(this).data('dtxsid');
      Shiny.setInputValue('%s', {dtxsid: dtxsid, t: Math.random()}, {priority: 'event'});
    });
  ",
    ns("compare_row_click"),
    ns("compare_row_click"),
    ns("modal_candidate_select"),
    ns("confirm_container"),
    ns("wqx_review_click"),
    ns("expert_override_click"),
    ns("related_parent_select")
  )))

  # Inline DTXSID editing JavaScript (namespace-aware)
  dtxsid_edit_js <- tags$script(HTML(sprintf(
    "
    $(document).on('blur', '.dtxsid-edit', function() {
      var row = parseInt($(this).data('row'));
      var value = $(this).val().trim();
      Shiny.setInputValue('%s', {row: row, value: value, t: Math.random()}, {priority: 'event'});
    });
    $(document).on('keypress', '.dtxsid-edit', function(e) {
      if (e.which === 13) { $(this).blur(); }
    });
  ",
    ns("dtxsid_manual_edit")
  )))

  # Copy table to clipboard JavaScript
  copy_table_js <- tags$script(HTML(sprintf(
    "
    $(document).on('click', '#%s', function() {
      var table = document.querySelector('.ReactTable');
      if (!table) return;
      var rows = table.querySelectorAll('.rt-tr-group');
      var headers = table.querySelectorAll('.rt-th');
      var text = '';
      // Header row
      var hdr = [];
      headers.forEach(function(h) { if (h.offsetParent !== null) hdr.push(h.textContent.trim()); });
      text += hdr.join('\\t') + '\\n';
      // Data rows
      rows.forEach(function(row) {
        var cells = row.querySelectorAll('.rt-td');
        var vals = [];
        cells.forEach(function(c) { if (c.offsetParent !== null) vals.push(c.textContent.trim()); });
        text += vals.join('\\t') + '\\n';
      });
      navigator.clipboard.writeText(text).then(function() {
        Shiny.setInputValue('%s', {t: Math.random()});
      });
    });
  ",
    ns("copy_table"),
    ns("copy_done")
  )))

  clear_filters_js <- tags$script(HTML(sprintf(
    "
    $(document).on('click', '#%s', function() {
      if (window.concertReviewFilters) window.concertReviewFilters.clear();
    });
  ",
    ns("clear_table_filters")
  )))

  tagList(
    tags$style(HTML(paste0(
      "#",
      ns("review_results_ui"),
      " .review-action-toolbar { align-items: center; }",
      "#",
      ns("review_results_ui"),
      " .review-action-toolbar .shiny-input-container, ",
      "#",
      ns("review_results_ui"),
      " .review-table-toolbar .shiny-input-container { margin-bottom: 0; }",
      "#",
      ns("review_results_ui"),
      " .review-table-toolbar { align-items: center; }",
      "#",
      ns("review_results_ui"),
      " .review-column-select { width: 180px; }",
      "#",
      ns("review_results_ui"),
      " .review-column-dropdown .dropdown-toggle { min-width: 160px; }",
      "#",
      ns("review_results_ui"),
      " .review-column-dropdown .dropdown-menu { min-width: 300px; max-height: 340px; overflow-y: auto; }",
      "#",
      ns("review_results_ui"),
      " .review-column-dropdown .shiny-input-container { margin-bottom: 0; width: 100%; }",
      "#",
      ns("review_results_ui"),
      " .review-column-dropdown .form-check, ",
      "#",
      ns("review_results_ui"),
      " .review-column-dropdown .checkbox { margin-bottom: 0.25rem; }",
      # Filter selectize dropdowns are parented to <body> to escape the reactable
      # cell overflow; keep them above the table and cards.
      " .selectize-dropdown { z-index: 9999; }"
    ))),
    filter_persist_js,
    resolution_js,
    compare_js,
    dtxsid_edit_js,
    copy_table_js,
    clear_filters_js,
    reactable.extras::reactable_extras_dependency(),

    div(
      id = ns("review_results_ui"),

      # Content when curation completed
      conditionalPanel(
        condition = paste0("output['", ns("curation_completed"), "']"),

        # Statistics value boxes at top
        uiOutput(ns("curation_stats")),

        # QC statistics (conditional on qc_results being available)
        uiOutput(ns("qc_stats")),

        # En masse priority controls
        div(
          class = "card mb-3",
          div(class = "card-header", "Column Priority (Bulk Resolution)"),
          div(
            class = "card-body",
            uiOutput(ns("priority_controls")),
            actionButton(ns("apply_priority"), "Apply Priority", class = "btn-warning btn-sm mt-2")
          )
        ),

        # QC summary card (conditional on unhandled characters)
        uiOutput(ns("qc_summary_card")),

        # Header with Download button top-right and action buttons
        div(
          class = "d-flex justify-content-between align-items-center mb-3 mt-3",
          h4("Curated Results"),
          div(
            class = "d-flex gap-2 align-items-center flex-wrap review-action-toolbar",
            selectInput(
              ns("batch_row_flag"),
              label = NULL,
              choices = c(
                "Flag selected..." = "",
                "BAD" = "BAD",
                "FOLLOW-UP" = "FOLLOW-UP",
                "VERIFIED" = "VERIFIED",
                "Clear flag" = "CLEAR"
              ),
              width = "150px"
            ),
            textInput(
              ns("batch_row_flag_reason"),
              label = NULL,
              value = "",
              placeholder = "Reason",
              width = "220px"
            ),
            selectInput(
              ns("batch_review_disposition"),
              "Decision basis",
              choices = review_disposition_choices(),
              selected = "other",
              width = "180px"
            ),
            actionButton(
              ns("apply_batch_row_flag"),
              "Apply Flag",
              icon = icon("tags"),
              class = "btn-sm btn-outline-primary"
            ),
            actionButton(
              ns("clear_table_filters"),
              "Clear Filters",
              icon = icon("filter-circle-xmark"),
              class = "btn-sm btn-outline-secondary"
            ),
            actionButton(
              ns("filter_errors"),
              "Show Errors",
              icon = icon("filter"),
              class = "btn-sm btn-outline-secondary"
            ),
            actionButton(
              ns("filter_unassigned_untagged"),
              "Show Untagged Unresolved",
              icon = icon("filter"),
              class = "btn-sm btn-outline-secondary"
            ),
            shinyjs::hidden(
              actionButton(
                ns("accept_all_suggestions"),
                "Accept All Suggestions",
                icon = icon("wand-magic-sparkles"),
                class = "btn-sm btn-primary"
              )
            ),
            shinyjs::hidden(
              actionButton(
                ns("retag_selected"),
                "Re-tag Selected",
                icon = icon("tags"),
                class = "btn-sm btn-warning"
              )
            ),
            shinyjs::hidden(
              actionButton(
                ns("validate_all"),
                "Validate All",
                icon = icon("check"),
                class = "btn-sm btn-success"
              )
            ),
            actionButton(
              ns("rerun_qc"),
              "Re-run QC",
              icon = icon("arrows-rotate"),
              class = "btn-sm btn-outline-secondary"
            ),
            actionButton(
              ns("copy_table"),
              "Copy",
              icon = icon("copy"),
              class = "btn-sm btn-outline-secondary"
            ),
            actionButton(
              ns("show_replay_code"),
              "Code",
              icon = icon("code"),
              class = "btn-sm btn-outline-secondary"
            ),
            downloadButton(
              ns("download_csv"),
              "CSV",
              class = "btn-sm btn-outline-secondary d-inline-flex align-items-center justify-content-center",
              style = "line-height:1.5;"
            ),
            downloadButton(
              ns("download_curated"),
              "Download Excel",
              class = "btn-primary d-inline-flex align-items-center justify-content-center",
              style = "line-height:1.5;"
            ),
            conditionalPanel(
              condition = paste0("output['", ns("harmonization_completed"), "']"),
              div(
                class = "d-inline-flex gap-1 align-items-center",
                selectInput(
                  ns("toxval_format"),
                  NULL,
                  choices = c("CSV" = "csv", "Parquet" = "parquet"),
                  selectize = FALSE,
                  width = "110px"
                ),
                downloadButton(
                  ns("download_toxval"),
                  "ToxVal",
                  class = "btn-sm btn-outline-secondary d-inline-flex align-items-center justify-content-center",
                  style = "line-height:1.5;"
                )
              )
            )
          )
        ),

        # Table toolbar: column toggle + page size
        div(
          class = "mb-2 d-flex align-items-center gap-3 review-table-toolbar flex-wrap",
          div(
            class = "review-column-select",
            uiOutput(ns("col_visibility_dropdown"))
          )
        ),

        reactable::reactableOutput(ns("curation_table"))
      ),

      # Empty state when curation not completed
      conditionalPanel(
        condition = paste0("!output['", ns("curation_completed"), "']"),
        div(
          class = "text-center text-muted py-5",
          bsicons::bs_icon("hourglass-split", size = "3em"),
          h4("No results yet"),
          p("Run curation first to see results here.")
        )
      )
    )
  )
}

#' Review Results Module - Server
#'
#' @param id Module namespace ID
#' @param data_store Reactive values store from main app
#'
#' @return NULL (module has no return values)
#' @export
mod_review_results_server <- function(id, data_store) {
  moduleServer(id, function(input, output, session) {
    watch_project_review(data_store, session)

    load_wqx_override_choices <- function() {
      tryCatch(
        {
          cache_dir <- resolve_reference_cache_dir()
          build_wqx_override_choices(load_wqx_dictionary(cache_dir))
        },
        error = function(e) {
          notify_user(
            paste0("WQX dictionary unavailable: ", conditionMessage(e)),
            type = "warning",
            duration = 6
          )
          character(0)
        }
      )
    }

    update_wqx_override_selectize <- function(input_id = "expert_override_wqx") {
      choices <- load_wqx_override_choices()
      session$onFlushed(
        function() {
          updateSelectizeInput(session, input_id, choices = choices, selected = character(0), server = TRUE)
        },
        once = TRUE
      )
      invisible(choices)
    }

    prepare_identity_scope_review <- function(row_idx) {
      tryCatch(
        {
          rows <- get_group_rows(row_idx, isolate(data_store$dedup_group_map))
          data_store$identity_modal_context <- gui_identity_context(
            data_store$resolution_state,
            rows,
            data_store$column_tags
          )
          identity_scope_review_controls(session, data_store$identity_modal_context)
        },
        error = function(e) {
          data_store$identity_modal_context <- NULL
          div(class = "text-muted", conditionMessage(e))
        }
      )
    }

    output$identity_scope_evidence <- renderUI({
      context <- data_store$identity_modal_context[[input$identity_scope_target %||% ""]]
      req(context)
      tagList(
        tagged_row_summary(context$snapshot, 1L, data_store$column_tags),
        source_identifier_review_panel(context$snapshot, 1L, data_store$column_tags)
      )
    })

    output$identity_scope_result <- renderUI({
      context <- data_store$identity_modal_context[[input$identity_scope_target %||% ""]]
      req(context, data_store$resolution_state)
      row <- tryCatch(gui_identity_row(data_store$resolution_state, context$selector), error = function(e) NULL)
      req(row)
      source_identifier_review_panel(data_store$resolution_state, row, data_store$column_tags)
    })

    # Picks can name a DTXSID no search returned; fetch its details so the
    # export matches a curate_headless() replay of the same review.
    enrich_accepted <- function() {
      enriched <- enrich_accepted_dtxsids(data_store$resolution_state, data_store$enrichment_cache)
      data_store$enrichment_cache <- enriched$cache
      data_store$enrichment_failed <- union(data_store$enrichment_failed, enriched$failed_dtxsids)
      if (length(enriched$failed_dtxsids) > 0) {
        notify_user(
          sprintf(
            "Could not fetch details for %d DTXSID(s); CASRN, formula, and MW stay blank.",
            length(enriched$failed_dtxsids)
          ),
          type = "warning",
          duration = 8
        )
      }
    }

    observeEvent(
      input$identity_scope_save,
      {
        tryCatch(
          {
            context <- data_store$identity_modal_context[[input$identity_scope_target %||% ""]]
            if (is.null(context)) {
              stop("Choose one source row first.", call. = FALSE)
            }
            result <- gui_apply_identity_decision(
              data_store$resolution_state,
              data_store$identity_decisions,
              data_store$review_decision_evidence,
              data_store$script_baseline_state,
              context,
              input$identity_scope_action,
              input$identity_scope_kind,
              input$identity_scope_conflict,
              input$identity_scope_id,
              input$identity_scope_correspondence,
              input$identity_scope_reason,
              input$identity_scope_reference
            )
            if (
              !save_project_review(
                data_store,
                list(review_decision_evidence = result$review_decision_evidence),
                "Source decision",
                result
              )
            ) {
              return()
            }
            data_store$resolution_state <- result$resolution_state
            data_store$identity_decisions <- result$identity_decisions
            data_store$review_decision_evidence <- result$review_decision_evidence
            data_store$consensus_summary <- recalc_consensus_summary(result$resolution_state)
            enrich_accepted()
            state <- identity_review_state(result$resolution_state[result$row, , drop = FALSE])
            notify_user(
              paste(
                "Source decision saved. Identity:",
                state$identity_status,
                if (nzchar(state$identity_blockers)) paste("\u2014", state$identity_blockers) else ""
              ),
              type = "message"
            )
            data_store$identity_modal_context <- NULL
            removeModal()
          },
          error = function(e) notify_user(conditionMessage(e), type = "error")
        )
      },
      ignoreInit = TRUE
    )

    show_expert_override_modal <- function(row_idx) {
      req(data_store$resolution_state)

      row_idx <- suppressWarnings(as.integer(row_idx)[1])
      if (is.na(row_idx) || row_idx < 1L || row_idx > nrow(data_store$resolution_state)) {
        return()
      }

      data_store$override_modal_row_idx <- row_idx
      data_store$modal_row_idx <- row_idx
      row_status <- as.character(data_store$resolution_state$consensus_status[row_idx])
      current_flag <- if ("row_flag" %in% names(data_store$resolution_state)) {
        data_store$resolution_state$row_flag[row_idx]
      } else {
        NA_character_
      }
      current_reason <- if ("row_flag_reason" %in% names(data_store$resolution_state)) {
        data_store$resolution_state$row_flag_reason[row_idx]
      } else {
        NA_character_
      }
      tagged_summary <- tagged_row_summary(
        data_store$resolution_state,
        row_idx,
        data_store$column_tags
      )

      showModal(modalDialog(
        title = "Expert Override",
        tagList(
          div(class = "text-muted small mb-2", sprintf("Row %d - %s", row_idx, row_status)),
          tagged_summary,
          source_identifier_review_panel(data_store$resolution_state, row_idx, data_store$column_tags),
          row_flag_review_controls(session, current_flag, current_reason),
          review_override_controls(session),
          prepare_identity_scope_review(row_idx)
        ),
        footer = modalButton("Close"),
        size = "l",
        easyClose = TRUE
      ))

      update_wqx_override_selectize()
    }

    queue_current_review_override <- function(override_type, value) {
      row_idx <- data_store$override_modal_row_idx
      if (is.null(row_idx)) {
        notify_user("No row selected for override", type = "warning")
        return(FALSE)
      }

      override_type <- normalize_review_override_type(override_type)
      value <- trimws(as.character(value)[1])
      if (is.na(value) || !nzchar(value)) {
        notify_user("Enter an override value first", type = "warning")
        return(FALSE)
      }
      if (override_type == "dtxsid" && !grepl("^DTXSID\\d+$", value, ignore.case = TRUE)) {
        notify_user(
          paste0("Invalid format: ", value, ". Expected: DTXSIDxxxxxxx"),
          type = "warning",
          duration = 5
        )
        return(FALSE)
      }

      group_rows <- get_group_rows(row_idx, isolate(data_store$dedup_group_map))
      data_store$manual_queue <- queue_review_override(
        queue = data_store$manual_queue,
        row = row_idx,
        group_rows = group_rows,
        override_type = override_type,
        value = value
      )

      label <- if (override_type == "dtxsid") "DTXSID" else "WQX"
      showNotification(
        sprintf("%s override queued for %d row(s)", label, length(group_rows)),
        type = "message",
        duration = 3
      )

      removeModal()
      data_store$override_modal_row_idx <- NULL
      data_store$modal_row_idx <- NULL
      data_store$modal_selected_column <- NULL
      data_store$wqx_modal_row_idx <- NULL
      TRUE
    }

    # Curation statistics
    output$curation_stats <- renderUI({
      req(data_store$consensus_summary, data_store$resolution_state)

      summary <- data_store$consensus_summary

      # Calculate match rate from resolution_state
      total_rows <- nrow(data_store$resolution_state)
      matched_rows <- sum(!is.na(data_store$resolution_state$consensus_dtxsid))
      match_rate <- round((matched_rows / total_rows) * 100, 1)

      resolved <- summary$n_agree +
        (summary$n_agree_caveat %||% 0) +
        (summary$n_single %||% 0) +
        (summary$n_manual %||% 0) +
        (summary$n_wqx %||% 0) +
        (summary$n_auto_resolved %||% 0)
      errors <- (summary$n_error %||% 0) + (summary$n_unresolvable %||% 0)

      layout_columns(
        col_widths = c(2, 2, 2, 2, 2, 2),
        value_box(
          title = "Resolved",
          value = resolved,
          showcase = bsicons::bs_icon("check-circle-fill"),
          theme = "success"
        ),
        value_box(
          title = "Disagree",
          value = summary$n_disagree,
          showcase = bsicons::bs_icon("x-circle-fill"),
          theme = "danger"
        ),
        value_box(
          title = "Errors",
          value = errors,
          showcase = bsicons::bs_icon("exclamation-triangle-fill"),
          theme = "warning"
        ),
        value_box(
          title = "Match Rate",
          value = paste0(match_rate, "%"),
          showcase = bsicons::bs_icon("percent"),
          theme = "info"
        ),
        value_box(
          title = "Auto-Resolved",
          value = summary$n_auto_resolved %||% 0,
          showcase = bsicons::bs_icon("magic"),
          theme = "primary"
        ),
        value_box(
          title = "Suggested",
          value = summary$n_suggested %||% 0,
          showcase = bsicons::bs_icon("lightbulb"),
          theme = "info"
        )
      )
    })

    # QC statistics value boxes
    output$qc_stats <- renderUI({
      req(data_store$qc_results)

      qc_results <- data_store$qc_results

      # Determine themes based on counts
      rows_theme <- if (qc_results$rows_with_non_ascii == 0) "success" else "warning"
      chars_theme <- if (length(qc_results$unhandled_chars) == 0) "success" else "info"

      layout_columns(
        col_widths = c(6, 6),
        value_box(
          title = "Rows with Non-ASCII",
          value = qc_results$rows_with_non_ascii,
          showcase = bsicons::bs_icon("exclamation-circle"),
          theme = rows_theme
        ),
        value_box(
          title = "Unhandled Characters",
          value = length(qc_results$unhandled_chars),
          showcase = bsicons::bs_icon("question-circle"),
          theme = chars_theme
        )
      )
    })

    # QC summary card (only show if unhandled characters exist)
    output$qc_summary_card <- renderUI({
      req(data_store$qc_results)

      qc_results <- data_store$qc_results

      # Return NULL if no unhandled characters
      if (length(qc_results$unhandled_chars) == 0) {
        return(NULL)
      }

      # Build list of unhandled characters
      char_items <- lapply(names(qc_results$unhandled_chars), function(codepoint) {
        char_info <- qc_results$unhandled_chars[[codepoint]]
        tags$li(
          sprintf("%s (%s) found in %d rows", codepoint, char_info$char, char_info$count)
        )
      })

      div(
        class = "card border-warning mb-3",
        div(
          class = "card-header bg-warning text-dark",
          bsicons::bs_icon("exclamation-triangle"),
          " QC Warning: Unmapped Unicode Characters"
        ),
        div(
          class = "card-body",
          tags$ul(char_items)
        ),
        div(
          class = "card-footer text-muted small",
          "These characters will remain in your exported data."
        )
      )
    })

    # A column toggle changes the selection, never the source frame.
    review_columns <- reactive({
      req(data_store$resolution_state, data_store$column_tags, data_store$clean)

      df_names <- derive_review_display_column_names(names(data_store$resolution_state), data_store$qc_results)
      upload_col_names <- names(data_store$clean)
      internal_hidden <- c(
        review_internal_hidden_cols(df_names, data_store$dtxsid_cols %||% character(0)),
        review_empty_columns(data_store$resolution_state)
      )
      list(
        upload = upload_col_names,
        display = df_names,
        hidden = internal_hidden,
        choices = derive_review_column_choices(upload_col_names, df_names, internal_hidden)
      )
    })

    output$col_visibility_dropdown <- renderUI({
      columns <- review_columns()
      choices <- columns$choices
      if (length(choices) == 0) {
        return(tags$small(class = "text-muted", "No toggleable columns available"))
      }

      visible_cols <- reconcile_visible_review_columns(
        isolate(data_store$review_visible_cols),
        columns$upload,
        data_store$column_tags,
        columns$display,
        columns$hidden
      )

      selected <- intersect(visible_cols, choices)

      tags$div(
        class = "dropdown review-column-dropdown",
        tags$button(
          type = "button",
          class = "btn btn-sm btn-outline-secondary dropdown-toggle d-inline-flex align-items-center justify-content-between",
          `data-bs-toggle` = "dropdown",
          `data-bs-auto-close` = "outside",
          `aria-expanded` = "false",
          tags$span("Columns shown ", textOutput(session$ns("visible_cols_count"), inline = TRUE))
        ),
        tags$div(
          class = "dropdown-menu p-2 shadow-sm",
          onclick = "event.stopPropagation();",
          checkboxGroupInput(
            session$ns("visible_cols"),
            label = NULL,
            choices = stats::setNames(choices, choices),
            selected = selected,
            width = "100%"
          )
        )
      )
    })

    output$visible_cols_count <- renderText({
      columns <- review_columns()
      selected_source <- input$visible_cols %||% data_store$review_visible_cols
      visible_cols <- reconcile_visible_review_columns(
        selected_source,
        columns$upload,
        data_store$column_tags,
        columns$display,
        columns$hidden
      )

      paste0("(", length(visible_cols), ")")
    })

    observeEvent(
      input$visible_cols,
      {
        columns <- review_columns()
        data_store$review_visible_cols <- intersect(clean_column_names(input$visible_cols), columns$choices)
        hidden <- derive_hidden_review_columns(
          input$visible_cols,
          columns$upload,
          data_store$column_tags,
          columns$display,
          columns$hidden
        )
        session$sendCustomMessage(
          "review-columns",
          list(
            id = session$ns("curation_table"),
            columns = unique(c(hidden, columns$hidden))
          )
        )
      },
      ignoreNULL = TRUE
    )

    # Copy done notification
    observeEvent(input$copy_done, {
      showNotification("Table copied to clipboard", type = "message", duration = 2)
    })

    # CSV download handler
    output$download_csv <- review_download_handler(
      data_store,
      filename = function() {
        file_base <- if (!is.null(data_store$file_info)) {
          tools::file_path_sans_ext(data_store$file_info$name)
        } else {
          "curated_data"
        }
        paste0(file_base, "_curated_", format(Sys.Date(), "%Y%m%d"), ".csv")
      },
      content = function(file) {
        req(data_store$resolution_state)
        readr::write_csv(data_store$resolution_state, file)
      }
    )

    # Curation results table (vectorized + deduplicated)
    review_table_data <- reactive({
      req(data_store$resolution_state, data_store$dtxsid_cols)

      df <- init_resolution_state(data_store$resolution_state)
      df$consensus_status <- as.character(df$consensus_status)

      # Vectorized match_type (replaces O(n*m) sapply)
      df$match_type <- derive_match_type(df)
      df <- dplyr::relocate(df, match_type, .after = consensus_status)

      # QC flag column
      if (!is.null(data_store$qc_results) && length(data_store$qc_results$row_indices) > 0) {
        df$qc_flag <- NA_character_
        df$qc_flag[data_store$qc_results$row_indices] <- "WARN: non-ASCII"
        df <- dplyr::relocate(df, qc_flag, .after = match_type)
      }

      filtered <- filter_review_rows(
        df,
        error_filter_active = isTRUE(data_store$error_filter_active),
        unassigned_untagged_filter_active = isTRUE(data_store$unassigned_untagged_filter_active)
      )
      df <- filtered$df
      original_indices <- filtered$original_indices

      # --- Deduplication ---
      name_cols <- names(data_store$column_tags)[data_store$column_tags == "Name"]
      cas_cols <- names(data_store$column_tags)[data_store$column_tags == "CASRN"]
      group_cols <- c(
        name_cols,
        cas_cols,
        "consensus_dtxsid",
        "consensus_status",
        "match_type",
        "pubchem_query",
        "pubchem_cid_candidates",
        "pubchem_dtxsid_candidates",
        "parent_name_candidate",
        "parent_dtxsid_candidates",
        "resolver_dtxsid_candidate",
        "resolver_lookup_status",
        "resolver_query",
        "resolver_query_details",
        "pubchem_query_details",
        wqx_review_columns(df),
        grep("^tied_dtxsids", names(df), value = TRUE)
      )
      deduped <- deduplicate_review_rows(df, original_indices, group_cols)
      data_store$dedup_group_map <- deduped$dedup_group_map
      data_store$display_row_map <- deduped$display_row_map
      rep_indices <- deduped$rep_indices
      df_display <- deduped$df_display

      if (length(data_store$display_row_map) == 0) {
        data_store$selected_error_rows <- NULL
        data_store$selected_visible_rows <- NULL
      }

      # Vectorized Resolution column
      df_display$Resolution <- derive_resolution_html(df_display, rep_indices)

      df_display$.review_row <- rep_indices
      df_display
    })

    output$curation_table <- reactable::renderReactable({
      df_display <- review_table_data()
      dtxsid_cols <- data_store$dtxsid_cols
      # --- Column visibility ---
      upload_col_names <- names(data_store$clean)
      internal_hidden <- c(
        review_internal_hidden_cols(names(df_display), dtxsid_cols),
        review_empty_columns(df_display)
      )
      visible_extra <- isolate(input$visible_cols %||% data_store$review_visible_cols)
      hidden_by_visibility <- derive_hidden_review_columns(
        visible_extra,
        upload_col_names,
        data_store$column_tags,
        names(df_display),
        internal_hidden
      )
      hidden_cols <- setdiff(
        unique(c(internal_hidden, hidden_by_visibility)),
        review_required_visible_cols(names(df_display))
      )

      # Keep full data in resolution_state for downloads and review actions.
      df_display <- df_display[setdiff(names(df_display), setdiff(internal_hidden, ".review_row"))]
      build_review_results_table(df_display, hidden_cols, session)
    })

    # Priority Controls UI
    output$priority_controls <- renderUI({
      req(data_store$priority_order)

      priority <- data_store$priority_order

      # Generate UI for each column in priority order
      controls <- lapply(seq_along(priority), function(i) {
        col_name <- priority[i]
        display_name <- sub("^dtxsid_", "", col_name)

        div(
          class = "d-flex align-items-center mb-2",
          tags$span(
            class = "badge bg-secondary me-2",
            style = "width: 30px;",
            i
          ),
          tags$span(
            class = "flex-grow-1",
            display_name
          ),
          actionButton(
            session$ns(paste0("priority_up_", i)),
            "",
            icon = icon("arrow-up"),
            class = "btn-sm btn-outline-secondary me-1",
            disabled = if (i == 1) TRUE else NULL
          ),
          actionButton(
            session$ns(paste0("priority_down_", i)),
            "",
            icon = icon("arrow-down"),
            class = "btn-sm btn-outline-secondary",
            disabled = if (i == length(priority)) TRUE else NULL
          )
        )
      })

      do.call(tagList, controls)
    })

    # Handle priority up/down buttons dynamically
    observe({
      req(data_store$priority_order)
      priority <- data_store$priority_order

      lapply(seq_along(priority), function(i) {
        # Up button
        observeEvent(
          input[[paste0("priority_up_", i)]],
          {
            if (i > 1) {
              new_priority <- data_store$priority_order
              # Swap with previous
              temp <- new_priority[i - 1]
              new_priority[i - 1] <- new_priority[i]
              new_priority[i] <- temp
              data_store$priority_order <- new_priority
            }
          },
          ignoreInit = TRUE
        )

        # Down button
        observeEvent(
          input[[paste0("priority_down_", i)]],
          {
            if (i < length(data_store$priority_order)) {
              new_priority <- data_store$priority_order
              # Swap with next
              temp <- new_priority[i + 1]
              new_priority[i + 1] <- new_priority[i]
              new_priority[i] <- temp
              data_store$priority_order <- new_priority
            }
          },
          ignoreInit = TRUE
        )
      })
    })

    # Handle inline cell editing for manual DTXSID entry
    observeEvent(input$dtxsid_manual_edit, {
      info <- input$dtxsid_manual_edit
      row_idx <- info$row
      new_value <- trimws(as.character(info$value))

      if (new_value == "") {
        return()
      }

      current_status <- as.character(isolate(data_store$resolution_state)$consensus_status[row_idx])
      if (!current_status %in% c("error", "unresolvable")) {
        notify_user("Only error/unresolvable rows can be manually edited", type = "warning")
        return()
      }

      if (!grepl("^DTXSID\\d+$", new_value, ignore.case = TRUE)) {
        notify_user(
          paste0("Invalid format: ", new_value, ". Expected: DTXSIDxxxxxxx"),
          type = "warning",
          duration = 5
        )
        return()
      }

      group_rows <- get_group_rows(row_idx, isolate(data_store$dedup_group_map))
      data_store$manual_queue <- queue_review_override(
        queue = data_store$manual_queue,
        row = row_idx,
        group_rows = group_rows,
        override_type = "dtxsid",
        value = new_value
      )

      n_grp <- length(group_rows)
      msg <- if (n_grp > 1) {
        sprintf("%d rows queued for validation", n_grp)
      } else {
        paste0("Row ", row_idx, " queued for validation")
      }
      showNotification(msg, type = "message", duration = 2)
    })

    # Toggle Validate All button visibility based on queue length
    observe({
      has_queued <- review_override_queue_length(data_store$manual_queue) > 0
      if (has_queued) {
        shinyjs::show("validate_all")
      } else {
        shinyjs::hide("validate_all")
      }
    })

    observeEvent(input$expert_override_click, {
      show_expert_override_modal(input$expert_override_click$row)
    })

    observeEvent(input$queue_dtxsid_override, {
      queue_current_review_override("dtxsid", input$expert_override_dtxsid)
    })

    observeEvent(input$queue_wqx_override, {
      queue_current_review_override("wqx", input$expert_override_wqx)
    })

    observeEvent(input$find_related_parent, {
      req(data_store$resolution_state, data_store$dtxsid_cols)

      row_idx <- data_store$override_modal_row_idx
      row_idx <- suppressWarnings(as.integer(row_idx)[1])
      if (is.na(row_idx) || row_idx < 1L || row_idx > nrow(data_store$resolution_state)) {
        notify_user("No row selected for related-parent lookup", type = "warning")
        return()
      }

      parents <- NULL
      withProgress(message = "Finding related parent candidates...", value = 0, {
        incProgress(0.35, detail = "Querying related substances...")
        parents <- find_related_parent_candidates(
          data_store$resolution_state,
          row_idx,
          data_store$dtxsid_cols
        )
        incProgress(0.65, detail = "Preparing candidates...")
      })

      if (is.null(parents) || nrow(parents) == 0) {
        notify_user("No shared related parent candidates found.", type = "warning", duration = 5)
        return()
      }

      tagged_summary <- tagged_row_summary(
        data_store$resolution_state,
        row_idx,
        data_store$column_tags
      )

      showModal(modalDialog(
        title = "Related Parent Candidates",
        tagList(
          tagged_summary,
          related_parent_cards(parents)
        ),
        footer = modalButton("Close"),
        size = "l",
        easyClose = TRUE
      ))
    })

    observeEvent(input$related_parent_select, {
      dtxsid <- input$related_parent_select$dtxsid
      queue_current_review_override("dtxsid", dtxsid)
    })

    # Show/hide Accept All Suggestions based on suggested row count
    observe({
      req(data_store$resolution_state)
      pinned_vec <- !is.na(data_store$resolution_state$.pinned) & data_store$resolution_state$.pinned
      has_suggested <- any(
        data_store$resolution_state$consensus_status == "suggested" & !pinned_vec,
        na.rm = TRUE
      )
      if (has_suggested) {
        shinyjs::show("accept_all_suggestions")
      } else {
        shinyjs::hide("accept_all_suggestions")
      }
    })

    # Handle per-row resolution dropdown
    observeEvent(input$resolve_row_choice, {
      req(data_store$resolution_state, data_store$dtxsid_cols)

      choice <- input$resolve_row_choice
      row_idx <- choice$row
      chosen_column <- choice$column
      group_rows <- get_group_rows(row_idx, isolate(data_store$dedup_group_map))

      tryCatch(
        {
          if (chosen_column == "__none__") {
            updated_df <- data_store$resolution_state
            updated_df <- init_resolution_state(updated_df)
            updated_df$.pinned[group_rows] <- TRUE
            if (!persist_review_edit(data_store, updated_df)) {
              return()
            }
            data_store$resolution_state <- updated_df

            showNotification(
              sprintf("%d row(s) marked as skipped (None)", length(group_rows)),
              type = "message"
            )
          } else {
            updated_df <- data_store$resolution_state
            for (r in group_rows) {
              updated_df <- resolve_row(updated_df, r, chosen_column, data_store$dtxsid_cols)
            }
            if (!persist_review_edit(data_store, updated_df)) {
              return()
            }
            data_store$resolution_state <- updated_df

            showNotification(
              sprintf(
                "%d row(s) resolved using %s",
                length(group_rows),
                sub("^dtxsid_", "", chosen_column)
              ),
              type = "message"
            )
          }

          data_store$consensus_summary <- recalc_consensus_summary(data_store$resolution_state)
        },
        error = function(e) {
          notify_user(paste0("Error resolving row: ", e$message), type = "error")
        }
      )
    })

    # Handle Compare button click - open modal with candidate comparison
    observeEvent(input$compare_row_click, {
      req(data_store$resolution_state, data_store$dtxsid_cols)

      row_idx <- input$compare_row_click$row
      row_status <- as.character(data_store$resolution_state$consensus_status[row_idx])

      # Get suggested column for highlight logic (D-08 override flow)
      suggested_col <- if (".suggested_column" %in% names(data_store$resolution_state)) {
        data_store$resolution_state$.suggested_column[row_idx]
      } else {
        NA_character_
      }

      # Get resolution options with enrichment metadata
      options <- get_resolution_options(
        data_store$resolution_state,
        row_idx,
        data_store$dtxsid_cols,
        enrichment_cache = data_store$enrichment_cache
      )

      # Store modal state
      data_store$modal_row_idx <- row_idx
      data_store$override_modal_row_idx <- row_idx
      data_store$modal_selected_column <- NULL

      current_flag <- if ("row_flag" %in% names(data_store$resolution_state)) {
        data_store$resolution_state$row_flag[row_idx]
      } else {
        NA_character_
      }
      current_flag <- if (!is.na(current_flag)) current_flag else ""
      current_reason <- if ("row_flag_reason" %in% names(data_store$resolution_state)) {
        data_store$resolution_state$row_flag_reason[row_idx]
      } else {
        NA_character_
      }

      # Build tagged column summary for context
      tagged_summary <- tagged_row_summary(
        data_store$resolution_state,
        row_idx,
        data_store$column_tags
      )

      # Precompute scoring context outside lapply (O(1) lookup per candidate; per D-06)
      modal_input_name <- NA_character_
      modal_synonym_map <- NULL
      if (!is.null(data_store$column_tags) && !is.null(data_store$enrichment_cache)) {
        name_cols_modal <- names(data_store$column_tags)[data_store$column_tags == "Name"]
        if (length(name_cols_modal) > 0 && name_cols_modal[1] %in% names(data_store$resolution_state)) {
          modal_input_name <- as.character(data_store$resolution_state[[name_cols_modal[1]]][row_idx])
        }
        if ("synonyms" %in% names(data_store$enrichment_cache)) {
          ec <- data_store$enrichment_cache
          modal_synonym_map <- stats::setNames(ec$synonyms, ec$dtxsid)
        }
      }

      # Build candidate cards
      cards <- lapply(names(options), function(col) {
        opt <- options[[col]]

        # Compute per-candidate similarity score using precomputed context (per D-06)
        candidate_sim_score <- NA_real_
        if (!is.na(modal_input_name) && !is.null(modal_synonym_map)) {
          synonyms_str <- modal_synonym_map[opt$dtxsid]
          synonyms_str <- if (length(synonyms_str) == 1 && !is.na(synonyms_str)) synonyms_str else NA_character_
          candidate_sim_score <- score_one_candidate(
            input_name = modal_input_name,
            preferred_name = opt$preferredName,
            synonyms_str = synonyms_str,
            rank = opt$rank
          )
        }

        # Determine highlight style for suggested/auto_resolved candidate (D-14 override flow)
        is_suggested_candidate <- !is.na(suggested_col) && col == suggested_col
        card_border_style <- if (is_suggested_candidate && row_status == "suggested") {
          "border: 2px solid #0D6EFD; border-radius: 8px; transition: border-color 0.2s; background-color: #f0f7ff;"
        } else if (is_suggested_candidate && row_status == "auto_resolved") {
          "border: 2px solid #FFC107; border-radius: 8px; transition: border-color 0.2s; background-color: #fffdf0;"
        } else {
          "border: 2px solid #dee2e6; border-radius: 8px; transition: border-color 0.2s;"
        }

        # Badge for suggested/auto_resolved candidate
        evidence_only_candidate <- isTRUE(opt$evidence_only)
        candidate_badge <- if (evidence_only_candidate) {
          tags$span(class = "badge bg-secondary ms-2", "Evidence only")
        } else if (is_suggested_candidate && row_status == "suggested") {
          tags$span(class = "badge bg-primary ms-2", "Suggested")
        } else if (is_suggested_candidate && row_status == "auto_resolved") {
          tags$span(class = "badge bg-warning text-dark ms-2", "Auto-Selected")
        } else {
          NULL
        }
        candidate_dtxsid_label <- if (evidence_only_candidate || is.na(opt$dtxsid)) {
          "WQX evidence only (no DTXSID)"
        } else {
          opt$dtxsid
        }

        div(
          class = "candidate-card card mb-2",
          style = card_border_style,
          div(
            class = "card-body",
            div(
              class = "d-flex justify-content-between align-items-start",
              div(
                div(
                  class = "d-flex align-items-center",
                  if (evidence_only_candidate || is.na(opt$dtxsid)) {
                    tags$h6(class = "mb-1 fw-bold d-inline", candidate_dtxsid_label)
                  } else {
                    candidate_dtxsid_heading(opt$dtxsid)
                  },
                  candidate_badge
                ),
                if (!is.na(opt$preferredName)) tags$p(class = "mb-1 text-muted", opt$preferredName) else NULL
              ),
              div(
                class = "d-flex align-items-center gap-2",
                if (!is.na(candidate_sim_score)) {
                  tags$span(
                    class = "badge bg-info",
                    title = "Similarity score (Jaro-Winkler)",
                    sprintf("%.2f", candidate_sim_score)
                  )
                } else {
                  NULL
                },
                tags$button(
                  class = "modal-select-btn btn btn-sm btn-outline-success",
                  `data-column` = col,
                  "Select"
                )
              )
            ),
            tags$hr(class = "my-2"),
            div(
              class = "row small",
              div(class = "col-4", tags$strong("CASRN"), tags$br(), if (!is.na(opt$casrn)) opt$casrn else "N/A"),
              div(
                class = "col-4",
                tags$strong("Formula"),
                tags$br(),
                if (!is.na(opt$molecular_formula)) opt$molecular_formula else "N/A"
              ),
              div(
                class = "col-4",
                tags$strong("Mol. Weight"),
                tags$br(),
                if (!is.na(opt$molecular_weight)) round(opt$molecular_weight, 2) else "N/A"
              )
            ),
            div(
              class = "row small mt-2",
              div(class = "col-4", tags$strong("Source"), tags$br(), opt$source_column),
              div(class = "col-4", tags$strong("Match Type"), tags$br(), opt$source_tier),
              div(class = "col-4", tags$strong("Rank"), tags$br(), if (!is.na(opt$rank)) opt$rank else "N/A")
            )
          )
        )
      })

      # Build scrollable container
      cards_container <- if (length(cards) == 0) {
        div(class = "alert alert-warning mb-3", "No candidate matches available.")
      } else {
        div(style = "max-height: 60vh; overflow-y: auto;", cards)
      }

      flag_controls <- row_flag_review_controls(session, current_flag, current_reason)

      # "Accept Suggestion" button only shown for suggested rows
      accept_suggestion_btn <- if (row_status == "suggested") {
        tags$button(
          class = "btn btn-primary",
          onclick = sprintf(
            "Shiny.setInputValue('%s', {t: Math.random()}, {priority: 'event'});",
            session$ns("accept_suggestion")
          ),
          "Accept Suggestion"
        )
      } else {
        NULL
      }

      # Build modal footer
      footer <- tagList(
        accept_suggestion_btn,
        div(
          id = session$ns("confirm_container"),
          style = "display:none;",
          actionButton(session$ns("modal_confirm"), "Confirm & Close", class = "btn-primary")
        ),
        tags$button(
          class = "btn btn-outline-secondary",
          onclick = sprintf(
            "Shiny.setInputValue('%s', {t: Math.random()}, {priority: 'event'});",
            session$ns("modal_skip")
          ),
          "Skip this row"
        ),
        modalButton("Cancel")
      )

      # Show modal
      showModal(modalDialog(
        title = "Compare Candidates",
        tagList(
          tagged_summary,
          source_identifier_review_panel(data_store$resolution_state, row_idx, data_store$column_tags),
          flag_controls,
          cards_container,
          review_override_controls(session),
          prepare_identity_scope_review(row_idx)
        ),
        footer = footer,
        size = "l",
        easyClose = TRUE
      ))

      update_wqx_override_selectize()
    })

    observeEvent(
      input$modal_apply_row_flag,
      {
        row_idx <- data_store$modal_row_idx
        if (is.null(row_idx)) {
          return()
        }

        tryCatch(
          {
            group_rows <- get_group_rows(row_idx, isolate(data_store$dedup_group_map))
            updated_df <- set_row_flags(
              data_store$resolution_state,
              group_rows,
              input$modal_row_flag,
              reason = input$modal_row_flag_reason
            )
            evidence <- gui_flag_review_evidence(
              data_store$review_decision_evidence,
              data_store$script_baseline_state,
              updated_df,
              group_rows,
              data_store$column_tags,
              input$modal_review_disposition %||% "other",
              normalize_row_flag(input$modal_row_flag),
              input$modal_row_flag_reason,
              raw_data = data_store$clean
            )
            if (!persist_review_edit(data_store, updated_df, evidence, flags = TRUE)) {
              return()
            }
            data_store$review_decision_evidence <- evidence
            data_store$review_row_flags <- gui_review_row_flags(updated_df, data_store$column_tags)
            data_store$resolution_state <- updated_df

            flag <- normalize_row_flag(input$modal_row_flag)
            msg <- if (is.na(flag)) {
              sprintf("%d row(s) cleared", length(group_rows))
            } else {
              sprintf("%d row(s) flagged %s", length(group_rows), flag)
            }
            showNotification(msg, type = "message", duration = 2)
          },
          error = function(e) {
            notify_user(paste0("Error setting row flag: ", e$message), type = "error")
          }
        )
      },
      ignoreInit = TRUE
    )

    # Handle modal candidate selection
    observeEvent(input$modal_candidate_select, {
      data_store$modal_selected_column <- input$modal_candidate_select$column
    })

    # Handle modal confirm
    observeEvent(input$modal_confirm, {
      row_idx <- data_store$modal_row_idx
      chosen_column <- data_store$modal_selected_column

      if (is.null(chosen_column)) {
        notify_user("Please select a candidate first", type = "warning")
        return()
      }

      options <- get_resolution_options(
        data_store$resolution_state,
        row_idx,
        data_store$dtxsid_cols,
        enrichment_cache = data_store$enrichment_cache
      )

      group_rows <- get_group_rows(row_idx, isolate(data_store$dedup_group_map))
      updated_df <- data_store$resolution_state
      for (r in group_rows) {
        updated_df <- resolve_row(updated_df, r, chosen_column, data_store$dtxsid_cols)
        # Safety reinforcement: resolve_row (Plan 01) sets .resolution_method="manual"
        updated_df$.resolution_method[r] <- "manual"
      }
      if (!persist_review_edit(data_store, updated_df)) {
        return()
      }
      data_store$resolution_state <- updated_df
      data_store$consensus_summary <- recalc_consensus_summary(updated_df)

      opt <- options[[chosen_column]]
      notification_msg <- if (isTRUE(opt$evidence_only)) {
        sprintf("Resolved %d row(s) from WQX evidence: %s", length(group_rows), opt$preferredName)
      } else if (!is.na(opt$preferredName)) {
        sprintf("Resolved %d row(s): %s - %s", length(group_rows), opt$dtxsid, opt$preferredName)
      } else {
        sprintf("Resolved %d row(s): %s", length(group_rows), opt$dtxsid)
      }

      removeModal()
      showNotification(notification_msg, type = "message")

      data_store$modal_row_idx <- NULL
      data_store$modal_selected_column <- NULL
      data_store$override_modal_row_idx <- NULL
    })

    # Handle Accept Suggestion from modal (suggested rows only)
    observeEvent(input$accept_suggestion, {
      row_idx <- data_store$modal_row_idx
      if (is.null(row_idx)) {
        return()
      }

      suggested_col <- if (".suggested_column" %in% names(data_store$resolution_state)) {
        data_store$resolution_state$.suggested_column[row_idx]
      } else {
        NA_character_
      }

      if (is.na(suggested_col)) {
        notify_user("No suggestion available for this row", type = "warning")
        return()
      }

      tryCatch(
        {
          group_rows <- get_group_rows(row_idx, isolate(data_store$dedup_group_map))
          updated_df <- data_store$resolution_state
          for (r in group_rows) {
            updated_df <- resolve_row(updated_df, r, suggested_col, data_store$dtxsid_cols)
            updated_df$.resolution_method[r] <- "suggested-accept"
          }
          if (!persist_review_edit(data_store, updated_df)) {
            return()
          }
          data_store$resolution_state <- updated_df
          data_store$consensus_summary <- recalc_consensus_summary(updated_df)

          opt_dtxsid <- updated_df$consensus_dtxsid[row_idx]
          pref_col <- source_field_column(suggested_col, "preferredName")
          opt_pref <- if (pref_col %in% names(updated_df)) updated_df[[pref_col]][row_idx] else NA_character_
          notification_msg <- if (!is.na(opt_pref)) {
            sprintf("Accepted suggestion for %d row(s): %s - %s", length(group_rows), opt_dtxsid, opt_pref)
          } else {
            sprintf("Accepted suggestion for %d row(s): %s", length(group_rows), opt_dtxsid)
          }

          removeModal()
          showNotification(notification_msg, type = "message")

          data_store$modal_row_idx <- NULL
          data_store$modal_selected_column <- NULL
          data_store$override_modal_row_idx <- NULL
        },
        error = function(e) {
          notify_user(paste0("Error accepting suggestion: ", e$message), type = "error")
        }
      )
    })

    # Handle modal skip
    observeEvent(input$modal_skip, {
      row_idx <- data_store$modal_row_idx
      if (is.null(row_idx)) {
        return()
      }

      group_rows <- get_group_rows(row_idx, isolate(data_store$dedup_group_map))
      updated_df <- data_store$resolution_state
      updated_df <- init_resolution_state(updated_df)
      updated_df$.pinned[group_rows] <- TRUE
      if (!persist_review_edit(data_store, updated_df)) {
        return()
      }
      data_store$resolution_state <- updated_df
      data_store$consensus_summary <- recalc_consensus_summary(updated_df)

      removeModal()
      showNotification(
        sprintf("%d row(s) marked as skipped", length(group_rows)),
        type = "message"
      )

      data_store$modal_row_idx <- NULL
      data_store$modal_selected_column <- NULL
      data_store$override_modal_row_idx <- NULL
    })

    # Handle Validate All button for manual DTXSID entries
    observeEvent(input$validate_all, {
      queue <- data_store$manual_queue
      entries <- normalize_review_override_queue(queue)
      if (length(entries) == 0) {
        notify_user("No overrides to validate", type = "warning", duration = 3)
        return()
      }

      unique_dtxsids <- queued_dtxsid_values(entries)
      needs_wqx_dictionary <- has_wqx_overrides(entries)

      # Disable button during validation
      shinyjs::disable("validate_all")
      on.exit(shinyjs::enable("validate_all"))

      apply_result <- NULL
      withProgress(message = "Validating queued overrides...", value = 0, {
        validation_results <- NULL
        if (length(unique_dtxsids) > 0) {
          incProgress(0.2, detail = sprintf("Validating %d DTXSID(s)...", length(unique_dtxsids)))
          validation_results <- validate_manual_dtxsids(unique_dtxsids)
        } else {
          incProgress(0.2, detail = "No DTXSID overrides queued")
        }

        wqx_dictionary <- NULL
        if (needs_wqx_dictionary) {
          incProgress(0.2, detail = "Loading WQX dictionary...")
          wqx_dictionary <- tryCatch(
            load_wqx_dictionary(resolve_reference_cache_dir()),
            error = function(e) {
              notify_user(
                paste0("WQX dictionary unavailable: ", conditionMessage(e)),
                type = "warning",
                duration = 6
              )
              NULL
            }
          )
        } else {
          incProgress(0.2, detail = "No WQX overrides queued")
        }

        incProgress(0.4, detail = "Updating results...")
        apply_result <- apply_queued_review_overrides(
          resolution_state = data_store$resolution_state,
          queue = entries,
          validation_results = validation_results,
          wqx_dictionary = wqx_dictionary
        )

        if (!persist_review_edit(data_store, apply_result$resolution_state)) {
          return()
        }
        data_store$resolution_state <- apply_result$resolution_state
        if (apply_result$valid_rows > 0) {
          incProgress(0.1, detail = "Fetching details for picked DTXSIDs...")
          enrich_accepted()
        }

        # Clear queue
        data_store$manual_queue <- list()

        incProgress(0.2, detail = "Done")
      })

      # Summary notification
      msg <- sprintf(
        "Validation complete: %d row(s) updated, %d failed",
        apply_result$valid_rows,
        apply_result$invalid_entries
      )
      notify_user(msg, type = if (apply_result$invalid_entries > 0) "warning" else "message", duration = 8)

      # Detail notification for failures
      if (apply_result$invalid_entries > 0) {
        notify_user(
          paste("Failed entries:", paste(apply_result$invalid_details, collapse = "; ")),
          type = "error",
          duration = NULL # Stays until dismissed
        )
      }

      # Update consensus summary to reflect manual resolutions
      updated_df <- data_store$resolution_state
      data_store$consensus_summary <- recalc_consensus_summary(updated_df)
    })

    # Handle Re-run QC button
    observeEvent(input$rerun_qc, {
      req(data_store$resolution_state)

      withProgress(message = "Running QC checks...", value = 0, {
        incProgress(0.3, detail = "Scanning for non-ASCII characters...")

        # Run QC on current resolution state
        qc_results <- perform_unicode_qc(data_store$resolution_state, unicode_qc_skip_columns(data_store))
        data_store$qc_results <- qc_results

        incProgress(0.7, detail = "Complete")

        # Show result summary notification
        if (qc_results$rows_with_non_ascii == 0) {
          showNotification(
            "QC complete: No non-ASCII characters found",
            type = "message",
            duration = 3
          )
        } else {
          notify_user(
            sprintf(
              "QC complete: %d rows contain non-ASCII characters (%d unique characters)",
              qc_results$rows_with_non_ascii,
              length(qc_results$unhandled_chars)
            ),
            type = "warning",
            duration = 5
          )
        }
      })
    })

    # Handle en masse priority application
    observeEvent(input$apply_priority, {
      req(data_store$resolution_state, data_store$priority_order, data_store$dtxsid_cols)

      tryCatch(
        {
          before_dtxsid <- data_store$resolution_state$consensus_dtxsid

          # Apply priority chain
          updated_df <- apply_priority_chain(
            data_store$resolution_state,
            data_store$priority_order,
            data_store$dtxsid_cols
          )

          # Update state
          if (!persist_review_edit(data_store, updated_df)) {
            return()
          }
          data_store$resolution_state <- updated_df

          # The chain fills consensus_dtxsid and leaves the status as is, so
          # count changed picks rather than a drop in disagree rows.
          after_dtxsid <- updated_df$consensus_dtxsid
          resolved_count <- sum(!is.na(after_dtxsid) & (is.na(before_dtxsid) | after_dtxsid != before_dtxsid))

          # Recalculate consensus summary
          data_store$consensus_summary <- recalc_consensus_summary(updated_df)

          showNotification(
            paste0("Applied priority chain: ", resolved_count, " rows updated"),
            type = "message"
          )
        },
        error = function(e) {
          notify_user(
            paste0("Error applying priority: ", e$message),
            type = "error"
          )
        }
      )
    })

    # Handle Accept All Suggestions
    observeEvent(input$accept_all_suggestions, {
      req(data_store$resolution_state, data_store$dtxsid_cols)

      tryCatch(
        {
          pinned_vec <- !is.na(data_store$resolution_state$.pinned) & data_store$resolution_state$.pinned
          before_count <- sum(
            data_store$resolution_state$consensus_status == "suggested" & !pinned_vec,
            na.rm = TRUE
          )

          updated_df <- accept_all_suggestions(
            data_store$resolution_state,
            data_store$dtxsid_cols
          )

          if (!persist_review_edit(data_store, updated_df)) {
            return()
          }
          data_store$resolution_state <- updated_df
          data_store$consensus_summary <- recalc_consensus_summary(updated_df)

          showNotification(
            sprintf("%d suggestion(s) accepted", before_count),
            type = "message"
          )
        },
        error = function(e) {
          notify_user(
            "Failed to accept suggestions. Please try again.",
            type = "error"
          )
        }
      )
    })

    replay_script_text <- function() {
      check_project_review(data_store)
      req(data_store$resolution_state)
      tags <- data_store$column_tags %||% list()

      file_name <- if (!is.null(data_store$file_info) && !is.null(data_store$file_info$name)) {
        data_store$file_info$name
      } else {
        "input.csv"
      }
      file_base <- tools::file_path_sans_ext(basename(file_name))
      full_tag_map <- combine_tag_maps(
        data_store$column_tags,
        data_store$numeric_tags,
        data_store$metadata_tags,
        data_store$study_type_tags
      )

      baseline_state <- data_store$script_baseline_state %||% data_store$resolution_state
      review_overrides <- if (!is.null(data_store$project)) {
        project_replay_overrides(data_store$project_view)
      } else {
        build_review_overrides(
          baseline_state,
          gui_identity_replay_state(data_store$resolution_state, data_store$identity_decisions),
          tag_map = full_tag_map
        )
      }
      should_harmonize <- !is.null(data_store$harmonize_results) || !is.null(data_store$toxval_output)

      generate_concert_script(
        input_path = file_name,
        output_path = paste0(file_base, "_curated.xlsx"),
        tag_map = full_tag_map,
        header_row = data_store$detection$header_rows %||% data_store$detection$header_row,
        sheet = data_store$detection$sheet,
        review_overrides = review_overrides,
        wqx_threshold = data_store$wqx_threshold %||% 0.85,
        starts_with = isTRUE(data_store$starts_with),
        pubchem = isTRUE(data_store$pubchem),
        desalt = isTRUE(data_store$desalt),
        harmonize = should_harmonize,
        unit_map = data_store$unit_map_working,
        corrections = data_store$corrections_working,
        media_map = data_store$media_map_working,
        source_name = file_name,
        cleaning_steps = data_store$cleaning_steps %||%
          if (is.null(data_store$cleaned_data)) {
            lapply(default_cleaning_step_mask(), function(x) FALSE)
          } else {
            NULL
          },
        reference_lists = data_store$reference_lists,
        activate_all_references = isTRUE(data_store$activate_all_references),
        site_manifest = data_store$site_manifest,
        site_alias_map = data_store$site_alias_map,
        ignored_identifier_cols = data_store$ignored_identifier_cols %||% character(),
        review_decision_evidence = data_store$review_decision_evidence,
        identity_decisions = data_store$identity_decisions,
        candidate_validation = data_store$candidate_validation,
        toxval_identity_mode = data_store$toxval_identity_mode %||% "lookup",
        multi_analyte_resolutions = multi_analyte_resolutions_from_lineage(
          data_store$cleaned_data,
          names(tags)[tags == "Name"][1],
          names(tags)[tags == "CASRN"][1],
          data_store$cleaning_audit
        ),
        row_flags = if (is.null(data_store$project)) data_store$review_row_flags
      )
    }

    observeEvent(input$show_replay_code, {
      script <- tryCatch(
        replay_script_text(),
        error = function(e) {
          notify_user(
            paste("Could not generate replay script:", conditionMessage(e)),
            type = "error",
            duration = 8
          )
          NULL
        }
      )
      if (is.null(script)) {
        return()
      }

      textarea_id <- session$ns("replay_code_text")
      showModal(modalDialog(
        title = "Replay Code",
        tags$textarea(
          id = textarea_id,
          class = "form-control font-monospace",
          readonly = "readonly",
          spellcheck = "false",
          style = "min-height: 60vh; white-space: pre; overflow-wrap: normal; overflow-x: auto;",
          script
        ),
        footer = tagList(
          tags$button(
            "Copy",
            type = "button",
            class = "btn btn-outline-secondary",
            onclick = sprintf(
              "navigator.clipboard.writeText(document.getElementById('%s').value).then(function(){Shiny.setInputValue('%s', {t: Date.now()}, {priority: 'event'});});",
              textarea_id,
              session$ns("replay_code_copied")
            )
          ),
          downloadButton(
            session$ns("download_replay_script"),
            "Download R script",
            class = "btn-primary d-inline-flex align-items-center justify-content-center",
            style = "line-height:1.5;"
          ),
          modalButton("Close")
        ),
        size = "xl",
        easyClose = TRUE
      ))
    })

    observeEvent(input$replay_code_copied, {
      showNotification("Script copied", type = "message", duration = 2)
    })

    output$download_replay_script <- review_download_handler(
      data_store,
      filename = function() {
        file_base <- if (!is.null(data_store$file_info) && !is.null(data_store$file_info$name)) {
          tools::file_path_sans_ext(data_store$file_info$name)
        } else {
          "concert"
        }
        paste0(file_base, "_replay.R")
      },
      content = function(file) {
        writeLines(replay_script_text(), con = file)
      }
    )

    # Export Functionality
    output$download_curated <- review_download_handler(
      data_store,
      filename = function() {
        # Generate filename with timestamp
        file_base <- if (!is.null(data_store$file_info)) {
          tools::file_path_sans_ext(data_store$file_info$name)
        } else {
          "curated_data"
        }
        paste0(file_base, "_curated_", format(Sys.Date(), "%Y%m%d"), ".xlsx")
      },
      content = function(file) {
        req(data_store$resolution_state, data_store$consensus_summary)

        # Validate curated data size before export
        tryCatch(
          {
            validate_excel_size(data_store$resolution_state, "Curated Data")
          },
          error = function(e) {
            notify_user(
              paste("Export blocked:", conditionMessage(e)),
              type = "error",
              duration = NULL
            )
            return()
          }
        )

        full_tag_map <- combine_tag_maps(
          data_store$column_tags,
          data_store$numeric_tags,
          data_store$metadata_tags,
          data_store$study_type_tags
        )

        # Parents follow the reviewed DTXSIDs; cached lookups only fetch new IDs.
        export_state <- data_store$resolution_state
        if (isTRUE(data_store$desalt)) {
          parents <- add_structure_parents(
            export_state,
            data_store$parent_cache,
            enrichment_cache = data_store$enrichment_cache
          )
          data_store$parent_cache <- parents$cache
          export_state <- parents$data
          n_failed <- structure_parent_error_rows(export_state)
          if (n_failed) {
            showNotification(
              sprintf("Structure parent lookup failed for %d rows; export again to retry them.", n_failed),
              type = "warning",
              duration = 10
            )
          }
        }

        # Build export sheets
        sheets <- build_export_sheets(
          raw = data_store$raw,
          resolution_state = export_state,
          consensus_summary = data_store$consensus_summary,
          cleaning_audit = data_store$cleaning_audit,
          reference_lists = data_store$reference_lists,
          column_tags = full_tag_map,
          detection = data_store$detection,
          file_info = data_store$file_info,
          enrichment_cache = data_store$enrichment_cache,
          detected_data = data_store$clean,
          cleaned_data = data_store$cleaned_data,
          toxval_output = refresh_toxval_identity(
            data_store$toxval_output,
            data_store$resolution_state,
            data_store$harmonize_results$harmonized,
            identity_mode = data_store$toxval_identity_mode %||% "lookup"
          ),
          harmonize_audit = data_store$harmonize_audit,
          site_manifest = data_store$site_manifest,
          site_alias_map = data_store$site_alias_map,
          script_baseline_state = data_store$script_baseline_state,
          media_map = data_store$media_map_working,
          media_results = data_store$media_results,
          method_results = data_store$method_results,
          ignored_identifier_cols = data_store$ignored_identifier_cols %||% character(),
          cleaning_steps = data_store$cleaning_steps %||%
            if (is.null(data_store$cleaned_data)) {
              lapply(default_cleaning_step_mask(), function(x) FALSE)
            } else {
              NULL
            },
          review_decision_evidence = data_store$review_decision_evidence,
          identity_decisions = data_store$identity_decisions,
          candidate_validation = data_store$candidate_validation,
          toxval_identity_mode = data_store$toxval_identity_mode %||% "lookup",
          source_identifier_evidence = data_store$source_identifier_evidence,
          identifier_diagnostics = data_store$identifier_diagnostics
        )

        # Write to Excel
        write_curation_output(file, "xlsx", sheets = sheets)
      }
    )

    # --- Error Recovery Observers ---

    # Filter toggle observer
    observeEvent(input$filter_errors, {
      data_store$error_filter_active <- !isTRUE(data_store$error_filter_active)
      if (isTRUE(data_store$error_filter_active)) {
        data_store$unassigned_untagged_filter_active <- FALSE
      }

      # Update button label
      updateActionButton(
        session,
        "filter_errors",
        label = if (data_store$error_filter_active) "Show All" else "Show Errors"
      )
      updateActionButton(session, "filter_unassigned_untagged", label = "Show Untagged Unresolved")
    })

    observeEvent(input$filter_unassigned_untagged, {
      data_store$unassigned_untagged_filter_active <- !isTRUE(data_store$unassigned_untagged_filter_active)
      if (isTRUE(data_store$unassigned_untagged_filter_active)) {
        data_store$error_filter_active <- FALSE
      }

      updateActionButton(session, "filter_errors", label = "Show Errors")
      updateActionButton(
        session,
        "filter_unassigned_untagged",
        label = if (data_store$unassigned_untagged_filter_active) "Show All" else "Show Untagged Unresolved"
      )
    })

    observeEvent(input$clear_table_filters, {
      data_store$error_filter_active <- FALSE
      data_store$unassigned_untagged_filter_active <- FALSE
      data_store$selected_error_rows <- NULL
      data_store$selected_visible_rows <- NULL
      updateActionButton(session, "filter_errors", label = "Show Errors")
      updateActionButton(session, "filter_unassigned_untagged", label = "Show Untagged Unresolved")
      shinyjs::hide("retag_selected")
    })

    selected_review_rows <- reactive({
      selected <- suppressWarnings(as.integer(input$curation_table_selected_rows))
      row_map <- data_store$display_row_map
      selected <- selected[!is.na(selected) & selected > 0L & selected <= length(row_map)]
      get_group_rows(row_map[selected], data_store$dedup_group_map)
    })

    # Track selected rows and show/hide retag button
    observe({
      selected <- selected_review_rows()
      if (length(selected) > 0 && isTRUE(data_store$error_filter_active)) {
        data_store$selected_error_rows <- selected
        shinyjs::show("retag_selected")
      } else {
        data_store$selected_error_rows <- NULL
        shinyjs::hide("retag_selected")
      }
    })

    observe({
      selected <- selected_review_rows()
      data_store$selected_visible_rows <- if (length(selected)) selected else NULL
    })

    observeEvent(input$apply_batch_row_flag, {
      selected_rows <- data_store$selected_visible_rows
      if (is.null(selected_rows) || length(selected_rows) == 0) {
        notify_user("Select one or more visible rows first.", type = "warning")
        return()
      }

      if (is.null(input$batch_row_flag) || input$batch_row_flag == "") {
        notify_user("Choose a flag action first.", type = "warning")
        return()
      }

      tryCatch(
        {
          updated_df <- set_row_flags(
            data_store$resolution_state,
            selected_rows,
            input$batch_row_flag,
            reason = input$batch_row_flag_reason
          )
          evidence <- gui_flag_review_evidence(
            data_store$review_decision_evidence,
            data_store$script_baseline_state,
            updated_df,
            selected_rows,
            data_store$column_tags,
            input$batch_review_disposition %||% "other",
            normalize_row_flag(input$batch_row_flag),
            input$batch_row_flag_reason,
            raw_data = data_store$clean
          )
          if (!persist_review_edit(data_store, updated_df, evidence, flags = TRUE)) {
            return()
          }
          data_store$review_decision_evidence <- evidence
          data_store$review_row_flags <- gui_review_row_flags(updated_df, data_store$column_tags)
          data_store$resolution_state <- updated_df

          flag <- normalize_row_flag(input$batch_row_flag)
          msg <- if (is.na(flag)) {
            sprintf("%d row(s) cleared", length(selected_rows))
          } else {
            sprintf("%d row(s) flagged %s", length(selected_rows), flag)
          }
          showNotification(msg, type = "message")
          updateSelectInput(session, "batch_row_flag", selected = "")
          updateTextInput(session, "batch_row_flag_reason", value = "")
        },
        error = function(e) {
          notify_user(paste0("Error applying row flag: ", e$message), type = "error")
        }
      )
    })

    # Show re-tag modal
    observeEvent(input$retag_selected, {
      req(data_store$selected_error_rows, data_store$clean, data_store$column_tags)

      n_selected <- length(data_store$selected_error_rows)
      original_cols <- names(data_store$clean)

      # Build modal content with column tag selectors
      modal_content <- tagList(
        p(sprintf("Re-assign column tags for %d selected row(s).", n_selected)),
        p("Change tags below and click 'Apply & Re-curate' to run the full pipeline on selected rows."),
        hr(),
        lapply(original_cols, function(col) {
          current_tag <- data_store$column_tags[[col]] %||% ""
          div(
            class = "mb-3",
            selectInput(
              inputId = session$ns(paste0("retag_col_", col)),
              label = col,
              choices = list(
                "(none)" = "",
                "Name" = "Name",
                "CASRN" = "CASRN",
                "Source DTXSID" = "DTXSID",
                "Other" = "Other",
                "Synonym list" = "Synonym"
              ),
              selected = current_tag,
              width = "100%"
            )
          )
        })
      )

      showModal(modalDialog(
        title = sprintf("Re-tag %d Selected Rows", n_selected),
        modal_content,
        footer = tagList(
          tags$button(
            "Apply & Re-curate",
            class = "btn btn-primary",
            onclick = sprintf(
              "var tags = {};
              document.querySelectorAll('select[id^=\"%s\"]').forEach(function(el) {
                tags[el.id.replace('%s', '')] = el.value;
              });
              Shiny.setInputValue('%s', {tags: tags, t: Math.random()});",
              session$ns("retag_col_"),
              session$ns("retag_col_"),
              session$ns("apply_retag_trigger")
            )
          ),
          modalButton("Cancel")
        ),
        size = "l",
        easyClose = FALSE
      ))
    })

    # Apply re-tag and re-curate handler
    observeEvent(input$apply_retag_trigger, {
      selected_rows <- data_store$selected_error_rows

      if (is.null(selected_rows) || length(selected_rows) == 0) {
        notify_user("No rows selected. Please select error rows first.", type = "warning")
        removeModal()
        return()
      }

      # Read tags from JS trigger payload (Shiny modal inputs don't bind reliably)
      trigger_data <- input$apply_retag_trigger
      new_tags <- list()
      if (!is.null(trigger_data$tags)) {
        for (col in names(trigger_data$tags)) {
          tag_val <- trigger_data$tags[[col]]
          if (!is.null(tag_val) && tag_val != "") {
            new_tags[[col]] <- tag_val
          }
        }
      }

      # Now safe to close modal
      removeModal()

      if (length(new_tags) == 0) {
        notify_user("No columns tagged. Please select at least one tag.", type = "warning")
        return()
      }

      # Check if tags changed from original
      tags_changed <- !identical(sort(names(new_tags)), sort(names(data_store$column_tags))) ||
        !identical(new_tags[sort(names(new_tags))], data_store$column_tags[sort(names(data_store$column_tags))])

      # Extract subset of clean data for selected rows
      subset_data <- data_store$clean[selected_rows, , drop = FALSE]

      # Run full curation pipeline on subset (button is in modal which is already closed)

      withProgress(message = "Re-curating selected rows...", value = 0, {
        retry_result <- tryCatch(
          {
            run_curation_pipeline(
              clean_data = subset_data,
              column_tags = new_tags,
              pubchem = isTRUE(data_store$pubchem),
              desalt = isTRUE(data_store$desalt),
              original_data = subset_data,
              ignored_identifier_cols = intersect(
                data_store$ignored_identifier_cols %||% character(),
                names(subset_data)
              ),
              progress_callback = function(stage, msg) {
                incProgress(0.2, detail = msg)
              }
            )
          },
          error = function(e) {
            log_condition("selected-row re-curation", e)
            notify_user(paste("Re-curation failed:", e$message), type = "error", duration = NULL)
            NULL
          }
        )

        if (!is.null(retry_result)) {
          degraded <- search_failure_message(
            search_failure_summary(retry_result),
            "Re-curate these rows once the CompTox API recovers."
          )
          if (!is.null(degraded)) {
            notify_user(degraded, type = "warning", duration = NULL)
          }
          incProgress(0.3, detail = "Merging results...")

          # Merge retry results back into main state
          updated_state <- merge_retry_results(
            original_state = data_store$resolution_state,
            retry_results = retry_result$results,
            selected_row_indices = selected_rows,
            tags_changed = tags_changed
          )

          data_store$resolution_state <- updated_state

          # Update dtxsid_cols if new tag columns were added
          if (tags_changed) {
            data_store$dtxsid_cols <- grep("^dtxsid_", names(updated_state), value = TRUE)
          }

          # Count results
          n_resolved <- sum(
            updated_state$consensus_status[selected_rows] %in%
              c("agree", "agree_caveat", "single", "manual"),
            na.rm = TRUE
          )
          n_still_error <- sum(updated_state$consensus_status[selected_rows] == "unresolvable", na.rm = TRUE)

          notify_user(
            sprintf("Re-curation complete: %d resolved, %d unresolvable", n_resolved, n_still_error),
            type = if (n_still_error > 0) "warning" else "message",
            duration = 8
          )
        }
      })

      # Reset filter and selection state
      data_store$error_filter_active <- FALSE
      data_store$unassigned_untagged_filter_active <- FALSE
      data_store$selected_error_rows <- NULL
      updateActionButton(session, "filter_errors", label = "Show Errors")
      updateActionButton(session, "filter_unassigned_untagged", label = "Show Untagged Unresolved")

      # Update consensus summary
      updated_df <- data_store$resolution_state
      data_store$consensus_summary <- recalc_consensus_summary(updated_df)
    })

    # Handle WQX Review button click - open modal with review options
    observeEvent(input$wqx_review_click, {
      req(data_store$resolution_state)

      row_idx <- input$wqx_review_click$row
      if (is.null(row_idx) || row_idx < 1 || row_idx > nrow(data_store$resolution_state)) {
        return()
      }

      row <- data_store$resolution_state[row_idx, ]
      data_store$wqx_modal_row_idx <- row_idx
      data_store$override_modal_row_idx <- row_idx

      # Read display context
      name_cols <- names(data_store$column_tags)[data_store$column_tags == "Name"]
      input_name <- NA_character_
      for (nc in name_cols) {
        if (nc %in% names(row) && !is.na(row[[nc]])) {
          input_name <- row[[nc]]
          break
        }
      }
      # Get current preferred name from the same source chain as consensus_source
      current_name <- pick_source_aligned_values(row, "preferredName")[[1]]
      # Prefer override name if set
      if ("wqx_override_name" %in% names(row) && !is.na(row$wqx_override_name)) {
        current_name <- row$wqx_override_name
      }

      # Get match type from the same source chain as consensus_source
      match_tier_raw <- pick_source_aligned_values(row, "source_tier")[[1]]
      match_type_label <- switch(
        as.character(match_tier_raw),
        "wqx_exact" = "WQX Exact",
        "wqx_alias" = "WQX Alias",
        "wqx_fuzzy" = "WQX Fuzzy",
        "WQX"
      )

      # Confidence score (only for fuzzy), source-aligned like the displayed WQX name.
      confidence_raw <- pick_source_aligned_values(row, "wqx_confidence")[[1]]
      confidence <- suppressWarnings(as.numeric(confidence_raw))

      # Build context card (per D-07, UI-SPEC)
      context_card <- div(
        class = "card card-body bg-light mb-3",
        div(
          class = "row mb-2",
          div(class = "col-4", tags$strong("Input Name")),
          div(class = "col-8", if (!is.na(input_name)) input_name else "(unknown)")
        ),
        div(
          class = "row mb-2",
          div(class = "col-4", tags$strong("Current WQX Match")),
          div(class = "col-8", if (!is.na(current_name)) current_name else "(none)")
        ),
        div(
          class = "row mb-2",
          div(class = "col-4", tags$strong("Match Type")),
          div(class = "col-8", match_type_label)
        ),
        if (!is.na(confidence)) {
          div(
            class = "row mb-2",
            div(class = "col-4", tags$strong("Confidence Score")),
            div(class = "col-8", formatC(confidence, digits = 2, format = "f"))
          )
        }
      )

      override_section <- review_override_controls(session)

      # Closing the dialog does not record a vocabulary or identity decision.
      footer <- tagList(
        tags$button(
          class = "btn btn-outline-secondary",
          `data-dismiss` = "modal",
          `data-bs-dismiss` = "modal",
          "Close"
        ),
        tags$button(
          class = "btn btn-outline-danger",
          onclick = sprintf(
            "Shiny.setInputValue('%s', {t: Math.random()}, {priority: 'event'});",
            session$ns("wqx_reject_click")
          ),
          "Reject Match"
        )
      )

      showModal(modalDialog(
        title = "Review WQX Match",
        tagList(
          context_card,
          source_identifier_review_panel(data_store$resolution_state, row_idx, data_store$column_tags),
          override_section
        ),
        footer = footer,
        size = "l",
        easyClose = TRUE
      ))

      # onFlushed defers updateSelectizeInput to a second flush cycle. Without it,
      # both showModal and updateSelectizeInput land in the same flush - and Shiny's
      # client processes inputMessages before modal, so the update targets a DOM
      # element that doesn't exist yet and is silently dropped.
      update_wqx_override_selectize()
    })

    # Show "Use Selected Name" button when type-ahead selection is made
    observeEvent(
      input$wqx_typeahead,
      {
        if (!is.null(input$wqx_typeahead) && input$wqx_typeahead != "") {
          shinyjs::show("wqx_modal_confirm")
        } else {
          shinyjs::hide("wqx_modal_confirm")
        }
      },
      ignoreInit = TRUE,
      ignoreNULL = FALSE
    )

    # Handle WQX modal confirm - override with type-ahead selection
    observeEvent(input$wqx_modal_confirm, {
      queue_current_review_override("wqx", input$wqx_typeahead)
    })

    # Handle WQX reject - mark row unresolvable
    observeEvent(input$wqx_reject_click, {
      row_idx <- data_store$wqx_modal_row_idx
      if (is.null(row_idx)) {
        return()
      }

      # Group-propagated mutation (per D-08: consensus_status -> "unresolvable", needs_review -> TRUE)
      group_rows <- get_group_rows(row_idx, isolate(data_store$dedup_group_map))
      updated_df <- data_store$resolution_state

      if (!"needs_review" %in% names(updated_df)) {
        updated_df$needs_review <- FALSE
      }
      for (r in group_rows) {
        updated_df$consensus_status[r] <- "unresolvable"
        updated_df$needs_review[r] <- TRUE
      }
      if (!persist_review_edit(data_store, updated_df)) {
        return()
      }
      data_store$resolution_state <- updated_df
      data_store$consensus_summary <- recalc_consensus_summary(updated_df)

      removeModal()
      showNotification(
        sprintf("WQX match rejected for %d row(s) \u2014 marked unresolvable", length(group_rows)),
        type = "message"
      )
      data_store$wqx_modal_row_idx <- NULL
      data_store$override_modal_row_idx <- NULL
    })

    # Curation completed indicator
    output$curation_completed <- reactive({
      !is.null(data_store$curation_status) && data_store$curation_status == "completed"
    })
    outputOptions(output, "curation_completed", suspendWhenHidden = FALSE)

    # Harmonization completed indicator (gates the flat ToxVal export control)
    output$harmonization_completed <- reactive({
      !is.null(data_store$toxval_output)
    })
    outputOptions(output, "harmonization_completed", suspendWhenHidden = FALSE)

    output$download_toxval <- review_download_handler(
      data_store,
      filename = function() {
        file_base <- if (!is.null(data_store$file_info)) {
          tools::file_path_sans_ext(data_store$file_info$name)
        } else {
          "curated_data"
        }
        paste0(file_base, "_toxval_", format(Sys.Date(), "%Y%m%d"), ".", input$toxval_format)
      },
      content = function(file) {
        req(data_store$toxval_output)
        toxval <- refresh_toxval_identity(
          data_store$toxval_output,
          data_store$resolution_state,
          data_store$harmonize_results$harmonized,
          identity_mode = data_store$toxval_identity_mode %||% "lookup"
        )
        write_curation_output(file, input$toxval_format, toxval_tibble = toxval)
      }
    )
  })
}
