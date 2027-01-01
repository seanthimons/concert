# Data Detection Algorithms for Frontmatter Identification
# Functions for detecting where actual data begins in messy files

#' Detect data start using heuristic fill ratio method
#'
#' @param df Data frame to analyze
#' @param min_filled_ratio Minimum proportion of filled cells (default: 0.7)
#' @param min_cols Minimum number of filled cells required (default: 3)
#' @return List with header_row, data_start_row, metadata_rows, method, confidence
#' @export
detect_data_start_heuristic <- function(df, min_filled_ratio = 0.7, min_cols = 3) {
  if (nrow(df) == 0) {
    return(list(
      header_row = 1,
      data_start_row = 1,
      metadata_rows = integer(0),
      method = "heuristic",
      confidence = 0.1
    ))
  }

  # Calculate fill ratio for each row
  row_stats <- purrr::map_dfr(seq_len(min(nrow(df), 50)), function(i) {
    row_values <- df[i, ]

    # Count non-NA and non-empty cells
    filled_cells <- sum(!is.na(row_values) & row_values != "", na.rm = TRUE)
    total_cells <- ncol(df)
    fill_ratio <- filled_cells / total_cells

    # Calculate uniqueness ratio
    unique_vals <- dplyr::n_distinct(as.character(unlist(row_values)), na.rm = TRUE)
    unique_ratio <- unique_vals / max(filled_cells, 1)

    tibble::tibble(
      row_num = i,
      filled_cells = filled_cells,
      total_cells = total_cells,
      fill_ratio = fill_ratio,
      unique_ratio = unique_ratio
    )
  })

  # Find first row that meets criteria
  candidate_rows <- row_stats %>%
    dplyr::filter(
      filled_cells >= min_cols,
      fill_ratio >= min_filled_ratio,
      unique_ratio > 0.3 # Avoid rows with all same values
    )

  if (nrow(candidate_rows) == 0) {
    # Fallback: find row with highest fill ratio
    best_row <- row_stats %>%
      dplyr::slice_max(fill_ratio, n = 1) %>%
      dplyr::pull(row_num)

    if (length(best_row) == 0) {
      best_row <- 1
    }

    return(list(
      header_row = best_row,
      data_start_row = best_row,
      metadata_rows = if (best_row > 1) seq_len(best_row - 1) else integer(0),
      method = "heuristic",
      confidence = 0.4
    ))
  }

  # Get first qualifying row
  data_start <- candidate_rows$row_num[1]

  # Assume header is row before data_start (if exists and has reasonable fill ratio)
  header_row <- if (data_start > 1) {
    prev_row_fill <- row_stats %>%
      dplyr::filter(row_num == data_start - 1) %>%
      dplyr::pull(fill_ratio)

    if (length(prev_row_fill) > 0 && prev_row_fill > 0.5) {
      data_start - 1
    } else {
      data_start
    }
  } else {
    data_start
  }

  # Calculate confidence based on fill ratio consistency
  subsequent_rows <- row_stats %>%
    dplyr::filter(row_num >= data_start, row_num <= min(data_start + 10, nrow(df)))

  if (nrow(subsequent_rows) > 0) {
    avg_fill <- mean(subsequent_rows$fill_ratio, na.rm = TRUE)
    fill_sd <- sd(subsequent_rows$fill_ratio, na.rm = TRUE)
    confidence <- min(1.0, avg_fill * (1 - min(fill_sd, 0.3)))
  } else {
    confidence <- 0.6
  }

  return(list(
    header_row = header_row,
    data_start_row = header_row + 1L,
    metadata_rows = if (header_row > 1) seq_len(header_row - 1) else integer(0),
    method = "heuristic",
    confidence = confidence
  ))
}


