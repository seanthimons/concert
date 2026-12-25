# Keep each CID attached to its own synonyms even when several names share it.
pubchem_links <- function(by_name, synonyms_fn) {
  ids <- unique(unlist(by_name, use.names = FALSE))
  failed <- character()
  batches <- split(ids %||% character(), ceiling(seq_along(ids) / 100L))
  pairs <- lapply(batches, function(batch) {
    syns <- pubchem_response(synonyms_fn(as.integer(batch), tidy = TRUE))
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
    if (any(keep)) data.frame(cid = cid[keep], pair = paste0(cid[keep], ":", synonym[keep]))
  })
  pairs <- unique(dplyr::bind_rows(data.frame(cid = character(), pair = character()), dplyr::bind_rows(pairs)))
  indices <- split(seq_len(nrow(pairs)), pairs$cid)
  links <- lapply(by_name, function(ids) {
    rows <- unlist(indices[ids], use.names = FALSE)
    pairs$pair[if (length(rows)) sort.int(rows) else integer()]
  })
  errors <- names(by_name)[vapply(by_name, function(ids) any(ids %in% failed), logical(1))]
  list(links = links, errors = errors)
}
