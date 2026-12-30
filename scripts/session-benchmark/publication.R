# Disposable catalog experiment only. No application or headless run uses it.
source("scripts/session-benchmark/recovery.R")
source("inst/scripts/curation_snapshots.R", local = TRUE)
source("scripts/tests/snapshot_fixture.R")

create_trial_catalog <- function(db) {
  DBI::dbExecute(
    db,
    "CREATE TABLE jobs (
    run_id TEXT PRIMARY KEY, path TEXT NOT NULL UNIQUE, prior TEXT NOT NULL, revision INTEGER NOT NULL,
    status TEXT NOT NULL CHECK(status IN ('building','advanced','reconcile')),
    sha256 TEXT, CHECK((status='building') = (sha256 IS NULL))
  ) STRICT"
  )
}

start_trial_job <- function(db, id, path) {
  trial_write(db, {
    DBI::dbExecute(
      db,
      "INSERT INTO jobs SELECT ?, ?, run, revision, 'building', NULL FROM project WHERE id=1",
      params = list(id, path)
    )
    trial_state(db)$revision
  })
}

register_trial_run <- function(db, receipt) {
  # Re-open and verify on disk before trying to lock the project.
  checked <- verify_snapshot(receipt$path, receipt$content)
  if (!identical(checked, receipt)) {
    stop("Snapshot receipt changed")
  }
  trial_write(db, {
    verify_trial_head(db)
    job <- DBI::dbGetQuery(
      db,
      "SELECT * FROM jobs WHERE run_id=? AND path=? AND revision=?",
      params = list(checked$run_id, checked$path, checked$revision)
    )
    if (nrow(job) != 1L) {
      stop("Unexpected job")
    }
    status <- job$status
    if (status == "building") {
      advanced <- snapshot_eligible(checked) &&
        DBI::dbExecute(
          db,
          "UPDATE project SET run=? WHERE id=1 AND run=? AND revision=?",
          params = list(checked$run_id, job$prior, job$revision)
        ) ==
          1L
      status <- if (advanced) "advanced" else "reconcile"
      DBI::dbExecute(
        db,
        "UPDATE jobs SET status=?, sha256=? WHERE run_id=?",
        params = list(status, checked$sha256, checked$run_id)
      )
    } else if (job$sha256 != checked$sha256) {
      stop("Conflicting prior registration")
    }
    status
  })
}

publication_worker <- function(project, args, control = "normal") {
  source("scripts/session-benchmark/publication.R", local = TRUE)
  root <- dirname(project)
  # Stop the process immediately before or after the atomic link, with the
  # private database already closed. The real writer has no crash switches.
  file.link <- function(from, to) {
    if (control == "before") {
      file.create(file.path(root, "before"))
      tools::pskill(Sys.getpid(), 9L)
    }
    if (control == "hold") {
      file.create(file.path(root, paste0("ready-", args$run_id)))
      await_markers(file.path(root, paste0("publish-", args$run_id)))
    }
    linked <- base::file.link(from, to)
    if (control == "after") {
      stopifnot(linked)
      file.create(file.path(root, "after"))
      tools::pskill(Sys.getpid(), 9L)
    }
    linked
  }
  result <- do.call(write_run_snapshot, args)
  db <- open_trial_db(project, "project")
  on.exit(DBI::dbDisconnect(db))
  register_trial_run(db, result)
}

