# All connections belong to one process. Only a private build may be writable.
analytical_db <- function(path = ":memory:", read_only = FALSE) {
  DBI::dbConnect(duckdb::duckdb(
    dbdir = path,
    read_only = read_only,
    shared_home = FALSE,
    config = list(threads = "1", memory_limit = "1GB")
  ))
}

sql_name <- function(con, x) as.character(DBI::dbQuoteIdentifier(con, x))
sql_string <- function(con, x) as.character(DBI::dbQuoteString(con, x))
