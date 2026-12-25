pubchem_fixture <- function(dir) {
  source <- file.path(dir, "filtered.gz")
  con <- gzfile(source, "wt")
  writeLines(c("1\tFirst", "1\tDTXSID123", "2\tSecond", "2\tAlias", "3\tAlias", "3\t(Example)", "4\tNA"), con)
  close(con)
  path <- file.path(dir, "pubchem.duckdb")
  install_pubchem_synonyms(path, source = source, md5 = unname(tools::md5sum(source)))
}
test_that("a checked snapshot keeps ambiguous names and distinguishes punctuation from exact evidence", {
  path <- pubchem_fixture(withr::local_tempdir())
  hits <- lookup_pubchem_synonyms(c("first", "Alias", "Example", "absent", "NA"), path)
  expect_identical(hits$cid[hits$query == "first"], 1L)
  expect_setequal(hits$cid[hits$query == "Alias"], c(2L, 3L))
  expect_identical(hits$exact[hits$query == "Example"], FALSE)
  expect_false("absent" %in% hits$query)
  expect_identical(hits$cid[hits$query == "NA"], 4L)
  expect_error(
    install_pubchem_synonyms(path, refresh = TRUE, source = file.path(dirname(path), "filtered.gz"), md5 = "bad"),
    "checksum"
  )
  expect_true(file.exists(path))
})

test_that("curate_iterate uses local evidence before the network and retries punctuation as a form", {
  dir <- withr::local_tempdir()
  path <- pubchem_fixture(dir)
  withr::local_options(concert.pubchem_path = path, concert.chemical_cache = file.path(dir, "shared"))
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(...) tibble::tibble(),
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_search = function(...) stop("Unexpected remote lookup"),
    pubchem_synonyms = function(...) stop("Unexpected remote synonyms"),
    .package = "ComptoxR"
  )
  input <- file.path(dir, "input.csv")
  writeLines(c("term,value", "First,1", "Example,2"), input)
  file <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(term="Name")',
      "header_row <- 1L",
      "pubchem <- TRUE"
    ),
    file
  )
  asked <- character()
  mock <- function(req) {
    asked <<- c(asked, req$body$data$name)
    httr2::response(
      200,
      headers = list("Content-Type" = "application/json"),
      body = charToRaw('{"IdentifierList":{"CID":[1]}}')
    )
  }
  result <- httr2::with_mocked_responses(mock, curate_iterate(file, defer_pubchem = TRUE))
  expect_equal(asked, "Example")
  expect_identical(result$pending$pubchem_dtxsid_candidates, rep("1:DTXSID123", 2))
})
