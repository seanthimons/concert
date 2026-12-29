# Keep pubchem <- TRUE in the decisions file to add evidence after the early review.
review_first <- function(decisions_path) {
  concert::curate_iterate(decisions_path, defer_pubchem = TRUE)
}
