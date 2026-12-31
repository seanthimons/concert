# Use the installed writer for headers, styling, uncommon sheets and exact numeric spellings.
prepare_workbook <- function(x) {
  n <- vapply(x, nrow, integer(1))
  m <- vapply(x, ncol, integer(1))
  stopifnot(max(n) <= 1048575L, max(m) <= 16384L)
  large <- n >= 500L
  reduced <- x
  reduced[large] <- lapply(x[large], function(df) utils::head(df, 3L))
  dictionary <- numeric()
  for (sheet in x[large]) {
    for (column in Filter(is.double, sheet)) {
      dictionary <- union(dictionary, unique(column))
      if (length(dictionary) >= 50000L) return(NULL)
    }
  }
  dictionary <- as.numeric(dictionary[!is.na(dictionary)])
  if (!all(is.finite(dictionary))) {
    return(NULL)
  }
  numeric_text <- character()
  if (length(dictionary)) {
    path <- tempfile("numbers-", fileext = ".xlsx")
    on.exit(unlink(path), add = TRUE)
    writexl::write_xlsx(data.frame(n = dictionary), path = path, constant_memory = TRUE)
    xml <- local({
      con <- unz(path, "xl/worksheets/sheet1.xml", "rb")
      on.exit(close(con))
      rawToChar(readBin(con, "raw", n = 5000000L))
    })
    numeric_text <- gsub("</?v>", "", regmatches(xml, gregexpr("<v>[^<]+</v>", xml))[[1]])
    stopifnot(length(numeric_text) == length(dictionary))
  }
  path2 <- tempfile("structure-", fileext = ".xlsx")
  on.exit(unlink(path2), add = TRUE)
  writexl::write_xlsx(reduced, path2, constant_memory = TRUE)
  header <- utils::unzip(path2, list = TRUE)
  stopifnot(!any(header$Name == "xl/sharedStrings.xml"))
  parts <- setNames(
    lapply(seq_len(nrow(header)), function(i) {
      con <- unz(path2, header$Name[i], "rb")
      on.exit(close(con))
      bytes <- readBin(con, "raw", n = header$Length[i])
      stopifnot(length(bytes) == header$Length[i])
      bytes
    }),
    header$Name
  )
  indexes <- match(names(parts), paste0("xl/worksheets/sheet", seq_along(x), ".xml"), nomatch = 0L)
  indexes[!indexes %in% which(large)] <- 0L
  stopifnot(sum(indexes > 0) == sum(large))
  list(parts = parts, ids = indexes, n = n, values = dictionary, texts = numeric_text)
}

# Pinned writexl 2.0.1 uses row streaming at an estimated 128 MiB (110
# bytes per cell). Leave some headroom and defer all other layouts to it.
streamable_workbook <- function(x) {
  if (
    !is.list(x) ||
      is.object(x) ||
      !length(x) ||
      is.null(names(x)) ||
      anyNA(names(x)) ||
      !all(nzchar(names(x))) ||
      anyDuplicated(names(x))
  ) {
    return(FALSE)
  }
  plain <- function(sheet) {
    classes <- class(sheet)
    identical(classes, "data.frame") || identical(classes, c("tbl_df", "tbl", "data.frame"))
  }
  if (!all(vapply(x, plain, logical(1)))) {
    return(FALSE)
  }
  cells <- vapply(x, function(sheet) as.numeric(nrow(sheet)) * ncol(sheet), numeric(1))
  if (sum(cells) < 1250000 || any(cells > 100000000) || all(vapply(x, nrow, integer(1)) < 500L)) {
    return(FALSE)
  }
  simple_column <- function(column) {
    is.null(attributes(column)) &&
      typeof(column) %in% c("integer", "logical", "character", "double") &&
      (!is.double(column) || !any(is.nan(column)))
  }
  all(vapply(
    x,
    function(sheet) {
      nrow(sheet) < 500L ||
        (ncol(sheet) > 0L && all(nzchar(names(sheet))) && all(vapply(sheet, simple_column, logical(1))))
    },
    logical(1)
  ))
}

parallel_workbook_writer <- function(
  threads = 4L,
  source = system.file("scripts", "parallel_workbook.cpp", package = "concert", mustWork = TRUE),
  cache_dir = tempdir()
) {
  stopifnot(length(threads) == 1L, threads %in% 1:4)
  if (utils::packageVersion("writexl") != "2.0.1") {
    stop("Parallel export requires writexl 2.0.1. Use the standard writer on other versions.")
  }
  runtime <- new.env(parent = globalenv())
  withr::local_envvar(c(PKG_LIBS = "-lminizip -lz"))
  Rcpp::sourceCpp(source, env = runtime, cacheDir = cache_dir)
  function(sheets, path) {
    # The caller stages and checks the workbook before renaming it into place.
    if (file.exists(path)) {
      stop("Expected an unused staging path.")
    }
    info <- if (streamable_workbook(sheets)) prepare_workbook(sheets)
    if (!is.null(info)) {
      written <- runtime$emit_xlsx(sheets, info$parts, info$ids, info$n, info$values, info$texts, path, threads)
      if (written) {
        if (file.size(path) >= 2^32 - 1) {
          stop("Workbook requires ZIP64")
        }
        return(invisible(TRUE))
      }
      if (unlink(path) != 0L) stop("Could not remove an incomplete staged workbook.")
    }
    writexl::write_xlsx(sheets, path)
    invisible(FALSE)
  }
}
