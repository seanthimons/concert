# Source this example and call review_first("output/loop/decisions.R").
# Use a trusted decisions file with pubchem <- TRUE. It runs twice.
review_first <- function(decisions_path) {
  dir <- dirname(decisions_path)
  early <- file.path(dir, "early-review")
  # Resolve any relative ledger path from the same directory on both passes.
  preview <- tempfile("preview-", tmpdir = dir, fileext = ".R")
  on.exit(unlink(preview), add = TRUE)
  writeLines(
    c(sprintf("sys.source(%s, envir = environment())", deparse(decisions_path)), "pubchem <- FALSE"),
    preview
  )
  concert::curate_iterate(preview, output_path = tempfile(fileext = ".xlsx"))

  # The next iteration rewrites the reports. Preserve the review tables only.
  dir.create(early, showWarnings = FALSE)
  reports <- c(
    "identity_review.csv",
    "pending.csv",
    "candidate_review.csv",
    "review_reconciliation.csv",
    "identifier_diagnostics.csv"
  )
  if (!all(file.copy(file.path(dir, reports), early, overwrite = TRUE))) {
    stop("Could not preserve the early review tables.")
  }
  message("Early review available in ", early)
  concert::curate_iterate(decisions_path)
}
