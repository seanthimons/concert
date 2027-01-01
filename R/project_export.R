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

move_project_file <- function(from, to) {
  if (!file.rename(from, to)) stop("Could not publish project export ", to, call. = FALSE)
}

prior_project_files <- function(staged) {
  file.path(dirname(staged), paste0(".prior-", seq_along(staged)))
}

project_output_key <- function(paths) digest::digest(as.character(fs::path_abs(paths)))

# No completion lock means that the previous generation is authoritative.
# Moving new files back to staging first makes rollback itself restartable.
rollback_project_files <- function(staged, final, existed) {
  prior <- prior_project_files(staged)
  for (i in which(!file.exists(staged) & (!existed | file.exists(prior)) & file.exists(final))) {
    move_project_file(final[i], staged[i])
  }
  for (i in which(file.exists(prior))) {
    move_project_file(prior[i], final[i])
  }
}

# Move the whole old set aside before exposing any member of the new set.
# The caller holds the project writer lock only across checks and renames.
promote_project_files <- function(staged, final, journal = NULL) {
  prior <- prior_project_files(staged)
  existed <- file.exists(final)
  if (any(dir.exists(final)) || anyDuplicated(fs::path_abs(final)) || !all(file.exists(staged))) {
    stop("Invalid or incomplete project exports.", call. = FALSE)
  }
  if (!is.null(journal)) {
    # Store no paths to follow on recovery. Reconstruct them from the user's
    # own output arguments and the private sibling directory names.
    record <- list(
      targets = project_output_key(final),
      directories = basename(dirname(staged)),
      existed = existed
    )
    temp <- file.path(dirname(utils::tail(staged, 1L)), ".journal")
    jsonlite::write_json(record, temp, auto_unbox = TRUE)
    move_project_file(temp, journal)
  }
  on.exit({
    rollback_project_files(staged, final, existed)
    if (!is.null(journal)) unlink(journal, expand = FALSE)
  })
  for (i in which(existed)) {
    move_project_file(final[i], prior[i])
  }
  for (i in seq_along(staged)) {
    move_project_file(staged[i], final[i])
  }
  on.exit(NULL)
  if (!is.null(journal)) {
    unlink(journal, expand = FALSE)
  }
  unlink(prior[existed], expand = FALSE)
  invisible(NULL)
}

clean_project_stage <- function(path) {
  if (!length(list.files(path, "^\\.prior-", all.files = TRUE))) {
    unlink(path, recursive = TRUE, expand = FALSE)
  }
}

iteration_files <- function(out_dir, output_path, harmonize, format) {
  c(
    unlist(curation_output_paths(output_path, harmonize, format), use.names = FALSE),
    file.path(out_dir, c("mapping.csv", "run_lock.json"))
  )
}

# A hard process exit bypasses on.exit. The separate output lease is released
# by the OS and the next writer repairs any interrupted promotion first.
recover_project_export <- function(out_dir, output_path, harmonize, format) {
  journal <- file.path(out_dir, ".concert-publishing.json")
  if (!file.exists(journal)) {
    return(invisible(NULL))
  }
  record <- jsonlite::read_json(journal, simplifyVector = TRUE)
  final <- iteration_files(out_dir, output_path, harmonize, format)
  dirs <- record$directories
  if (
    !identical(record$targets, project_output_key(final)) ||
      length(dirs) != length(final) ||
      !all(grepl("^\\.concert-stage-[a-zA-Z0-9]+$", dirs)) ||
      !is.logical(record$existed) ||
      length(record$existed) != length(final) ||
      anyNA(record$existed)
  ) {
    stop("Interrupted project publication. Retry with the original output paths and format.", call. = FALSE)
  }
  staged <- file.path(dirname(final), dirs, basename(final))
  if (!file.exists(utils::tail(final, 1L))) {
    rollback_project_files(staged, final, record$existed)
  }
  if (unlink(journal, expand = FALSE) != 0L) {
    stop("Cannot clear interrupted project publication.")
  }
  unlink(prior_project_files(staged), expand = FALSE)
  for (path in unique(dirname(staged))) {
    clean_project_stage(path)
  }
}

# Keep the old mapping recoverable but never offer it for a pending review.
hold_project_mapping <- function(out_dir) {
  mapping <- file.path(out_dir, "mapping.csv")
  if (file.exists(mapping)) move_project_file(mapping, file.path(out_dir, ".concert-previous-mapping.csv"))
}

export_project <- function(project, state, output_path, format, out_dir = NULL, lock = NULL) {
  project$stamp(state$project_view)
  journal <- NULL
  if (!is.null(lock)) {
    report <- project_stage_dir(out_dir)
    on.exit(clean_project_stage(report), add = TRUE)
    marker <- file.path(report, "run_lock.json")
    jsonlite::write_json(lock, marker, auto_unbox = TRUE, pretty = TRUE)
    if (!lock$done) {
      suspendInterrupts(project$publish(state$project_view, function() {
        hold_project_mapping(out_dir)
        move_project_file(marker, file.path(out_dir, "run_lock.json"))
      }))
      return(invisible(NULL))
    }
  }
  work <- project_stage_dir(dirname(output_path))
  on.exit(clean_project_stage(work), add = TRUE)
  workbook <- file.path(work, basename(output_path))
  result <- suppressMessages(stage_export(state, workbook, format))
  staged <- unlist(curation_output_paths(workbook, state$harmonize, format), use.names = FALSE)
  final <- file.path(dirname(output_path), basename(staged))
  if (!is.null(lock)) {
    mapping <- file.path(report, "mapping.csv")
    readr::write_csv(mapping_table(state), mapping, na = "")
    staged <- c(staged, mapping, marker)
    final <- iteration_files(out_dir, output_path, state$harmonize, format)
    journal <- file.path(out_dir, ".concert-publishing.json")
  }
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
  suspendInterrupts(project$publish(state$project_view, function() promote_project_files(staged, final, journal)))
  message("[headless] Output written to: ", output_path)
  invisible(result)
}