#' Detect data start using pattern matching for common header keywords
#'
#' @param df Data frame to analyze
#' @return List with header_row, data_start_row, method, confidence
#' @export
detect_pattern_based <- function(df) {
  if (nrow(df) == 0) {
    return(list(
      header_row = 1,
      data_start_row = 1,
      method = "pattern",
      confidence = 0.1
    ))
  }

  # Common header keywords (case-insensitive) - Chemistry focused
  header_indicators <- c(
    # General
    "name",
    "id",
    "date",
    "type",
    "value",
    "code",
    "description",
    "amount",
    "status",
    "category",
    "number",
    # Chemistry specific
    "chemical",
    "cas",
    "formula",
    "molecular",
    "structure",
    "compound",
    "substance",
    "reagent",
    "solvent",
    "hazard",
    "safety",
    "ghs",
    "sds",
    "msds",
    "quantity",
    "qty",
    "mass",
    "volume",
    "concentration",
    "purity",
    "grade",
    "supplier",
    "manufacturer",
    "storage",
    "location",
    "expiry",
    "batch",
    "lot"
  )

  # Score each row based on keyword matches
  row_scores <- purrr::map_dbl(seq_len(min(nrow(df), 20)), function(i) {
    row_text <- tolower(paste(as.character(df[i, ]), collapse = " "))

    # Count keyword matches
    keyword_matches <- sum(stringr::str_detect(row_text, header_indicators))

    # Bonus for having multiple short text values (typical of headers)
    row_values <- as.character(df[i, ])
    short_text_count <- sum(nchar(row_values) > 2 & nchar(row_values) < 30, na.rm = TRUE)

    # Combined score
    keyword_matches + (short_text_count * 0.1)
  })

  # Find row with highest score
  if (all(row_scores == 0)) {
    # No pattern matches found
    return(list(
      header_row = 1,
      data_start_row = 2,
      method = "pattern",
      confidence = 0.2
    ))
  }

  header_row <- which.max(row_scores)
  max_score <- max(row_scores)

  # Calculate confidence based on score
  confidence <- min(1.0, max_score / length(header_indicators))

  return(list(
    header_row = header_row,
    data_start_row = header_row + 1,
    method = "pattern",
    confidence = confidence
  ))
}


#' Detect data start by checking column type consistency
#'
#' @param df Data frame to analyze
#' @param scan_rows Number of rows to scan after each candidate (default: 50)
#' @return List with header_row, data_start_row, method, confidence
#' @export
detect_by_type_consistency <- function(df, scan_rows = 50) {
  if (nrow(df) < 3) {
    return(list(
      header_row = 1,
      data_start_row = 2,
      method = "type_consistency",
      confidence = 0.3
    ))
  }

  # Test candidate header positions
  candidates <- seq_len(min(20, nrow(df) - 2))

  scores <- purrr::map_dbl(candidates, function(header_candidate) {
    header_likeness <- score_header_likeness(df[header_candidate, , drop = FALSE])

    # Extract sample data after potential header
    start_row <- header_candidate + 1
    end_row <- min(nrow(df), start_row + scan_rows - 1)

    if (start_row > nrow(df)) {
      return(0)
    }

    sample_data <- df[start_row:end_row, , drop = FALSE]

    if (nrow(sample_data) < 2) {
      return(0)
    }

    # Check type consistency for each column
    type_stability <- purrr::map_dbl(seq_len(ncol(sample_data)), function(col_idx) {
      col_data <- sample_data[[col_idx]]

      # Remove NAs for type checking
      col_data_clean <- col_data[!is.na(col_data)]

      if (length(col_data_clean) < 2) {
        return(0.5) # Neutral score for columns with too few values
      }

      # Check if column appears to be numeric
      numeric_ratio <- sum(suppressWarnings(!is.na(as.numeric(as.character(col_data_clean))))) / length(col_data_clean)

      # Check if column has consistent type
      is_consistent <- if (numeric_ratio > 0.8) {
        # Mostly numeric
        1.0
      } else if (numeric_ratio < 0.2) {
        # Mostly text
        0.9
      } else {
        # Mixed types
        0.3
      }

      is_consistent
    })

    # Average type stability across columns
    mean(type_stability, na.rm = TRUE) * (0.5 + 0.5 * header_likeness)
  })

  # Find best candidate
  best_idx <- which.max(scores)
  best_score <- scores[best_idx]

  if (length(best_idx) == 0 || best_score < 0.3) {
    return(list(
      header_row = 1,
      data_start_row = 2,
      method = "type_consistency",
      confidence = 0.3
    ))
  }

  return(list(
    header_row = candidates[best_idx],
    data_start_row = candidates[best_idx] + 1,
    method = "type_consistency",
    confidence = best_score
  ))
}

