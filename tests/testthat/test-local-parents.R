test_that("curate_iterate links a unique active CICHEM parent while preserving the reviewed salt", {
  dir <- withr::local_tempdir()
  path <- file.path(dir, "cichem.duckdb")
  db <- DBI::dbConnect(duckdb::duckdb(), dbdir = path)
  DBI::dbExecute(db, "CREATE SCHEMA cichem_views")
  DBI::dbExecute(
    db,
    "CREATE TABLE cichem_views.mv_chemical_compounds AS
    SELECT 1 chemical_id, 'CICHEM000000001' cichem_id, 'Acetic acid' primary_name, 'CC(O)=O' smiles,
      NULL::VARCHAR systematic_name, NULL::VARCHAR inchikey, NULL::VARCHAR cicomp_id"
  )
  DBI::dbExecute(
    db,
    "CREATE TABLE cichem_views.mv_chemical_identifiers AS
    SELECT * FROM (VALUES (1,'dtxsid','DTXSID1',TRUE),(1,'cas_rn','64-19-7',TRUE),(1,'dtxsid','DTXSID2',FALSE))
    AS t(chemical_id, type_name, value, active)"
  )
  DBI::dbDisconnect(db, shutdown = TRUE)
  withr::local_options(concert.cichem_path = path, concert.chemical_cache = file.path(dir, "shared"))
  remote <- character()
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = "DTXSID123", preferredName = query, rank = 9L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(ids, ...) {
      tibble::tibble(
        dtxsid = ids,
        preferredName = "Sodium acetate",
        smiles = "[Na+].CC([O-])=O",
        qsarReadySmiles = "CC(O)=O",
        msReadySmiles = "CC(O)=O"
      )
    },
    ct_chemical_synonym_search_by_dtxsid_bulk = function(ids) tibble::tibble(dtxsid = ids),
    chemi_resolver_lookup_bulk = function(ids, ...) {
      remote <<- c(remote, ids)
      lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED"))
    },
    dss_connect = function(...) stop("no local DSSTox"),
    .package = "ComptoxR"
  )
  input <- file.path(dir, "input.csv")
  readr::write_csv(tibble::tibble(chemical = "Sodium acetate", result = 5, unit = "mg/L"), input)
  decisions <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(input)),
      'tag_map <- list(chemical = "Name")',
      "header_row <- 1L",
      "desalt <- TRUE"
    ),
    decisions
  )
  curate_iterate(decisions, verbose = FALSE)
  out <- utils::read.csv(file.path(dir, "identity_review.csv"), colClasses = "character")
  expect_identical(out$consensus_dtxsid, "DTXSID123")
  expect_identical(out$parent_status_qsar_ready, "parent")
  expect_identical(out$parent_dtxsid_ms_ready, "DTXSID1")
  expect_identical(out$parent_name_ms_ready, "Acetic acid")
  expect_identical(out$parent_casrn_qsar_ready, "64-19-7")
  expect_length(remote, 0)

  # A different project without candidate postprocessing can still reuse
  # the shared structures, even if DSSTox and Chemi are unavailable.
  again <- curate_headless(
    input,
    NULL,
    list(chemical = "Name"),
    header_row = 1L,
    write_files = FALSE,
    verbose = FALSE,
    desalt = TRUE
  )
  expect_identical(again$data$parent_dtxsid_qsar_ready, "DTXSID1")
  expect_length(remote, 0)
})

