# The session experiment uses the installed release, never load_all().
# The only substituted operations are external requests.
session_vocabulary <- function(n = 1000L) {
  id <- seq_len(n)
  base <- 10000L + id
  checksum <- Reduce("+", lapply(0:4, function(i) (base %/% 10^i %% 10L) * (i + 3L))) %% 10L
  data.frame(
    chemical = sprintf("Analyte %04d", id),
    casrn = sprintf("%d-00-%d", base, checksum),
    dtxsid = paste0("DTXSID90", sprintf("%06d", id))
  )
}

write_session_input <- function(path, rows, append = 0L) {
  vocab <- session_vocabulary(1000L + append)
  id <- c(rep_len(seq_len(1000L), rows), 1000L + seq_len(append))
  cas <- id + as.integer(id %% 20L == 0L) * -1L
  data <- data.frame(
    source_key = sprintf("%08d", seq_along(id)),
    chemical = vocab$chemical[id],
    casrn = vocab$casrn[cas],
    result = sprintf("%d.%02d", id %% 8L, id %% 100L),
    unit = "mg/L"
  )
  readr::write_csv(data, path)
}

# Echo a fixed answer for each query, independent of batching and request order.
with_session_responses <- function(root, code) {
  if (exists("launch_curation_worker", envir = asNamespace("concert"), inherits = FALSE)) {
    source("tests/testthat/helper-curation-worker.R", local = TRUE)
    local_inline_curation()
  }
  vocab <- session_vocabulary(1100L)
  withr::local_envvar(c(ctx_api_key = "synthetic", batch_limit = "200"))
  withr::local_options(list(
    concert.chemical_cache = file.path(root, "lookup"),
    concert.cichem_path = FALSE,
    concert.pubchem_path = FALSE,
    concert.dsstox_install = FALSE,
    ComptoxR.ctx_burl = "https://example.org/ctx-api/"
  ))
  lookups <- 0L
  search <- function(query) {
    lookups <<- lookups + length(query)
    key <- match(tolower(query), tolower(vocab$chemical))
    missing <- is.na(key)
    key[missing] <- match(query[missing], vocab$casrn)
    stopifnot(!anyNA(key))
    tibble::tibble(
      searchValue = query,
      dtxsid = vocab$dtxsid[key],
      preferredName = vocab$chemical[key],
      searchName = "Approved Name",
      rank = 9L
    )
  }
  details <- function(query, ...) {
    lookups <<- lookups + length(query)
    key <- match(query, vocab$dtxsid)
    stopifnot(!anyNA(key))
    tibble::tibble(
      dtxsid = query,
      preferredName = vocab$chemical[key],
      casrn = vocab$casrn[key],
      molecularWeight = 100,
      rank = 9L,
      isMarkush = FALSE
    )
  }
  testthat::local_mocked_bindings(
    ct_chemical_search_equal_bulk = search,
    ct_chemical_detail_search_by_dtxsid_bulk = details,
    ct_chemical_synonym_search_by_dtxsid_bulk = function(dtxsid) {
      lookups <<- lookups + length(dtxsid)
      tibble::tibble(dtxsid = dtxsid)
    },
    .package = "ComptoxR"
  )
  response <- function(req) {
    stopifnot(identical(req$url, "https://example.org/ctx-api/chemical/search/equal/"))
    query <- strsplit(rawToChar(req$body$data), "\n", fixed = TRUE)[[1]]
    httr2::response(
      200L,
      headers = list("Content-Type" = "application/json"),
      body = charToRaw(jsonlite::toJSON(search(query)))
    )
  }
  result <- httr2::with_mocked_responses(response, force(code))
  result$lookups <- lookups
  result
}

session_result <- function(df, audit, toxval) {
  stopifnot(nrow(df) > 0L, NROW(toxval) == nrow(df), !anyDuplicated(df$source_key))
  list(
    rows = nrow(df),
    first_key = df$source_key[1],
    conflicts = sum(df$dtxsid_chemical != df$dtxsid_casrn, na.rm = TRUE),
    identity = digest::digest(
      df[c("source_key", "dtxsid_chemical", "dtxsid_casrn", "consensus_dtxsid", "consensus_status")],
      "sha256"
    ),
    audit = digest::digest(audit, "sha256"),
    toxval = digest::digest(toxval, "sha256")
  )
}

