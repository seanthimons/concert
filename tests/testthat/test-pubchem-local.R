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

test_that("stage_curate batches unresolved names and verifies ambiguous or omitted rows as forms", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.pubchem_path = pubchem_fixture(dir), concert.chemical_cache = dir)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(...) tibble::tibble(),
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    pubchem_search = function(...) stop("unexpected name lookup"),
    pubchem_synonyms = function(...) stop("unexpected synonyms"),
    .package = "ComptoxR"
  )
  terms <- c("First", "Unknown & other", "Ambiguous", "Omitted", paste0("Missing", seq_len(100)))
  df <- tibble::tibble(term = terms)
  state <- list(cleaning_result = list(cleaned_data = df), clean_data = df, merged_chemical_tags = list(term = "Name"))
  forms <- body <- character()
  mock <- function(req) {
    reply <- function(s) httr2::response(200, body = charToRaw(s), headers = list("Content-Type" = "application/json"))
    if (endsWith(req$url, "pug.cgi")) {
      body <<- c(body, rawToChar(req$body$data))
      return(reply(
        "<PCT-Data><PCT-Download-URL_url>ftp://pubchem.ncbi.nlm.nih.gov/rest/download/.fetch/test</PCT-Download-URL_url></PCT-Data>"
      ))
    }
    if (endsWith(req$url, ".fetch/test")) {
      if (!any(grepl(">water<", body, fixed = TRUE))) {
        return(reply("Result set is empty."))
      }
      return(reply(paste(
        c("water\t962", paste0(rev(terms[-(1:4)]), "\t"), "Ambiguous\t1", "Ambiguous\t2", "Unknown & other\t1"),
        collapse = "\n"
      )))
    }
    forms <<- c(forms, req$body$data$name)
    reply('{"IdentifierList":{"CID":[1]}}')
  }
  run <- function() httr2::with_mocked_responses(mock, stage_curate(state, pubchem = TRUE)$resolution_state)
  out <- run()
  expect_length(body, 1L)
  expect_false(any(grepl("First", body)))
  expect_true(any(grepl("Unknown &amp; other", body)))
  expect_setequal(forms, c("Omitted", "Ambiguous"))
  expect_identical(out$pubchem_dtxsid_candidates[1:4], rep("1:DTXSID123", 4))
  expect_true(all(out$pubchem_lookup_status[-(1:4)] == "no_hit"))
  expect_identical(run()$pubchem_lookup_status, out$pubchem_lookup_status)
  expect_length(body, 1L)
})
