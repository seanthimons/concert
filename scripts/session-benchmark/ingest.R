source("scripts/session-benchmark/session.R")
source("scripts/benchmark_ingestion.R")
source("inst/scripts/curation_snapshots.R", local = TRUE)

ingestion_edges <- function(root) {
  table <- data.frame(
    source_key = sprintf("%08d", 1:10),
    chemical = rep(c("Café", "Acetone", "A, B", 'Quoted "A"', "Lead"), 2),
    casrn = rep(c("67-64-1", "71-43-2"), 5),
    result = rep(c("0.10", "NA"), 5)
  )
  delimited <- function(file, sep, encoding = "UTF-8") {
    path <- file.path(root, paste0(file, ".csv"))
    utils::write.table(table, path, sep = sep, fileEncoding = encoding, row.names = FALSE, qmethod = "double")
    path
  }
  paths <- c(
    comma = delimited("comma", ","),
    semicolon = delimited("semi", ";"),
    tab = delimited("tab", "\t"),
    pipe = delimited("pipe", "|"),
    windows = delimited("windows", ";", "windows-1252"),
    title = write_ingestion_csv(table, file.path(root, "title.csv")),
    preamble = file.path(root, "preamble.csv"),
    bom = file.path(root, "bom.csv"),
    spaced = file.path(root, "spaced.csv"),
    short = file.path(root, "short.csv"),
    dates = file.path(root, "dates.xlsx")
  )
  lines <- readLines(paths[["comma"]])
  writeLines(c("Report X", "Generated 2026", "", lines), paths[["preamble"]])
  writeBin(c(as.raw(c(239L, 187L, 191L)), charToRaw(paste(lines, collapse = "\n"))), paths[["bom"]])
  writeLines(c(lines, "00000011, Lead ,  50-00-0 ,0.30"), paths[["spaced"]])
  writeLines(c(lines, "00000011,Truncated"), paths[["short"]], sep = "\n")
  table$collection_date <- as.Date("2020-02-01") + seq_len(nrow(table))
  writexl::write_xlsx(table, paths[["dates"]])
  paths
}

compare_readers <- function(con, path) {
  ext <- tools::file_ext(path)
  excel <- ext == "xlsx"
  read <- if (excel) "read_xlsx" else "read_csv_auto"
  text <- if (excel) "stop_at_empty=false" else "nullstr=['','NA'], null_padding=true"
  auto <- paste0("SELECT * FROM ", read, "(", sql_string(con, normalizePath(path)))
  explicit <- paste0(auto, ", header=false, all_varchar=true, ", text, ")")
  readers <- list(
    release = function() concert::safely_read_file(path, ext),
    rio = function() rio::import(path),
    text = if (excel) {
      function() readxl::read_excel(path, col_names = FALSE, col_types = "text", .name_repair = "minimal")
    } else {
      function() rio::import(path, header = FALSE, colClasses = "character")
    },
    duckdb_auto = function() DBI::dbGetQuery(con, paste0(auto, ")")),
    duckdb_text = function() DBI::dbGetQuery(con, explicit),
    duckdb_handle = function() DBI::dbExecute(con, paste("CREATE OR REPLACE TEMP TABLE incoming AS", explicit))
  )
  reference <- NULL
  results <- vector("list", length(readers))
  for (i in seq_along(readers)) {
    reader <- names(readers)[i]
    start <- proc.time()
    ans <- tryCatch(suppressWarnings(readers[[i]]()), error = identity)
    cost <- proc.time() - start
    if (reader == "duckdb_handle" && !inherits(ans, "error")) {
      # The timed operation stops at storage. Verify every cell separately.
      ans <- DBI::dbGetQuery(con, "SELECT * FROM incoming ORDER BY rowid")
      DBI::dbExecute(con, "DROP TABLE incoming")
    }
    valid <- is.data.frame(ans)
    if (i == 1L) {
      if (!valid) {
        stop(ans)
      }
      reference <- ans
    }
    header <- NA_integer_
    if (valid) {
      names(ans) <- paste0("V", seq_along(ans))
      header <- tryCatch(concert::detect_data_start(ans)$header_row, error = function(e) NA_integer_)
    }
    results[[i]] <- data.frame(
      file = basename(path),
      reader = if (reader == "text") {
        if (excel) "readxl_text" else "rio_text"
      } else {
        reader
      },
      elapsed = cost[["elapsed"]],
      cpu = sum(cost[1:2]),
      bytes = file.size(path),
      records = if (valid) nrow(ans) else NA_integer_,
      cols = if (valid) ncol(ans) else NA_integer_,
      header,
      all_text = valid && all(vapply(ans, is.character, logical(1))),
      leading_zero = valid && any(ans[[1]] == "00000001", na.rm = TRUE),
      exact = valid && identical(dim(reference), dim(ans)) && all(mapply(identical, reference, ans)),
      error = !valid
    )
    rm(ans)
  }
  do.call(rbind, results)
}

benchmark_readers <- function(root, excel, rows = c(100000L, 1000000L), repeats = 3L) {
  stopifnot(dir.create(root, recursive = TRUE, mode = "0700"))
  con <- analytical_db()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  # Explicit, signed DuckDB extension for the benchmark machine. Never auto-install.
  DBI::dbExecute(con, paste("LOAD", sql_string(con, normalizePath(excel, mustWork = TRUE))))
  paths <- ingestion_edges(root)
  edge <- do.call(rbind, lapply(paths, function(x) compare_readers(con, x)))
  utils::write.csv(edge, file.path(root, "edges.csv"), row.names = FALSE)
  for (n in rows) {
    csv <- file.path(root, paste0(n, ".csv"))
    xlsx <- file.path(root, paste0(n, ".xlsx"))
    write_session_input(csv, n)
    writexl::write_xlsx(concert::safely_read_file(csv, "csv"), xlsx, col_names = FALSE)
    measurements <- lapply(seq_len(repeats), function(rep) {
      rbind(compare_readers(con, csv), compare_readers(con, xlsx))
    })
    utils::write.csv(do.call(rbind, measurements), file.path(root, paste0(n, "-reads.csv")), row.names = FALSE)
  }
  invisible(edge)
}
