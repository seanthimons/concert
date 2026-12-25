# Only fold ordinary ASCII names. In particular CTX interprets exactly 14
# uppercase letters as an InChIKey skeleton before looking for an exact name.
ctx_exact_names <- function(query) {
  protected <- grepl("[^ -~]|^[A-Za-z]{14}$|^[0-9-]+$|^[A-Za-z]{14}-[A-Za-z]{10}-[A-Za-z]$|^[[:alnum:]]{1,3}$", query)
  keys <- query
  keys[!protected] <- chartr("abcdefghijklmnopqrstuvwxyz", "ABCDEFGHIJKLMNOPQRSTUVWXYZ", query[!protected])
  first <- match(keys, keys)
  requested <- query[!duplicated(keys)]
  raw <- ComptoxR::ct_chemical_search_equal_bulk(requested)
  if (length(requested) == length(query) || !NROW(raw)) {
    return(raw)
  }
  echo <- grep("^search.?value$", names(raw), ignore.case = TRUE, value = TRUE)[1]
  if (is.na(echo)) {
    return(raw)
  }
  # Expand before caching so every caller sees its own spelling and order.
  copies <- tibble::tibble(.representative = query[first], .original = query)
  expanded <- dplyr::inner_join(copies, raw, by = c(.representative = echo), relationship = "many-to-many")
  expanded[[echo]] <- expanded$.original
  expanded[names(raw)]
}