test_that("headless review uses rebuilt DSSTox properties and sends only ambiguous or unsafe forms to Chemi", {
  dir <- withr::local_tempdir()
  db <- DBI::dbConnect(duckdb::duckdb())
  on.exit(DBI::dbDisconnect(db, shutdown = TRUE))
  DBI::dbExecute(
    db,
    "CREATE TABLE dsstox AS SELECT * FROM (VALUES
    ('DTXSID11','SMILES','[Na+].CC([O-])=O'),
    ('DTXSID12','SMILES','[Na+].CC([O-])=O.CCO'),
    ('DTXSID13','SMILES','[Na+].[13CH3]C([O-])=O'),
    ('DTXSID14','SMILES','[Na+].C[C@H](O)C([O-])=O'),
    ('DTXSID15','SMILES','[Na+].[Na+].O=C1CN2CC(=O)O[Cu--]3(O1)OC(=O)CN(CC(=O)O3)CC2'),
    ('DTXSID21','SMILES','CC(O)=O'),
    ('DTXSID21','PREFERRED_NAME','Acetic acid'),
    ('DTXSID21','CASRN','64-19-7'),
    ('DTXSID22','SMILES','CC(=O)O'),
    ('DTXSID23','SMILES','CC(=O)O')
    ) t(DTXSID, parent_col, \"values\")"
  )
  DBI::dbExecute(
    db,
    "CREATE TABLE dsstox_properties AS SELECT DTXSID,
    'CC(O)=O' QSAR_READY_SMILES, 'CC(=O)O' MS_READY_SMILES FROM dsstox WHERE DTXSID LIKE 'DTXSID1%'"
  )
  originals <- DBI::dbGetQuery(db, "SELECT DTXSID, d.values AS smiles FROM dsstox d WHERE parent_col = 'SMILES'")
  remote <- workflows <- character()
  names <- paste("Compound", letters[1:5])
  local_mocked_bindings(
    dss_connect = function(...) db,
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(
        searchValue = query,
        dtxsid = paste0("DTXSID1", match(query, names)),
        preferredName = query,
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) {
      remote <<- c(remote, ids)
      lapply(ids, function(id) {
        list(
          query = id,
          result = "FOUND",
          chemical = list(sid = id, smiles = originals$smiles[match(id, originals$DTXSID)])
        )
      })
    },
    chemi_stdizer = function(workflow, ...) {
      workflows <<- c(workflows, workflow)
      list(list(sid = "DTXSID99", name = "From Chemi"))
    },
    .package = "ComptoxR"
  )
  input <- file.path(dir, "input.csv")
  readr::write_csv(tibble::tibble(chemical = names, result = 1:5, unit = "mg/L"), input)
  run <- function() {
    curate_headless(
      input,
      NULL,
      list(chemical = "Name"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE,
      desalt = TRUE
    )$data
  }
  out <- run()
  expect_identical(out$consensus_dtxsid, paste0("DTXSID1", 1:5))
  expect_identical(out$parent_dtxsid_qsar_ready, c("DTXSID21", rep("DTXSID99", 4)))
  expect_identical(out$parent_dtxsid_ms_ready, rep("DTXSID99", 5))
  expect_identical(out$parent_casrn_qsar_ready[1], "64-19-7")
  expect_equal(sum(workflows == "qsar-ready"), 4)
  expect_equal(sum(workflows == "ms-ready"), 5)
  expect_length(remote, 5)
  # The two transformations can have independent coverage and ambiguity.
  DBI::dbExecute(db, "INSERT INTO dsstox_properties VALUES ('DTXSID11','CC(O)=O','different')")
  expect_identical(run()$parent_dtxsid_qsar_ready[1], "DTXSID21")
  DBI::dbExecute(db, "ALTER TABLE dsstox_properties DROP COLUMN MS_READY_SMILES")
  partial <- run()
  expect_identical(partial$parent_dtxsid_qsar_ready[1], "DTXSID21")
  expect_identical(partial$parent_dtxsid_ms_ready[1], "DTXSID99")
  DBI::dbExecute(db, "DROP TABLE dsstox_properties")
  expect_identical(run()$parent_dtxsid_qsar_ready, rep("DTXSID99", 5))
  # Some builds store standardized forms in the long lookup table.
  DBI::dbExecute(
    db,
    "INSERT INTO dsstox VALUES
    ('DTXSID11','QSAR_READY_SMILES','CC(O)=O'),
    ('DTXSID11','MS_READY_SMILES','CC(O)=O'),
    ('DTXSID11','MS_READY_SMILES','CC(=O)O')"
  )
  long <- run()
  expect_identical(long$parent_dtxsid_qsar_ready[1], "DTXSID21")
  expect_identical(long$parent_dtxsid_ms_ready[1], "DTXSID99")
  DBI::dbExecute(db, "INSERT INTO dsstox VALUES ('DTXSID21','CASRN','conflicting label')")
  expect_identical(run()$parent_dtxsid_qsar_ready[1], "DTXSID99")
})

test_that("headless review shares transformations but classifies each original salt separately", {
  dir <- withr::local_tempdir()
  input <- file.path(dir, "inputs.csv")
  terms <- paste("Compound", letters[1:6])
  readr::write_csv(tibble::tibble(chemical = terms, result = seq_along(terms)), input)
  ids <- paste0("DTXSID", 1:6)
  asked <- character()
  local_mocked_bindings(
    dss_connect = function(...) NULL,
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = ids[match(query, terms)], preferredName = query, rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) {
      smiles <- c("Cl.CCN", "Cl.CCN", "CCO", "C*.CC1=CC=CC=C1 |m:1:4.5.6|", NA_character_)
      lapply(rev(seq_along(smiles)), function(i) {
        list(result = "FOUND", chemical = list(sid = paste0("DTXSID", i), name = terms[i], smiles = smiles[i]))
      })
    },
    chemi_stdizer = function(workflow, smiles) {
      asked <<- c(asked, workflow)
      list(list(sid = "DTXSID1", name = "Standardized", smiles = "CCN"))
    },
    .package = "ComptoxR"
  )
  expect_warning(
    result <- curate_headless(
      input,
      NULL,
      list(chemical = "Name"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE,
      desalt = TRUE
    ),
    "failed for 1 rows"
  )
  df <- result$data
  expect_identical(df$consensus_dtxsid, ids)
  expect_identical(df$parent_status_qsar_ready, c("self", "parent", "self", "markush", "no_structure", "error"))
  expect_identical(df$parent_status_ms_ready, df$parent_status_qsar_ready)
  expect_identical(df$parent_name_ms_ready[1:3], c(terms[1], "Standardized", terms[3]))
  expect_identical(sort(asked), c("ms-ready", "qsar-ready"))
})

test_that("headless review keeps out-of-order Chemi GETs independent and retries only unanswered workflows", {
  dir <- withr::local_tempdir()
  withr::local_options(concert.chemical_cache = dir, ComptoxR.chemi_burl = "https://example.org/api")
  input <- file.path(dir, "inputs.csv")
  terms <- paste("Compound", letters[1:10])
  readr::write_csv(tibble::tibble(chemical = terms, result = seq_along(terms)), input)
  ids <- paste0("DTXSID", 1:10)
  smiles <- paste0("[Na+].", strrep("C", 1:10), "[O-]")
  retried <- character()
  local_mocked_bindings(
    dss_connect = function(...) NULL,
    ct_chemical_search_equal_bulk = function(query) {
      tibble::tibble(searchValue = query, dtxsid = ids[match(query, terms)], preferredName = query, rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) {
      lapply(ids, function(id) {
        list(result = "FOUND", chemical = list(sid = id, smiles = smiles[match(id, paste0("DTXSID", 1:10))]))
      })
    },
    chemi_stdizer = function(workflow, smiles) {
      retried <<- c(retried, paste(workflow, smiles))
      list(list(sid = "DTXSID777", smiles = "CO"))
    },
    .package = "ComptoxR"
  )
  queue <- list()
  local_mocked_bindings(
    multi_add = function(handle, done, fail, pool) {
      req <- curl::handle_data(handle)
      stopifnot(req$method == "GET", startsWith(req$url, "https://example.org/api/stdizer?"))
      query <- httr2::url_parse(req$url)$query
      i <- match(utils::URLdecode(query$smiles), smiles)
      stopifnot(!is.na(i))
      body <- sprintf('[{"sid":"DTXSID%d","smiles":"CO"}]', 100 + i)
      if (query$workflow == "ms-ready" && i == 1L) {
        body <- "{}"
      }
      if (i == 2L) {
        body <- "[]"
      }
      force(done)
      queue[[length(queue) + 1L]] <<- function() done(list(status_code = 200L, content = charToRaw(body)))
    },
    multi_run = function(pool) {
      lapply(rev(queue), function(cb) cb())
      queue <<- list()
    },
    .package = "curl"
  )
  run <- function() {
    curate_headless(
      input,
      NULL,
      list(chemical = "Name"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE,
      desalt = TRUE
    )$data
  }
  expect_warning(first <- run(), "failed for 1 rows")
  expect_identical(first$parent_dtxsid_qsar_ready, c("DTXSID101", NA_character_, paste0("DTXSID", 103:110)))
  expect_identical(first$parent_status_ms_ready, c("error", "no_parent", rep("parent", 8)))
  expect_identical(run()$parent_dtxsid_ms_ready[1], "DTXSID777")
  expect_identical(retried, paste("ms-ready", smiles[1]))
})