score_header_likeness <- function(row_values) {
  values <- trimws(as.character(unlist(row_values, use.names = FALSE)))
  values <- values[!is.na(values) & nzchar(values)]

  if (length(values) == 0) {
    return(0)
  }

  filled_ratio <- length(values) / max(ncol(row_values), 1)
  unique_ratio <- dplyr::n_distinct(tolower(values)) / length(values)
  numeric_ratio <- mean(suppressWarnings(!is.na(as.numeric(values))))

  filled_ratio * unique_ratio * (1 - numeric_ratio)^2
}


#' Validate a manual header row against the raw data
#'
#' @param row Requested header row, or a run of consecutive rows for a header
#'   that spans several rows
#' @param n_rows Number of rows in the raw data
#' @return NULL when valid, otherwise a user-facing error message
#' @keywords internal
manual_header_row_error <- function(row, n_rows) {
  if (length(row) == 0 || !is.numeric(row) || !all(is.finite(row)) || any(row < 1) || any(row != round(row))) {
    return("Header row must be a whole number of 1 or more.")
  }
  if (any(diff(row) != 1)) {
    return("Header rows must be consecutive, such as 1:2.")
  }
  if (max(row) > n_rows) {
    return(paste0("Header row exceeds file length (", n_rows, " rows)."))
  }
  NULL
}


#' Main ensemble detection function combining all methods
#'
#' @param df Data frame to analyze
#' @param mode Detection mode: "auto" or "manual"
#' @param manual_row Manual header row number (used if mode = "manual"). A run
#'   of rows such as `1:2` reads a header that spans several rows.
#' @param min_filled_ratio,min_cols Passed to [detect_data_start_heuristic()]
#' @param scan_rows Passed to [detect_by_type_consistency()]
#' @return List with detection results including all_results for debugging.
#'   `header_rows` holds every header row, `header_row` the last of them, and
#'   `sheet` the worksheet name (NULL for CSV). Rows count from the first
#'   non-blank row of the sheet, as in `df`, so they can differ from Excel's.
#' @details When `df` carries merged ranges (see [safely_read_file()]), automatic
#'   detection also takes in the group labels above, and the sub-labels below,
#'   the detected header row. A manual row is used exactly as given.
#'
#'   The method with the highest confidence wins. Ties go to the
#'   earlier method in the order heuristic, pattern, type_consistency.
#' @export
detect_data_start <- function(
  df,
  mode = "auto",
  manual_row = NULL,
  min_filled_ratio = 0.7,
  min_cols = 3,
  scan_rows = 50
) {
  # Manual override
  if (mode == "manual" && !is.null(manual_row)) {
    err <- manual_header_row_error(manual_row, nrow(df))
    if (!is.null(err)) {
      stop(err, call. = FALSE)
    }
    return(set_header_rows(
      list(method = "manual", confidence = 1.0, all_results = list()),
      manual_row,
      df
    ))
  }

  raw_df <- df
  df <- fill_merged_labels(raw_df)

  # Run all detection methods with error handling
  methods <- list(
    heuristic = purrr::safely(detect_data_start_heuristic)(df, min_filled_ratio, min_cols),
    pattern = purrr::safely(detect_pattern_based)(df),
    type_consistency = purrr::safely(detect_by_type_consistency)(df, scan_rows)
  )

  # Extract successful results
  results <- methods %>%
    purrr::map("result") %>%
    purrr::compact()

  # If all methods failed, use fallback
  if (length(results) == 0) {
    return(set_header_rows(
      list(
        method = "fallback",
        confidence = 0.3,
        all_results = list(),
        errors = purrr::map(methods, "error") %>% purrr::compact()
      ),
      1,
      raw_df
    ))
  }

  # Select method with highest confidence; which.max takes the first on a
  # tie, so list order above is the tie-break priority
  confidences <- purrr::map_dbl(results, ~ .$confidence)
  best_idx <- which.max(confidences)
  best_result <- results[[best_idx]]

  header_rows <- resolve_header_block(raw_df, best_result$header_row)
  if (length(header_rows) > 1) {
    message(sprintf(
      "Merged cells: rows %d to %d are read as one header. Set the header rows by hand if that is wrong.",
      header_rows[[1]],
      header_rows[[length(header_rows)]]
    ))
    best_result <- set_header_rows(best_result, header_rows, raw_df)
  } else {
    data_start_row <- best_result$data_start_row
    best_result <- set_header_rows(best_result, header_rows, raw_df)
    best_result$data_start_row <- data_start_row
  }

  # Store all results for debugging
  best_result$all_results <- results

  return(best_result)
}


