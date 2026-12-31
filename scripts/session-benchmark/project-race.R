# Exercise the live schema with two fresh R processes, a long-lived reader
# and a separate connection doing an online backup at a known revision.
source("scripts/session-benchmark/recovery.R", local = TRUE)
source("inst/scripts/curation_snapshots.R", local = TRUE)

project_racer <- function(root, worker, df, rounds) {
  source("scripts/session-benchmark/recovery.R", local = TRUE)
  p <- open_curation_project(file.path(root, "review"), "input.csv", paste0("reviewer-", worker))
  on.exit(close_curation_project(p))
  vapply(
    seq_len(rounds),
    function(i) {
      view <- project_view(p)
      stopifnot(view$head$revision == i)
      row <- 2L * (i - 1L) + worker
      choice <- list(
        selector = list(original_row_id = row, chemical = df$chemical[row]),
        action = "retain_unresolved",
        scope = "aggregate",
        conflict = "scope",
        reason = "Unresolved scope",
        evidence_reference = paste0("fixture:", row),
        evidence_fingerprint = concert::identity_evidence_fingerprint(df, row)
      )
      event <- project_decision(p, view, df, choice)
      # Each reviewer inspects a different occurrence of the same chemical.
      # Neither may commit until both have prepared against the same revision.
      ready <- file.path(root, paste0("ready-", i, "-", 1:2))
      stopifnot(file.create(ready[worker]))
      await_markers(ready)
      if (i == rounds %/% 2L + 1L) {
        await_markers(file.path(root, "resume"))
      }
      start <- proc.time()[["elapsed"]]
      won <- tryCatch(
        commit_project_event(p, event),
        error = function(e) {
          if (!startsWith(conditionMessage(e), "Stale edit")) {
            stop(e)
          }
          NA_integer_
        }
      )
      elapsed <- proc.time()[["elapsed"]] - start
      if (!is.na(won)) {
        stopifnot(identical(won, i + 1L), identical(commit_project_event(p, event), won))
      }
      c(row = if (is.na(won)) NA_integer_ else row, ms = 1000 * elapsed)
    },
    numeric(2)
  )
}

project_race <- function(root, rounds = 100L) {
  stopifnot(rounds >= 2L)
  if (!dir.create(root, showWarnings = FALSE, mode = "0700")) {
    stop("Use a fresh race directory")
  }
  df <- review_fixture()[rep(1:2, rounds), ]
  df$original_row_id <- seq_len(nrow(df))
  df$source_key <- sprintf("%08d", df$original_row_id)
  input <- file.path(root, "input.csv")
  utils::write.csv(df[c("source_key", "chemical")], input, row.names = FALSE)
  p <- open_curation_project(file.path(root, "review"), basename(input), "reader", TRUE)
  on.exit(close_curation_project(p))
  project_checkpoint(p, project_view(p), input, list(chemical = "Name"))
  backup <- open_curation_project(p$path, p$source, "backup")
  on.exit(close_curation_project(backup), add = TRUE)
  DBI::dbBegin(p$db)
  on.exit(if (RSQLite::sqliteIsTransacting(p$db)) DBI::dbRollback(p$db), add = TRUE, after = FALSE)
  snapshot <- store_head(p$db)
  workers <- lapply(1:2, function(i) {
    callr::r_bg(project_racer, list(root, i, df, rounds), user_profile = FALSE, supervise = TRUE)
  })
  on.exit(
    for (child in workers) {
      if (child$is_alive()) child$kill()
    },
    add = TRUE
  )
  midpoint <- rounds %/% 2L + 1L
  await_markers(file.path(root, paste0("ready-", midpoint, "-", 1:2)))
  receipt <- backup_curation_project(backup, file.path(root, "backup"))
  stopifnot(receipt$revision == midpoint, file.create(file.path(root, "resume")))
  responses <- lapply(workers, function(child) {
    child$wait(60000)
    stopifnot(!child$is_alive())
    child$get_result()
  })
  pinned <- store_head(p$db)
  wal <- file.size(file.path(p$path, "state.sqlite-wal"))
  DBI::dbCommit(p$db)
  stopifnot(identical(pinned, snapshot), scalar_sql(p$db, "PRAGMA integrity_check") == "ok")
  results <- do.call(cbind, responses)
  winners <- !is.na(results["row", ])
  rows <- sort(as.integer(results["row", winners]))
  latency <- results["ms", winners]
  stopifnot(identical((rows + 1L) %/% 2L, seq_len(rounds)))

  restored <- restore_curation_project(receipt$manifest, receipt$sha256, file.path(root, "restore"), "reader")
  on.exit(close_curation_project(restored), add = TRUE)
  view <- project_view(p)
  copy <- project_view(restored)
  check <- function(view, expected) {
    state <- project_replay(view, df)$resolution_state
    stopifnot(
      view$head$revision == length(expected) + 1L,
      length(view$records) == length(expected),
      identical(which(state$identity_scope_reviewed), expected),
      identical(which(!is.na(state$identity_decision_record)), expected),
      !any(state$identity_decision_current),
      identical(state$consensus_dtxsid, df$consensus_dtxsid)
    )
  }
  check(view, rows)
  check(copy, rows[seq_len(midpoint - 1L)])
  stopifnot(identical(copy$records, utils::head(view$records, midpoint - 1L)))
  data.frame(
    committed = sum(winners),
    stale = sum(!winners),
    retries = length(rows),
    reader_revision = pinned$revision,
    backup_revision = receipt$revision,
    final_revision = view$head$revision,
    wal_bytes = wal,
    median_ms = stats::median(latency),
    p95_ms = unname(stats::quantile(latency, 0.95)),
    verified = TRUE
  )
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  stopifnot(length(args) == 1L)
  result <- project_race(args[1])
  utils::write.csv(result, file.path(args[1], "results.csv"), row.names = FALSE)
  print(result)
}
