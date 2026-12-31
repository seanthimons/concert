# Collect the separate browser, backup and edit experiments. The pipeline
# benchmark has its own timing boundaries in summary.R.
read_browser_visits <- function(root, rows, variant) {
  result <- jsonlite::read_json(file.path(root, paste0(rows, "-", variant, ".json")))
  backend <- if (variant == "project") "project" else "ordinary"
  stopifnot(
    identical(result$rows, rows),
    identical(result$backend, backend),
    is.character(result$version),
    length(result$version) == 1L,
    length(result$runs) == 3L
  )
  visits <- lapply(seq_along(result$runs), function(visit) {
    run <- result$runs[[visit]]
    pages <- vapply(run$pages, "[[", integer(1), "page")
    stopifnot(
      identical(run$first$rows, 25L),
      identical(pages, c(1L, 10L, 39L, 2L, 0L)),
      all(vapply(run$pages, "[[", integer(1), "rows") == 25L)
    )
    switches <- vapply(run$pages, "[[", numeric(1), "frame_ms")
    timings <- c(run$delivery_ms, run$first$frame_ms, switches)
    stopifnot(length(timings) == 7L, all(is.finite(timings) & timings > 0))
    data.frame(
      rows,
      variant,
      visit,
      chromium = result$version,
      delivery_ms = run$delivery_ms,
      render_ms = run$first$frame_ms,
      first_view_ms = run$delivery_ms + run$first$frame_ms,
      as.list(stats::setNames(switches, paste0("page_", pages, "_ms")))
    )
  })
  do.call(rbind, visits)
}

read_project_trial <- function(root, rows, trial, edit) {
  directory <- paste0(if (edit) "edit-" else "trial-", trial)
  file <- file.path(root, rows, directory, "results.csv")
  result <- utils::read.csv(file, colClasses = if (edit) c(target = "character") else NA)
  stopifnot(nrow(result) == 1L, identical(result$rows, rows), identical(result$trial, trial), isTRUE(result$verified))
  if (edit) {
    stopifnot(identical(result$target, "00000020"), identical(result$decisions, 1L))
  } else {
    stopifnot(identical(result$pending, rows %/% 20L), identical(result$status, "reconcile"))
  }
  result
}

write_project_report <- function(browser, storage, out) {
  sizes <- c(100000L, 1000000L)
  collect <- function(root, alternatives, read, ...) {
    pairs <- expand.grid(sizes, alternatives, stringsAsFactors = FALSE)
    do.call(rbind, Map(function(n, x) read(root, n, x, ...), pairs[[1]], pairs[[2]]))
  }
  visits <- collect(browser, c("release", "control", "project"), read_browser_visits)
  stopifnot(length(unique(visits$chromium)) == 1L)
  backups <- collect(storage, 1:3, read_project_trial, edit = FALSE)
  edits <- collect(storage, 1:3, read_project_trial, edit = TRUE)
  stopifnot(dir.create(out, mode = "0700"))
  utils::write.csv(visits, file.path(out, "browser.csv"), row.names = FALSE)
  utils::write.csv(backups, file.path(out, "storage.csv"), row.names = FALSE)
  utils::write.csv(edits, file.path(out, "edits.csv"), row.names = FALSE)
  invisible(NULL)
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  stopifnot(length(args) == 3L)
  write_project_report(args[1], args[2], args[3])
}
