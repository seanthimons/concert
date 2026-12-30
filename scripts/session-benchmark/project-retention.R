# Measure preservation and restore separately from the two interactive downloads.
source("scripts/session-benchmark/retention.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)

project_retention_trial <- function(root, rows, trial) {
  root <- normalizePath(root, mustWork = TRUE)
  work <- file.path(root, paste0("trial-", trial))
  if (!dir.create(work, showWarnings = FALSE, mode = "0700")) {
    stop("Use a fresh trial path")
  }
  original <- open_curation_project(file.path(root, "project"), "input.csv", "fixture")
  on.exit(close_curation_project(original))
  # Start from the exact same pre-publication revision in each trial.
  seed <- backup_curation_project(original, file.path(work, "seed"))
  p <- restore_curation_project(seed$manifest, seed$sha256, file.path(work, "project"), "fixture")
  on.exit(close_curation_project(p), add = TRUE)
  checkpoint <- file.path(root, "iteration.rds")
  decisions <- file.path(root, "decisions.R")
  lock <- file.path(root, "review", "run_lock.json")
  iteration <- readRDS(checkpoint)
  pending <- nrow(iteration$pending)
  stopifnot(nrow(iteration$state$resolution_state) == rows, pending == rows %/% 20L)
  invisible(gc())
  clock <- function() proc.time()[["elapsed"]]
  start <- clock()
  job <- prepare_project_snapshot(p, iteration, lock, decisions, "source_key", "measured")
  status <- finish_project_snapshot(p, job)
  publish <- clock() - start
  stopifnot(identical(status, if (pending == 0L) "advanced" else "reconcile"))
  rm(job, iteration)
  invisible(gc())
  path <- file.path(work, "plain")
  archive <- file.path(work, "archive")
  restored <- file.path(work, "restored")
  a <- clock()
  backup_curation_project(p, path)
  b <- clock()
  packed <- backup_curation_project(p, archive, archive = TRUE)
  c <- clock()
  copy <- restore_curation_project(packed$manifest, packed$sha256, restored, "reader")
  on.exit(close_curation_project(copy), add = TRUE)
  d <- clock()
  name <- project_run_name("measured")
  before <- file.path(p$path, name)
  after <- file.path(copy$path, name)
  stopifnot(
    identical(project_view(p), project_view(copy)),
    identical(is.null(current_project_snapshot(copy)), pending != 0L),
    check_restoration(before, after),
    !nrow(compare_snapshots(before, after))
  )
  verified <- clock()
  bytes <- function(dir) sum(file.size(list.files(dir, recursive = TRUE, full.names = TRUE, all.files = TRUE)))
  data.frame(
    rows,
    trial,
    pending,
    status,
    checkpoint_bytes = file.size(checkpoint),
    sqlite_bytes = file.size(file.path(archive, "backup.sqlite")),
    duckdb_bytes = file.size(before),
    plain_bytes = bytes(path),
    archived_bytes = bytes(archive),
    restored_duckdb_bytes = file.size(after),
    publish_s = publish,
    plain_s = b - a,
    archive_s = c - b,
    restore_s = d - c,
    compare_s = verified - d,
    rss_mib = curation_peak_mib(),
    verified = TRUE
  )
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  stopifnot(length(args) == 3L)
  root <- args[1]
  rows <- as.integer(args[2])
  if (args[3] == "prepare") {
    snapshot_fixture_run(root, rows, project = TRUE)
  } else {
    trial <- as.integer(args[3])
    result <- project_retention_trial(root, rows, trial)
    utils::write.csv(result, file.path(root, paste0("trial-", trial), "results.csv"), row.names = FALSE)
    print(result)
  }
}
