# Workbook structure that readxl does not report: which sheets are hidden and
# which cell ranges are merged. Both come straight from the xlsx XML.

xlsx_xml <- function(path, part) {
  if (!part %in% utils::unzip(path, list = TRUE)$Name) {
    return(NULL)
  }
  con <- unz(path, part, open = "rb")
  on.exit(close(con))
  chunks <- list()
  while (length(chunk <- readBin(con, "raw", n = 2^20)) > 0L) {
    chunks[[length(chunks) + 1L]] <- chunk
  }
  xml2::read_xml(do.call(c, chunks))
}

#' List the worksheets of an Excel workbook
#'
#' @param filepath Path to an `.xlsx` or `.xls` file.
#' @return Tibble with `name`, `hidden` and `part` (the worksheet's path inside
#'   an `.xlsx`). `.xls` files do not report hidden sheets, so `hidden` is
#'   `FALSE` and `part` is `NA` for them. Chart sheets are left out.
#' @keywords internal
excel_sheet_info <- function(filepath) {
  info <- tryCatch(
    {
      book <- xlsx_xml(filepath, "xl/workbook.xml")
      rels <- xlsx_xml(filepath, "xl/_rels/workbook.xml.rels")
      sheets <- xml2::xml_find_all(book, "//*[local-name()='sheets']/*[local-name()='sheet']")
      # The id attribute's namespace prefix varies between writers
      ids <- vapply(
        sheets,
        function(s) xml2::xml_text(xml2::xml_find_first(s, "@*[local-name()='id']")),
        character(1)
      )
      links <- xml2::xml_find_all(rels, "//*[local-name()='Relationship']")
      link <- links[match(ids, xml2::xml_attr(links, "Id"))]
      target <- xml2::xml_attr(link, "Target")
      out <- tibble::tibble(
        name = xml2::xml_attr(sheets, "name"),
        hidden = xml2::xml_attr(sheets, "state") %in% c("hidden", "veryHidden"),
        part = ifelse(startsWith(target, "/"), sub("^/", "", target), paste0("xl/", target))
      )
      out[grepl("/worksheet$", xml2::xml_attr(link, "Type")), ]
    },
    error = function(e) NULL,
    warning = function(w) NULL
  )
  if (is.null(info) || nrow(info) == 0L) {
    info <- tibble::tibble(name = readxl::excel_sheets(filepath), hidden = FALSE, part = NA_character_)
  }
  info
}

# Days between the workbook's day 0 and 1899-12-30: 1462 in the 1904 date
# system. NA for .xls, where the date system cannot be read.
excel_epoch_offset <- function(filepath) {
  book <- tryCatch(xlsx_xml(filepath, "xl/workbook.xml"), error = function(e) NULL, warning = function(w) NULL)
  if (is.null(book)) {
    return(NA_real_)
  }
  flag <- xml2::xml_attr(xml2::xml_find_first(book, "//*[local-name()='workbookPr']"), "date1904")
  if (flag %in% c("1", "true")) 1462 else 0
}

# The sheet to read: the requested one, or the first visible one.
resolve_excel_sheet <- function(info, sheet = NULL) {
  if (!is.null(sheet)) {
    if (length(sheet) != 1L || !sheet %in% info$name) {
      stop(
        "sheet '",
        paste(sheet, collapse = ", "),
        "' not found. Available sheets: ",
        paste(info$name, collapse = ", "),
        call. = FALSE
      )
    }
    return(as.character(sheet))
  }
  visible <- info$name[!info$hidden]
  c(visible, info$name)[[1]]
}

no_merges <- function() {
  tibble::tibble(r1 = integer(), r2 = integer(), c1 = integer(), c2 = integer())
}

# <mergeCells> follows <sheetData>, which can be tens of MB, so stream the part
# and keep only the text from <mergeCells> onward.
read_merge_refs <- function(filepath, part, chunk_size = 2^23) {
  con <- unz(filepath, part, open = "rb")
  on.exit(close(con))
  tag <- "<(\\w+:)?mergeCells[ >]"
  overlap <- 64L
  tail_bytes <- raw()
  block <- NULL
  while (length(chunk <- readBin(con, "raw", n = chunk_size)) > 0L) {
    if (is.null(block)) {
      buffer <- c(tail_bytes, chunk)
      hit <- if (length(grepRaw("mergeCells", buffer, fixed = TRUE))) grepRaw(tag, buffer) else integer()
      if (length(hit)) {
        block <- buffer[hit:length(buffer)]
      } else {
        tail_bytes <- utils::tail(buffer, overlap)
      }
    } else {
      block <- c(block, chunk)
    }
    if (!is.null(block) && length(grepRaw("</(\\w+:)?mergeCells>", block))) {
      break
    }
  }
  if (is.null(block)) {
    return(character())
  }
  text <- rawToChar(block)
  text <- sub("</(\\w+:)?mergeCells>.*$", "", text)
  refs <- regmatches(text, gregexpr("ref=[\"'][A-Z]+[0-9]+:[A-Z]+[0-9]+[\"']", text))[[1]]
  gsub("^ref=.|.$", "", refs)
}

# "A" -> 1, "AA" -> 27
excel_col_number <- function(letters_ref) {
  vapply(
    strsplit(letters_ref, "", fixed = TRUE),
    function(x) as.integer(Reduce(function(acc, d) acc * 26 + d, match(x, LETTERS), 0)),
    integer(1)
  )
}

#' Merged ranges of an xlsx sheet, in the row and column numbers of `df`
#'
#' readxl drops leading blank rows and columns, so sheet coordinates are shifted
#' by comparing `df` with a read anchored at A1.
#' @return Tibble with `r1`, `r2`, `c1`, `c2`; no rows when nothing is merged;
#'   `NULL` when the ranges cannot be known (`.xls`).
#' @keywords internal
read_merged_ranges <- function(filepath, sheet, part, df) {
  if (is.na(part)) {
    return(NULL)
  }
  refs <- read_merge_refs(filepath, part)
  if (length(refs) == 0L) {
    return(no_merges())
  }
  corners <- do.call(rbind, strsplit(refs, ":", fixed = TRUE))
  rows <- function(k) as.integer(sub("^[A-Z]+", "", corners[, k]))
  cols <- function(k) excel_col_number(sub("[0-9]+$", "", corners[, k]))
  anchored <- readxl::read_excel(
    filepath,
    sheet = sheet,
    range = readxl::cell_limits(c(1L, 1L), c(NA_integer_, NA_integer_)),
    col_names = FALSE,
    col_types = "text",
    .name_repair = "minimal"
  )
  row_shift <- nrow(anchored) - nrow(df)
  col_shift <- ncol(anchored) - ncol(df)
  merges <- tibble::tibble(
    r1 = rows(1L) - row_shift,
    r2 = rows(2L) - row_shift,
    c1 = cols(1L) - col_shift,
    c2 = cols(2L) - col_shift
  )
  # A merge whose first cell lies outside the table read has no value to give
  merges <- merges[merges$r1 >= 1L & merges$c1 >= 1L & merges$r1 <= nrow(df) & merges$c1 <= ncol(df), ]
  merges$r2 <- pmin(merges$r2, nrow(df))
  merges$c2 <- pmin(merges$c2, ncol(df))
  merges[order(merges$r1, merges$c1), ]
}
