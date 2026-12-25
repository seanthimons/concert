# Identifier Exchange returns input/output pairs, unlike a flattened CID list.
pubchem_exchange <- function(queries) {
  # An all-miss job returns only "Result set is empty." Include a known
  # control so each unknown name gets its own row, even after local hits.
  names <- paste0(
    "<PCT-QueryUids_synonyms_E>",
    htmltools::htmlEscape(unique(c("water", queries))),
    "</PCT-QueryUids_synonyms_E>",
    collapse = ""
  )
  body <- paste0(
    "<PCT-InputData_query><PCT-Query><PCT-Query_type><PCT-QueryType><PCT-QueryType_id-exchange>",
    "<PCT-QueryIDExchange><PCT-QueryIDExchange_input><PCT-QueryUids><PCT-QueryUids_synonyms>",
    names,
    "</PCT-QueryUids_synonyms></PCT-QueryUids></PCT-QueryIDExchange_input>",
    '<PCT-QueryIDExchange_operation-type value="same"/><PCT-QueryIDExchange_output-type value="cid"/>',
    '<PCT-QueryIDExchange_output-method value="file-pair"/><PCT-QueryIDExchange_compression value="none"/>',
    "</PCT-QueryIDExchange></PCT-QueryType_id-exchange></PCT-QueryType></PCT-Query_type></PCT-Query></PCT-InputData_query>"
  )
  for (attempt in seq_len(13L)) {
    payload <- paste0("<PCT-Data><PCT-Data_input><PCT-InputData>", body, "</PCT-InputData></PCT-Data_input></PCT-Data>")
    reply <- httr2::request("https://pubchem.ncbi.nlm.nih.gov/pug/pug.cgi") |>
      httr2::req_body_raw(charToRaw(enc2utf8(payload)), type = "application/xml") |>
      httr2::req_timeout(30) |>
      httr2::req_perform() |>
      httr2::resp_body_raw() |>
      xml2::read_xml(options = "NONET")
    url <- xml2::xml_text(xml2::xml_find_first(reply, "//PCT-Download-URL_url"))
    if (!is.na(url)) {
      break
    }
    id <- xml2::xml_text(xml2::xml_find_first(reply, "//PCT-Waiting_reqid"))
    if (is.na(id) || attempt == 13L) {
      stop("PubChem job did not complete.")
    }
    Sys.sleep(5)
    body <- paste0(
      "<PCT-InputData_request><PCT-Request><PCT-Request_reqid>",
      htmltools::htmlEscape(id),
      '</PCT-Request_reqid><PCT-Request_type value="status"/></PCT-Request></PCT-InputData_request>'
    )
  }
  if (!grepl("^(https?|ftp)://pubchem[.]ncbi[.]nlm[.]nih[.]gov/rest/download/", url)) {
    stop("Unexpected PubChem download.")
  }
  response <- httr2::request(sub("^(http|ftp):", "https:", url)) |>
    httr2::req_options(followlocation = FALSE) |>
    httr2::req_timeout(30) |>
    httr2::req_perform() |>
    httr2::resp_body_string(encoding = "UTF-8")
  rows <- strsplit(response, "\r?\n")[[1]]
  if (!length(rows) || !all(grepl("^[^\t]+\t[^\t]*$", rows))) {
    stop("Invalid PubChem result.")
  }
  query <- sub("\t.*$", "", rows)
  cid <- sub("^[^\t]+\t", "", rows)
  if (!identical(cid[query == "water"], "962")) {
    stop("Missing PubChem control.")
  }
  # A blank field explicitly reports an exact miss. Missing, malformed or
  # ambiguous results still need individual verification.
  keep <- query %in%
    queries &
    !duplicated(query) &
    !duplicated(query, fromLast = TRUE) &
    (cid == "" | (grepl("^[1-9][0-9]*$", cid) & !is.na(suppressWarnings(as.integer(cid)))))
  stats::setNames(cid[keep], query[keep])
}

pubchem_online_batch <- function(todo, local) {
  pending <- setdiff(todo, c(names(local$answers), local$verify))
  eligible <- pending[!grepl("[[:cntrl:]]", pending)]
  if (
    length(eligible) < 20L ||
      !identical(ComptoxR::pubchem_server(url_only = TRUE), "https://pubchem.ncbi.nlm.nih.gov/rest/pug/")
  ) {
    return(NULL)
  }
  chunks <- split(eligible, ceiling(seq_along(eligible) / 10000L))
  results <- lapply(unname(chunks), function(group) {
    tryCatch(pubchem_exchange(group), error = function(e) {
      message("[pubchem] Identifier Exchange unavailable, retrying individual names")
      character()
    })
  })
  matched <- do.call(c, results)
  if (is.null(local)) {
    matched <- matched[nzchar(matched)]
  }
  message(sprintf(
    "[pubchem] %d bulk answers, %d individual checks",
    length(matched),
    length(pending) - length(matched) + length(local$verify)
  ))
  list(answers = matched, verify = setdiff(pending, names(matched)))
}