set_header_rows <- function(detection, header_rows, raw_df) {
  first <- header_rows[[1]]
  last <- header_rows[[length(header_rows)]]
  detection$header_row <- last
  detection$header_rows <- as.integer(header_rows)
  detection$data_start_row <- last + 1
  detection$metadata_rows <- if (first > 1) seq_len(first - 1) else integer(0)
  detection$sheet <- attr(raw_df, "sheet")
  detection
}


# --- Merged cells ---
#
# `attr(raw_df, "merges")` holds the real merged ranges (r1, r2, c1, c2) of an
# xlsx sheet. Raw data stay as read: a merged range has a value in its first
# cell only.

cell_text <- function(raw_df, row) {
  text <- trimws(vapply(raw_df[row, ], function(v) as.character(v[[1]]), character(1), USE.NAMES = FALSE))
  text[text %in% ""] <- NA_character_
  text
}

# Merges that span the whole table are titles or notes, never column labels.
# So is a merge that starts at the left edge with nothing else on its row.
is_title_merge <- function(raw_df, merges) {
  vapply(
    seq_len(nrow(merges)),
    function(i) {
      m <- merges[i, ]
      others <- setdiff(which(!is.na(cell_text(raw_df, m$r1))), m$c1)
      m$c2 > m$c1 && (length(others) == 0L && m$c1 == 1L || m$c1 == 1L && m$c2 == ncol(raw_df))
    },
    logical(1)
  )
}

# Copy used only to score header candidates: a label merged over three columns
# should count as three filled cells, or the first data row wins.
fill_merged_labels <- function(raw_df, max_row = 100L) {
  merges <- attr(raw_df, "merges")
  merges <- merges[merges$r1 <= max_row, ]
  if (is.null(merges) || nrow(merges) == 0L) {
    return(raw_df)
  }
  merges <- merges[!is_title_merge(raw_df, merges), ]
  for (i in seq_len(nrow(merges))) {
    m <- merges[i, ]
    value <- as.character(raw_df[[m$c1]][[m$r1]])
    rows <- m$r1:m$r2
    for (j in m$c1:m$c2) {
      column <- as.character(raw_df[[j]])
      column[rows] <- ifelse(is.na(column[rows]), value, column[rows])
      raw_df[[j]] <- column
    }
  }
  raw_df
}

# Text or a year, not a measurement or a CASRN
is_label_like <- function(x) {
  grepl("^(19|20)\\d{2}$", x) |
    is.na(suppressWarnings(as.numeric(x))) & !grepl("^[<>~=]?\\s*[-+.0-9]+([eE%].*)?$", x)
}

