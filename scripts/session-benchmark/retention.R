# Read only trusted local benchmark inputs. Use fresh output paths for every trial.
source("scripts/session-benchmark/session.R")
source("scripts/benchmark_curation.R")
source("inst/scripts/curation_snapshots.R", local = TRUE)

# Every twentieth row conflicts. A smaller fixture also exercises the
# release's natural completion path, including both exports and the run lock.
snapshot_fixture_run <- function(root, rows, project = FALSE) {
  stopifnot(dir.create(root, mode = "0700", recursive = TRUE))
  root <- normalizePath(root)
  input <- file.path(root, "input.csv")
  decisions <- file.path(root, "decisions.R")
  write_session_input(input, rows)
  writeLines(
    c(
      paste("input_path <-", deparse(input)),
      'tag_map <- list(chemical = "Name", casrn = "CASRN", result = "Result", unit = "Unit")',
      "header_row <- 1L",
      "harmonize <- TRUE"
    ),
    decisions
  )
  run <- function() {
    with_session_responses(
      root,
      concert::curate_iterate(decisions, out_dir = file.path(root, "review"), verbose = FALSE)
    )
  }
  if (project) {
    p <- open_curation_project(file.path(root, "project"), basename(input), "fixture", TRUE)
    on.exit(close_curation_project(p))
    iteration <- with_curation_project(p, run())
    stopifnot(identical(iteration$state$project_view, project_view(p)))
  } else {
    iteration <- run()
  }
  df <- iteration$state$resolution_state
  stopifnot(
    identical(iteration$done, rows < 20L),
    !NROW(iteration$recovery),
    nrow(df) == rows,
    identical(df$source_key, sprintf("%08d", seq_len(rows))),
    sum(df$consensus_status == "disagree") == rows %/% 20L,
    nrow(iteration$pending) == rows %/% 20L
  )
  save_benchmark_result(iteration, root)
  invisible(root)
}

benchmark_publication <- function(root, decisions, key, id, path) {
  stopifnot(!file.exists(path))
  checkpoint <- file.path(root, "iteration.rds")
  iteration <- readRDS(checkpoint)
  lock <- file.path(root, "review", "run_lock.json")
  invisible(gc())
  start <- proc.time()
  receipt <- write_run_snapshot(iteration, lock, decisions, key, 0L, id, path)
  cost <- proc.time() - start
  peak <- curation_peak_mib()
  db <- analytical_db(receipt$path, read_only = TRUE)
  on.exit(DBI::dbDisconnect(db, shutdown = TRUE))
  count <- function(from, column = "*") DBI::dbGetQuery(db, paste0("SELECT count(", column, ") FROM ", from))[[1]]
  result <- data.frame(
    wall = cost[["elapsed"]],
    cpu = sum(cost[1:2]),
    rss = peak,
    db_bytes = file.size(receipt$path),
    rds_bytes = file.size(checkpoint),
    candidates = count("candidates", "source_key"),
    evidence = count("evidence", "source_key"),
    reviewed = count('"rows"'),
    accepted = count('"rows" WHERE accepted_dtxsid IS NOT NULL'),
    pending = count("pending"),
    drift = count("drift"),
    recovery = count("recovery")
  )
  stopifnot(
    result$reviewed == nrow(iteration$state$resolution_state),
    result$accepted == iteration$accepted_identity_rows,
    result$pending == nrow(iteration$pending),
    result$drift == NROW(iteration$identity_drift),
    result$recovery == nrow(iteration$recovery)
  )
  result
}

benchmark_restore <- function(path, archive, restored) {
  stopifnot(!file.exists(archive), !file.exists(restored))
  a <- proc.time()
  manifest <- archive_snapshot(path, archive)
  b <- proc.time()
  restore_snapshot(archive, manifest$sha256, restored)
  c <- proc.time()
  ok <- check_restoration(path, restored)
  end <- proc.time()
  stopifnot(ok, !nrow(compare_snapshots(path, restored)))
  data.frame(
    original = file.size(path),
    archived = manifest$bytes,
    restored = file.size(restored),
    pack = (b - a)[["elapsed"]],
    pack_cpu = sum((b - a)[1:2]),
    unpack = (c - b)[["elapsed"]],
    unpack_cpu = sum((c - b)[1:2]),
    check = (end - c)[["elapsed"]],
    peak = curation_peak_mib(),
    parity = ok
  )
}

# Run only against a private synthetic fixture generated for this benchmark.
retention_trial <- function(root, rows, stage, trial) {
  if (stage == "prepare") {
    return(snapshot_fixture_run(root, rows))
  }
  id <- paste0("test-", trial)
  path <- file.path(root, paste0(id, ".duckdb"))
  result <- file.path(root, paste0(stage, "-", trial, ".csv"))
  stopifnot(!file.exists(result))
  if (stage == "publish") {
    record <- benchmark_publication(root, file.path(root, "decisions.R"), "source_key", id, path)
    stopifnot(record$reviewed == rows)
  } else {
    stopifnot(stage == "restore")
    archive <- file.path(root, paste0("archive-", trial))
    restored <- file.path(root, paste0("restored-", trial, ".duckdb"))
    record <- benchmark_restore(path, archive, restored)
  }
  utils::write.csv(record, result, row.names = FALSE)
  print(record)
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  stopifnot(length(args) == 4L)
  retention_trial(args[1], as.integer(args[2]), args[3], as.integer(args[4]))
}
