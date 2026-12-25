mixture_keyword <- function(x) {
  stringr::str_detect(x, "(?i)\\b(?:mixtures?|blends?|combinations?|formulations?|compositions?|compounded)\\b")
}

#' Identify names consisting entirely of a molecular formula
#'
#' Checks case-sensitive element symbols, counts, simple groups, hydrates
#' and charge suffixes. Both CO and Co qualify. Single letters are excluded.
#' Matching syntax does not establish chemical identity.
#' @param x Character vector of names.
#' @return A logical vector preserving missing values.
#' @export
is_formula_name <- function(x) {
  stopifnot(is.character(x))
  atom <- paste0("(?:", formula_elements, ")(?:[1-9][0-9]*)?")
  group <- paste0("(?:", atom, "|\\((?:", atom, ")+\\)(?:[1-9][0-9]*)?)+")
  pattern <- paste0("^", group, "(?:[.\u00b7](?:[1-9][0-9]*)?", group, ")*[+-]?$")
  nchar(x) >= 2L & stringr::str_detect(x, pattern)
}

#' Extract parenthetical warnings from chemical names
#' @param name_vector Character vector of source names.
#' @return One character vector per name, empty for no warnings and NA for missing names.
#' @export
extract_hazard_warnings <- function(name_vector) {
  stopifnot(is.character(name_vector))
  words <- "(?i)\\b(?:carcinogen\\w*|mutagen\\w*|teratogen\\w*|irritant\\w*|irritat\\w*|hazard(?:ous)?|toxic(?:ity)?)\\b"
  phrases <- stringr::str_extract_all(name_vector, paste0("\\([^()]*", words, "[^()]*\\)"))
  lapply(phrases, function(x) substring(x, 2L, nchar(x) - 1L))
}

# Inspect source strings before synonym splitting. Never change the search pool.
name_advisories <- function(state) {
  tags <- state$tag_map
  cols <- names(tags)[unlist(tags) %in% "Name"]
  empty <- tibble::tibble(
    row_index = integer(),
    column = character(),
    original = character(),
    formula = logical(),
    mixture_keyword = logical(),
    generic = logical(),
    hazard_warning = character()
  )
  dplyr::bind_rows(
    empty,
    lapply(cols, function(col) {
      values <- as.character(state$clean_data[[col]])
      x <- unique(values[!is.na(values)])
      if (!length(x)) {
        return(NULL)
      }
      formula <- is_formula_name(trimws(x))
      mixture <- mixture_keyword(x)
      generic <- tolower(trimws(x)) %in%
        c("fragrance", "perfume", "parfum", "surfactant", "pigment", "proprietary", "flavor", "colourant", "colorant")
      hazard <- vapply(extract_hazard_warnings(x), paste, character(1), collapse = "; ")
      idx <- match(values, x)
      keep <- which((formula | mixture | generic | nzchar(hazard))[idx])
      i <- idx[keep]
      if (!length(i)) {
        return(NULL)
      }
      tibble::tibble(
        row_index = keep,
        column = col,
        original = values[keep],
        formula = formula[i],
        mixture_keyword = mixture[i],
        generic = generic[i],
        hazard_warning = hazard[i]
      )
    })
  )
}