#' Find every row of a header that uses merged cells
#'
#' Starts from the detected row and adds rows only where the merged ranges show
#' that they belong to the same header:
#' - below: the next row holds only labels (no numbers or CASRNs), and either a
#'   label is merged down into it or it splits a label merged across columns
#' - above: a label is merged down from the row above, or that row holds group
#'   labels merged across part of the table
#' @return Integer vector of consecutive rows.
#' @keywords internal
resolve_header_block <- function(raw_df, header_row) {
  merges <- attr(raw_df, "merges")
  first <- last <- as.integer(header_row)
  if (is.null(merges) || nrow(merges) == 0L || last > nrow(raw_df)) {
    return(first)
  }
  merges <- merges[merges$r1 <= last + 10L, ]
  merges <- merges[!is_title_merge(raw_df, merges), ]
  joins <- function(upper) any(merges$r1 <= upper & merges$r2 > upper)
  wide_at <- function(row) merges[merges$r1 <= row & merges$r2 >= row & merges$c2 > merges$c1, ]

  while (last + 1L < nrow(raw_df)) {
    below <- cell_text(raw_df, last + 1L)
    own <- which(!is.na(below))
    if (!all(is_label_like(below[own]))) {
      break
    }
    if (!joins(last)) {
      wide <- wide_at(last)
      above <- cell_text(raw_df, last)
      covered <- unlist(Map(seq, wide$c1, wide$c2))
      splits <- mapply(function(from, to) length(unique(below[intersect(own, from:to)])) > 1L, wide$c1, wide$c2)
      if (!any(unlist(splits)) || !all(own %in% covered | is.na(above[own]))) {
        break
      }
    }
    last <- last + 1L
  }

  while (first > 1L) {
    if (!joins(first - 1L)) {
      above <- cell_text(raw_df, first - 1L)
      wide <- wide_at(first - 1L)
      # "Lab: | ACME (merged)" directly above a header is report metadata
      beside_label <- !is.na(above[[1]]) && !1L %in% wide$c1 && !is.na(cell_text(raw_df, first)[[1]])
      if (nrow(wide) == 0L || beside_label) {
        break
      }
    }
    first <- first - 1L
  }
  first:last
}

# Column labels from the header rows. Labels stacked over one column are joined
# ("Result" over "Min" -> "Result Min"); a merged label reaches every column it
# covers.
header_labels <- function(raw_df, header_rows) {
  merges <- attr(raw_df, "merges")
  labels <- lapply(header_rows, function(r) {
    # One header row and no merges: as.character() on the row, as before
    text <- if (length(header_rows) == 1L) as.character(raw_df[r, ]) else cell_text(raw_df, r)
    here <- merges[merges$r1 <= r & merges$r2 >= r, ]
    for (i in seq_len(NROW(here))) {
      cols <- here$c1[[i]]:here$c2[[i]]
      blank <- is.na(cell_text(raw_df, r)[cols])
      text[cols[blank]] <- cell_text(raw_df, here$r1[[i]])[[here$c1[[i]]]]
    }
    text
  })
  if (length(labels) == 1L) {
    return(labels[[1]])
  }
  vapply(
    seq_along(raw_df),
    function(j) {
      parts <- vapply(labels, `[[`, character(1), j)
      parts <- parts[!is.na(parts)]
      paste(parts[!duplicated(parts)], collapse = " ")
    },
    character(1)
  )
}

# Give each row under a vertical merge the merged value. Only the merge's first
# column is filled: a name merged across Name and CASRN is not a CASRN. Rows
# with nothing else in them stay empty, so no records are invented.
fill_merged_body <- function(raw_df, data_start_row) {
  merges <- attr(raw_df, "merges")
  if (is.null(merges)) {
    return(raw_df)
  }
  merges <- merges[merges$r1 >= data_start_row & merges$r2 > merges$r1, ]
  if (nrow(merges) == 0L) {
    return(raw_df)
  }
  is_blank <- function(column) is.na(column) | (if (is.character(column)) column %in% "" else FALSE)
  has_values <- !Reduce(`&`, lapply(raw_df, is_blank))
  filled <- integer(ncol(raw_df))
  for (j in unique(merges$c1)) {
    m <- merges[merges$c1 == j, ]
    to <- unlist(Map(seq, m$r1 + 1L, m$r2))
    from <- rep(m$r1, m$r2 - m$r1)
    column <- raw_df[[j]]
    use <- is_blank(column)[to] & has_values[to] & !is_blank(column)[from]
    column[to[use]] <- column[from[use]]
    raw_df[[j]] <- column
    filled[[j]] <- sum(use)
  }
  if (any(filled > 0L)) {
    message(sprintf("Repeated merged values down column %s.", paste(which(filled > 0L), collapse = ", ")))
  }
  raw_df
}