publication_trial <- function(root) {
  root <- tempfile("publication-", tmpdir = normalizePath(root, mustWork = TRUE))
  stopifnot(dir.create(root, mode = "0700"))
  project <- file.path(root, "catalog.sqlite")
  db <- open_trial_db(project, "project", TRUE)
  on.exit(DBI::dbDisconnect(db))
  create_trial_catalog(db)
  prepare <- function(id, done = TRUE, reviewed = done) {
    args <- fixture_snapshot(root, id)
    args$revision <- start_trial_job(db, id, args$path)
    if (done) {
      lock <- jsonlite::read_json(args$lock)
      lock$done <- TRUE
      jsonlite::write_json(lock, args$lock, auto_unbox = TRUE)
      args$iteration$done <- TRUE
      args$iteration$review_complete <- reviewed
      args$iteration$pending <- args$iteration$pending[0, ]
    }
    args
  }
  run <- function(args, control = "normal") {
    callr::r_bg(publication_worker, list(project, args, control), user_profile = FALSE, supervise = TRUE)
  }
  finish <- function(worker, crash = FALSE) {
    worker$wait(60000)
    if (worker$is_alive()) {
      worker$kill()
      stop("Publication worker timed out")
    }
    if (crash) {
      return(worker$get_exit_status() != 0L)
    }
    worker$get_result()
  }
  current <- function() trial_state(db)$run
  a <- prepare("A")
  stopifnot(finish(run(a)) == "advanced", current() == "A")
  reader <- analytical_db(a$path, read_only = TRUE)
  on.exit(DBI::dbDisconnect(reader, shutdown = TRUE), add = TRUE)
  reading_a <- function() identical(scalar_sql(reader, "SELECT run_id FROM runs"), "A")
  b <- prepare("B")
  for (point in c("before", "after")) {
    stopifnot(finish(run(b, point), TRUE), file.exists(file.path(root, point)), reading_a(), current() == "A")
    stopifnot(file.exists(b$path) == (point == "after"))
    stopifnot(scalar_sql(db, "SELECT count(*) FROM jobs WHERE status='building'") == 1L)
  }
  # The killed workers are dead. Only their abandoned, private files can remain.
  abandoned <- list.files(root, pattern = "^[.]building-", all.files = TRUE, full.names = TRUE)
  stopifnot(length(abandoned) == 2L)
  unlink(abandoned, recursive = TRUE, expand = FALSE)
  stopifnot(!any(file.exists(abandoned)), verify_snapshot(b$path)$run_id == "B")
  recovered <- finish(run(b)) == "advanced" && finish(run(b)) == "advanced"
  stopifnot(recovered, current() == "B", reading_a())
  fresh <- analytical_db(b$path, read_only = TRUE)
  stopifnot(scalar_sql(fresh, "SELECT run_id FROM runs") == "B")
  DBI::dbDisconnect(fresh, shutdown = TRUE)

  late <- run(prepare("C"), "hold")
  await_markers(file.path(root, "ready-C"))
  stopifnot(!file.exists(file.path(root, "C.duckdb")), reading_a(), current() == "B")
  stopifnot(finish(run(prepare("D"))) == "advanced", current() == "D", reading_a())
  file.create(file.path(root, "publish-C"))
  stopifnot(finish(late) == "reconcile", current() == "D", finish(run(b)) == "advanced", current() == "D")

  # Commit from the real Shiny review module while E is waiting to publish.
  # E must reconcile before the same live session observes a headless edit.
  editing <- run(prepare("E"), "hold")
  await_markers(file.path(root, "ready-E"))
  review <- review_round_trip(root, project, db, after_save = function() {
    stopifnot(trial_state(db)$revision == 1L, !file.exists(file.path(root, "E.duckdb")), reading_a())
    file.create(file.path(root, "publish-E"))
    stopifnot(finish(editing) == "reconcile", current() == "D", reading_a())
  })
  stopifnot(finish(run(prepare("F", FALSE))) == "reconcile")
  stopifnot(finish(run(prepare("G", reviewed = FALSE))) == "reconcile", current() == "D", reading_a())
  statuses <- DBI::dbGetQuery(db, "SELECT path, sha256, status FROM jobs")
  stopifnot(
    all(vapply(statuses$path, file_sha256, character(1)) == statuses$sha256),
    scalar_sql(db, "PRAGMA integrity_check") == "ok"
  )
  data.frame(
    current = current(),
    revision = trial_state(db)$revision,
    registered = nrow(statuses),
    advanced = sum(statuses$status == "advanced"),
    reconcile = sum(statuses$status == "reconcile"),
    events = length(trial_history(db)),
    observed = review$observed,
    evidence = review$evidence,
    old_reader = reading_a(),
    recovered
  )
}
