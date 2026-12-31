# Write beside each destination so promotion never copies a large file under
# the SQLite writer lock, including workbooks on a separate volume.
project_stage_dir <- function(parent) {
  fs::dir_create(parent, recurse = TRUE)
  path <- tempfile(".concert-stage-", tmpdir = parent)
  if (!dir.create(path, mode = "0700")) {
    stop("Cannot stage project exports.", call. = FALSE)
  }
  path
}

# Move the whole old set aside first. On a failed rename, undo only moves
# that actually succeeded. A failed rollback must retain the private copies.
promote_project_files <- function(staged, final) {
  prior <- file.path(dirname(staged), paste0(".prior-", seq_along(staged)))
  old <- which(file.exists(final))
  if (any(dir.exists(final)) || anyDuplicated(fs::path_abs(final)) || !all(file.exists(staged))) {
    stop("Invalid or incomplete project exports.", call. = FALSE)
  }
  move <- function(from, to) {
    if (!file.rename(from, to)) stop("Could not publish project export ", to, call. = FALSE)
  }
  moved <- published <- integer()
  on.exit({
    for (i in published) {
      file.rename(final[i], staged[i])
    }
    for (i in moved) {
      if (!file.rename(prior[i], final[i])) {
        warning("Recover the previous project output from ", prior[i], call. = FALSE)
      }
    }
  })
  for (i in old) {
    move(final[i], prior[i])
    moved <- c(moved, i)
  }
  for (i in seq_along(staged)) {
    move(staged[i], final[i])
    published <- c(published, i)
  }
  on.exit(NULL)
  unlink(prior[old], expand = FALSE)
  invisible(NULL)
}

clean_project_stage <- function(path) {
  if (!length(list.files(path, "^\\.prior-", all.files = TRUE))) {
    unlink(path, recursive = TRUE, expand = FALSE)
  }
}

export_project <- function(project, state, output_path, format) {
  project$stamp(state$project_view)
  parent <- dirname(output_path)
  work <- project_stage_dir(parent)
  on.exit(clean_project_stage(work), add = TRUE)
  workbook <- file.path(work, basename(output_path))
  result <- suppressMessages(stage_export(state, workbook, format))
  staged <- unlist(curation_output_paths(workbook, state$harmonize, format), use.names = FALSE)
  final <- file.path(parent, basename(staged))
  if (
    !all(file.exists(staged)) ||
      any(file.size(staged) == 0L) ||
      normalizePath(state$input_path) %in% normalizePath(final, mustWork = FALSE)
  ) {
    stop("Missing project output or output overwrites the source.", call. = FALSE)
  }
  if (!identical(state$project_dispatch$sha256, digest::digest(file = state$input_path, algo = "sha256"))) {
    stop("Stale project. Input changed during export.", call. = FALSE)
  }
  suspendInterrupts(project$publish(state$project_view, function() promote_project_files(staged, final)))
  message("[headless] Output written to: ", output_path)
  invisible(result)
}
