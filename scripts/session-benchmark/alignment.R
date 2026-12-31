# Keep the installed control untouched. Only source the display implementation
# from the comparison checkout into a separate environment.
comparison_review_module <- function(path = "R/mod_review_results.R") {
  module <- new.env(parent = asNamespace("concert"))
  sys.source(path, envir = module)
  module
}

compare_review_fields <- function(df, fields = c("source_tier", "preferredName", "wqx_confidence"), repeats = 1L) {
  release <- concert:::pick_source_aligned_values
  candidate <- comparison_review_module()$pick_source_aligned_values
  run <- function(method, fn, field, i) {
    start <- proc.time()
    values <- fn(df, field)
    delta <- proc.time() - start
    list(
      values = values,
      result = data.frame(
        method,
        rows = nrow(df),
        field,
        i,
        elapsed = delta[["elapsed"]],
        cpu = sum(delta[1:2])
      )
    )
  }
  grid <- expand.grid(field = fields, i = seq_len(repeats), stringsAsFactors = FALSE)
  results <- lapply(seq_len(nrow(grid)), function(j) {
    field <- grid$field[j]
    i <- grid$i[j]
    a <- run("release", release, field, i)
    b <- run("vectorized", candidate, field, i)
    if (!identical(a$values, b$values)) {
      stop("Review alignment changed: ", field)
    }
    rbind(a$result, b$result)
  })
  do.call(rbind, results)
}
