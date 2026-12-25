pubchem_path <- function() {
  getOption("concert.pubchem_path", file.path(tools::R_user_dir("concert", "cache"), "pubchem.duckdb"))
}

#' Build the local PubChem filtered synonym database
#'
#' Downloads PubChem's filtered synonym file and verifies its published MD5
#' before building a DuckDB snapshot. An existing file is reused unless
#' refresh is requested. A failed build leaves the old snapshot in place.
#' @param path Database file. Defaults to the current user's CONCERT cache.
#' @param refresh Replace an existing snapshot after a successful build.
#' @param source Optional path to an already downloaded filtered gzip file.
#' @param md5 Expected checksum, required with a local source.
#' @return The database path, invisibly.
#' @export
install_pubchem_synonyms <- function(path = pubchem_path(), refresh = FALSE, source = NULL, md5 = NULL) {
  stopifnot(is.character(path), length(path) == 1L, nzchar(path))
  if (file.exists(path) && !refresh) {
    return(invisible(path))
  }
  if (is.null(source)) {
    url <- "https://ftp.ncbi.nlm.nih.gov/pubchem/Compound/Extras/CID-Synonym-filtered.gz"
    md5 <- httr2::request(paste0(url, ".md5")) |> httr2::req_perform() |> httr2::resp_body_string()
    md5 <- substr(md5, 1, 32)
    source <- tempfile(fileext = ".gz")
    on.exit(unlink(source), add = TRUE)
    httr2::request(url) |> httr2::req_timeout(1800) |> httr2::req_perform(path = source)
  }
  if (is.null(md5) || !identical(unname(tools::md5sum(source)), unname(tolower(md5)))) {
    stop("PubChem synonym checksum mismatch.")
  }
  fs::dir_create(dirname(path))
  tmp <- tempfile(tmpdir = dirname(path), fileext = ".duckdb")
  on.exit(unlink(c(tmp, paste0(tmp, ".wal"))), add = TRUE)
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = tmp)
  tryCatch(
    {
      DBI::dbExecute(con, "SET memory_limit='1GB'")
      DBI::dbExecute(con, "SET threads=4")
      DBI::dbExecute(con, "SET preserve_insertion_order=false")
      # Only the full name can establish a match. A compact key flags potential
      # punctuation variants for verification without a regex scan on each run.
      DBI::dbExecute(con, "CREATE MACRO loose(s) AS md5_number_lower(regexp_replace(s, '[^a-z0-9]', '', 'g'))")
      sql <- paste0(
        "CREATE TABLE synonyms AS SELECT cid, lower(trim(synonym)) AS name, loose(name) AS hint, starts_with(synonym, 'DTXSID') AS is_sid
      FROM read_csv(",
        DBI::dbQuoteString(con, normalizePath(source)),
        ",
        columns={'cid':'INTEGER','synonym':'VARCHAR'}, delim='\\t',quote='',escape='',header=false,
        auto_detect=false,compression='gzip',nullstr='')"
      )
      n <- DBI::dbExecute(con, sql)
      if (!n) {
        stop("Empty PubChem snapshot.")
      }
      DBI::dbExecute(
        con,
        "CREATE TABLE links AS SELECT DISTINCT cid, upper(name) AS synonym
      FROM synonyms WHERE is_sid AND regexp_full_match(name, 'dtxsid[0-9]+')"
      )
    },
    finally = DBI::dbDisconnect(con, shutdown = TRUE)
  )
  fs::file_move(tmp, path)
  invisible(path)
}

#' Check names against the local PubChem filtered synonym database
#'
#' @param query Chemical names.
#' @inheritParams install_pubchem_synonyms
#' @return A data frame of query, cid and exact. Inexact rows indicate a
#'   possible punctuation variant for online verification and have no CID.
#'   Absent names have no rows.
#' @export
lookup_pubchem_synonyms <- function(query, path = pubchem_path()) {
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = path, read_only = TRUE)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  query <- unique(as.character(query))
  query <- query[!is.na(query) & nzchar(trimws(query))]
  duckdb::duckdb_register(con, "inputs", data.frame(query = query))
  DBI::dbGetQuery(
    con,
    "WITH keys AS (
    SELECT query, lower(trim(query)) AS target, loose(target) AS hint FROM inputs
  ) SELECT DISTINCT query, CASE WHEN name = target THEN cid END AS cid, name = target AS exact
    FROM synonyms JOIN keys USING (hint)
    WHERE name = target OR length(regexp_replace(target, '[^a-z0-9]', '', 'g')) >= 4"
  )
}

pubchem_snapshot <- function() {
  path <- pubchem_path()
  if (!is.character(path) || !file.exists(path)) {
    return(NULL)
  }
  info <- file.info(path)
  list(
    path = path,
    size = info$size,
    modified = as.numeric(info$mtime),
    endpoint = ComptoxR::pubchem_server(url_only = TRUE)
  )
}

pubchem_local_search <- function(queries) {
  if (!length(queries) || is.null(pubchem_snapshot())) {
    return(NULL)
  }
  tryCatch(
    {
      hits <- lookup_pubchem_synonyms(queries)
      exact <- hits[hits$exact, , drop = FALSE]
      ids <- split(as.character(exact$cid), exact$query)
      unique_ids <- ids[lengths(ids) == 1L]
      verify <- setdiff(hits$query, names(unique_ids))
      message(sprintf("[pubchem] %d local matches, %d names to verify", length(unique_ids), length(verify)))
      list(answers = unique_ids, verify = verify)
    },
    error = function(e) {
      message("[pubchem] Local search unavailable, continuing online: ", conditionMessage(e))
      NULL
    }
  )
}

pubchem_local_links <- function(ids) {
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = pubchem_path(), read_only = TRUE)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  duckdb::duckdb_register(con, "wanted", data.frame(cid = as.integer(ids)))
  DBI::dbGetQuery(con, "SELECT cid, synonym FROM links JOIN wanted USING (cid) ORDER BY cid, synonym")
}