session_headless <- function(path, root, measure, project = NULL) {
  tags <- list(chemical = "Name", casrn = "CASRN", result = "Result", unit = "Unit")
  state <- measure("upload", concert::stage_ingest(path, tags))
  state <- measure("clean", concert::stage_clean(state))
  state <- measure(
    "curate",
    concert::stage_curate(state, postprocess_candidates = TRUE, cache_dir = file.path(root, "checkpoints"))
  )
  state <- measure("review", if (is.null(project)) concert::stage_review(state) else project$review(state))
  stopifnot(!NROW(state$search_failures), !length(state$enrichment_failed))
  state <- measure(
    "harmonize",
    if (is.null(project)) concert::stage_harmonize(state, harmonize = TRUE) else project$harmonize(state)
  )
  measure("export", concert::stage_export(state, file.path(root, "session.xlsx")))
  session_result(state$resolution_state, state$cleaning_result$audit_trail, state$toxval_output)
}

run_session <- function(mode, path, root, measure = function(stage, expr) force(expr), project = NULL) {
  with_session_responses(
    root,
    switch(
      mode,
      shiny = session_shiny(path, root, measure, project),
      headless = session_headless(path, root, measure, project),
      stop("Unknown session")
    )
  )
}

session_shiny <- function(path, root, measure, project = NULL) {
  app <- new.env(parent = globalenv())
  sys.source(system.file("app", "app.R", package = "concert", mustWork = TRUE), envir = app)
  result <- NULL
  shiny::testServer(app$server, {
    session$setInputs(
      `upload-detection_mode` = "auto",
      `upload-preview_rows` = 10L,
      `results-toxval_format` = "parquet"
    )
    measure("upload", {
      session$setInputs(
        `upload-file_upload` = data.frame(
          name = basename(path),
          size = file.size(path),
          type = "text/csv",
          datapath = path
        )
      )
      stopifnot(NROW(data_store$clean) > 0L)
    })
    measure("tag", {
      session$setInputs(`upload-selected_columns` = names(data_store$clean))
      session$setInputs(
        `tags-tag_chemical` = "Name",
        `tags-tag_casrn` = "CASRN",
        `tags-tag_result` = "Result",
        `tags-tag_unit` = "Unit",
        `tags-tag_source_key` = "",
        `tags-apply_tags` = 1L
      )
      stopifnot(length(data_store$column_tags) >= 2L)
    })
    measure("preflight", session$setInputs(`cleaning-run_pipeline` = 1L))
    measure("clean", {
      # Run all chemical steps here. Run harmonization once after review.
      session$setInputs(
        `cleaning-step_unicode` = TRUE,
        `cleaning-step_whitespace` = TRUE,
        `cleaning-step_cas` = TRUE,
        `cleaning-step_names` = TRUE,
        `cleaning-step_synonyms` = TRUE,
        `cleaning-step_isotopes` = TRUE,
        `cleaning-step_multi` = TRUE,
        `cleaning-step_chiral` = TRUE,
        `cleaning-run_checked` = 1L
      )
      stopifnot(NROW(data_store$cleaned_data) > 0L)
    })
    measure("curate", {
      session$setInputs(`curation-run_curation` = 1L)
      stopifnot(identical(data_store$curation_status, "completed"), !length(data_store$enrichment_failed))
    })
    page <- measure("review", {
      payload <- output[["results-curation_table"]]
      attrs <- jsonlite::fromJSON(payload, simplifyVector = FALSE)$x$tag$attribs
      # The server sends representative rows for identical candidate groups.
      stopifnot(
        attrs$serverRowCount == length(data_store$display_row_map),
        attrs$serverRowCount == length(unique(data_store$resolution_state$chemical))
      )
      length(attrs$data$chemical)
    })
    measure("harmonize", {
      session$setInputs(`harmonize-run_harmonization` = 1L)
      stopifnot(NROW(data_store$toxval_output) > 0L)
    })
    measure("export", {
      book <- output[["results-download_curated"]]
      parquet <- output[["results-download_toxval"]]
      stopifnot(
        file.copy(book, file.path(root, "session.xlsx"), overwrite = TRUE),
        file.copy(parquet, file.path(root, "session_toxval.parquet"), overwrite = TRUE)
      )
    })
    if (!is.null(project)) {
      stopifnot(identical(data_store$project_view, project$view()))
    }
    result <<- c(
      session_result(data_store$resolution_state, data_store$cleaning_audit, data_store$toxval_output),
      list(groups = length(data_store$display_row_map), page = page, payload_bytes = nchar(payload, type = "bytes"))
    )
  })
  result
}
