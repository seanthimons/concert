# An empty response after a CID was found is not evidence of absent synonyms.
pubchem_remote_synonyms <- function(cid, tidy) {
  response <- ComptoxR::pubchem_synonyms(cid, tidy = tidy, cache = FALSE)
  if (!all(c("cid", "synonym") %in% names(response)) || !any(response$cid %in% cid)) {
    stop("PubChem omitted the requested CIDs.")
  }
  response
}

# Keep each CID attached to its own synonyms even when several names share it.
pubchem_links <- function(by_name, synonyms_fn, local = FALSE) {
  ids <- unique(unlist(by_name, use.names = FALSE))
  previous <- checkpoint_read("pubchem_synonyms", ids)
  ids <- setdiff(ids, previous$queried)
  saved <- if (local && length(ids)) tryCatch(pubchem_local_links(ids), error = function(e) NULL)
  ids <- setdiff(ids, as.character(saved$cid))
  failed <- character()
  batches <- split(ids %||% character(), ceiling(seq_along(ids) / checkpoint_batch_size(100L)))
  pairs <- lapply(batches, function(batch) {
    syns <- pubchem_response({
      require_online()
      synonyms_fn(as.integer(batch), tidy = TRUE)
    })
    if (inherits(syns, "error")) {
      failed <<- c(failed, batch)
      return(NULL)
    }
    cid <- as.character(syns[["cid"]])
    synonym <- as.character(syns[["synonym"]])
    if (length(batch) > 1L) {
      failed <<- c(failed, setdiff(batch, cid))
    }
    if (length(cid) != length(synonym)) {
      return(NULL)
    }
    keep <- cid %in% batch & grepl("^DTXSID[0-9]+$", synonym)
    pairs <- if (any(keep)) data.frame(cid = cid[keep], pair = paste0(cid[keep], ":", synonym[keep]))
    checkpoint_answers("pubchem_synonyms", intersect(batch, cid), if (NROW(pairs)) cbind(.query = pairs$cid, pairs))
    pairs
  })
  known <- data.frame(cid = character(), pair = character())
  if (NROW(saved)) {
    known <- data.frame(cid = as.character(saved$cid), pair = paste0(saved$cid, ":", saved$synonym))
  }
  if (NROW(previous$rows)) {
    known <- rbind(known, previous$rows[c("cid", "pair")])
  }
  pairs <- unique(dplyr::bind_rows(known, dplyr::bind_rows(pairs)))
  indices <- split(seq_len(nrow(pairs)), pairs$cid)
  links <- lapply(by_name, function(ids) {
    rows <- unlist(indices[ids], use.names = FALSE)
    pairs$pair[if (length(rows)) sort.int(rows) else integer()]
  })
  errors <- names(by_name)[vapply(by_name, function(ids) any(ids %in% failed), logical(1))]
  list(links = links, errors = errors)
}