#' Extract clean data based on detection results
#'
#' Merged ranges recorded by [safely_read_file()] are resolved here: a label
#' merged across columns names each of them, labels stacked over a column are
#' joined, and a value merged down a column is repeated on each row it covers.
#'
#' @param raw_df Raw data frame
#' @param detection Detection results from detect_data_start()
#' @return Cleaned data frame with proper headers
#' @export
extract_clean_data <- function(raw_df, detection) {
  header_row <- detection$header_row
  data_start_row <- detection$data_start_row

  # Extract column names from header row
  if (header_row <= nrow(raw_df)) {
    col_names <- header_labels(raw_df, detection$header_rows %||% header_row)

    # Handle empty or NA column names
    col_names <- ifelse(is.na(col_names) | col_names == "", paste0("Column_", seq_along(col_names)), col_names)

    # A label over several columns repeats: Result, Result 2
    nth <- stats::ave(seq_along(col_names), col_names, FUN = seq_along)
    col_names <- make.unique(ifelse(nth > 1L, paste(col_names, nth), col_names))
  } else {
    col_names <- names(raw_df)
  }

  raw_df <- fill_merged_body(raw_df, data_start_row)

  # Extract data rows
  if (data_start_row <= nrow(raw_df)) {
    clean_data <- raw_df[data_start_row:nrow(raw_df), , drop = FALSE]
    names(clean_data) <- col_names
  } else {
    # No data rows, return empty tibble with column names
    clean_data <- tibble::tibble()
    for (col in col_names) {
      clean_data[[col]] <- character(0)
    }
  }

  # Convert to tibble
  clean_data <- tibble::as_tibble(clean_data)

  return(clean_data)
}


# Raw read -> analysis table, shared by the app and the headless stages.
extract_ingested_table <- function(raw_df, detection) {
  clean <- extract_clean_data(raw_df, detection)
  first <- if (ncol(clean) > 0) clean[[1]] else character()
  gaps <- sum(is.na(first) | first %in% "")
  guessing <- gaps / max(length(first), 1L) > 0.3 && gaps < length(first)
  if (is.null(attr(raw_df, "merges"))) {
    # CSV and .xls do not say which cells were merged, so fall back to the guess
    clean <- handle_merged_cells(clean)
    if (guessing) {
      message(sprintf("Filled %d blank cells down column '%s', assuming merged cells.", gaps, names(clean)[[1]]))
    }
  } else if (guessing) {
    message(sprintf(
      "Column '%s' has %d blank cells that are not merged in the workbook; they stay blank.",
      names(clean)[[1]],
      gaps
    ))
  }
  clean <- janitor::clean_names(clean)
  janitor::remove_empty(clean, which = c("rows", "cols"))
}


#' Guess merged cells by filling down the first column
#'
#' For files that do not record merged cells (CSV, `.xls`): fills the first
#' column down when more than 30% of it is blank. `.xlsx` files record their
#' merged ranges, which [extract_clean_data()] uses instead.
#'
#' @param df Data frame to process
#' @return Data frame with filled merged cells
#' @export
handle_merged_cells <- function(df) {
  if (ncol(df) == 0 || nrow(df) == 0) {
    return(df)
  }

  # Check first column for merged cell pattern
  first_col <- df[[1]]
  first_col_non_na <- first_col[!is.na(first_col) & first_col != ""]

  # If first column has many NAs and some repeated values, likely merged
  na_ratio <- sum(is.na(first_col) | first_col == "") / length(first_col)

  if (na_ratio > 0.3 && length(first_col_non_na) > 0) {
    # Fill down first column
    df <- df %>%
      tidyr::fill(1, .direction = "down")
  }

  return(df)
}
