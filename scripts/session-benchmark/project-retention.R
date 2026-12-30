# Measure preservation and restore separately from the two interactive downloads.
source("scripts/session-benchmark/retention.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)

project_retention_trial <- function(root, rows, trial) {
  root <- normalizePath(root, mustWork = TRUE)
  original <- open_curation_project(file.path(root, "project"), "input.csv", "fixture")
  on.exit(close_curation_project(original))
  report <- benchmark_project_backup(
    original,
    file.path(root, "iteration.rds"),
    file.path(root, "review", "run_lock.json"),
    file.path(root, "decisions.R"),
    "source_key",
    file.path(root, paste0("trial-", trial)),
    trial
  )
  stopifnot(report$rows == rows, report$pending == rows %/% 20L)
  report
}

trial_project <- function(original, work) {
  if (!dir.create(work, showWarnings = FALSE, mode = "0700")) {
    stop("Use a fresh trial path")
  }
  stopifnot(is.null(current_project_snapshot(original)))
  # Start from the exact same pre-publication revision in each trial.
  seed <- backup_curation_project(original, file.path(work, "seed"))
  restore_curation_project(seed$manifest, seed$sha256, file.path(work, "project"), "fixture")
}

# The reviewed, pre-publication project is never used as the working copy.
benchmark_project_backup <- function(original, checkpoint, lock, decisions, key, work, trial) {
  p <- trial_project(original, work)
  on.exit(close_curation_project(p), add = TRUE)
  iteration <- readRDS(checkpoint)
  rows <- nrow(iteration$state$resolution_state)
  pending <- nrow(iteration$pending)
  complete <- isTRUE(iteration$done) && isTRUE(iteration$review_complete) && !NROW(iteration$recovery)
  invisible(gc())
  clock <- function() proc.time()[["elapsed"]]
  start <- clock()
  job <- prepare_project_snapshot(p, iteration, lock, decisions, key, "measured")
  status <- finish_project_snapshot(p, job)
  publish <- clock() - start
  stopifnot(identical(status, if (complete) "advanced" else "reconcile"))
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
    identical(is.null(current_project_snapshot(copy)), !complete),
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

# Separate evidence validation and replay from the short SQLite transaction.
# An unresolved decision requires no registry service or change of identity.
project_edit_trial <- function(root, rows, trial) {
  work <- file.path(root, paste0("edit-", trial))
  original <- open_curation_project(file.path(root, "project"), "input.csv", "fixture")
  on.exit(close_curation_project(original))
  p <- trial_project(original, work)
  on.exit(close_curation_project(p), add = TRUE)
  reader <- open_curation_project(p$path, p$source, "reader")
  on.exit(close_curation_project(reader), add = TRUE)
  state <- readRDS(file.path(root, "iteration.rds"))$state
  view <- project_view(p)
  df <- state$identity_decision_input
  tags <- state$merged_chemical_tags
  row <- 20L
  stopifnot(
    identical(state$project_view, view),
    nrow(df) == rows,
    rows >= 1020L,
    df$chemical[row] == df$chemical[row + 1000L],
    df$consensus_status[row] == "disagree"
  )
  rm(state)
  invisible(gc())
  clock <- function() proc.time()[["elapsed"]]
  start <- clock()
  choice <- list(
    selector = concert:::gui_identity_selector(df, row, tags),
    action = "retain_unresolved",
    scope = "unknown",
    conflict = "source_name_cas",
    reason = "Conflicting source identifiers",
    evidence_reference = "fixture:20",
    evidence_fingerprint = concert::identity_evidence_fingerprint(df, row)
  )
  event <- project_decision(p, view, df, choice)
  prepared <- clock()
  revision <- commit_project_event(p, event)
  saved <- clock()
  observed <- project_view(reader)
  read <- clock()
  current <- project_replay(observed, df)$resolution_state
  replayed <- clock()
  stopifnot(
    identical(revision, view$head$revision + 1L),
    identical(revision, observed$head$revision),
    identical(commit_project_event(p, event), revision),
    identical(project_view(reader), observed),
    length(observed$records) == 1L,
    identical(which(!is.na(current$identity_decision_record)), row),
    identical(which(current$identity_scope_reviewed), row),
    !isTRUE(current$identity_decision_current[row]),
    identical(df$source_key, current$source_key),
    identical(df$consensus_dtxsid, current$consensus_dtxsid),
    identical(project_view(original), view)
  )
  data.frame(
    rows,
    trial,
    target = df$source_key[row],
    decisions = length(observed$records),
    prepare_s = prepared - start,
    commit_ms = (saved - prepared) * 1000,
    read_ms = (read - saved) * 1000,
    replay_s = replayed - read,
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
    edit <- startsWith(args[3], "edit-")
    trial <- as.integer(sub("^edit-", "", args[3]))
    stopifnot(trial >= 1L)
    result <- if (edit) project_edit_trial(root, rows, trial) else project_retention_trial(root, rows, trial)
    work <- file.path(root, paste0(if (edit) "edit-" else "trial-", trial))
    utils::write.csv(result, file.path(work, "results.csv"), row.names = FALSE)
    print(result)
  }
}
