source("scripts/session-benchmark/sqlite.R", local = TRUE)

review_fixture <- function() {
  concert:::init_resolution_state(tibble::tibble(
    original_row_id = 1:2,
    chemical = "Mixture A",
    source_key = c("00001", "00002"),
    consensus_dtxsid = "DTXSID90000001",
    consensus_status = "single",
    consensus_source = "chemical",
    dtxsid_chemical = "DTXSID90000001",
    multi_analyte_resolution = "keep_combined",
    identity_conflict = "scope"
  ))
}

# Validate a fixed registry identity through the release's membership code.
local_registry <- function(env = parent.frame()) {
  withr::local_options(list(concert.chemical_cache = FALSE, concert.dsstox_install = FALSE), .local_envir = env)
  testthat::local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      stopifnot(identical(query, "DTXSID90000001"))
      tibble::tibble(searchValue = query, dtxsid = query, preferredName = "Mixture A", rank = 9L)
    },
    ct_chemical_detail_search_by_dtxsid_bulk = function(query, ...) {
      tibble::tibble(dtxsid = query, preferredName = "Mixture A")
    },
    .package = "ComptoxR",
    .env = env
  )
}

review_store <- function(df) {
  shiny::reactiveValues(
    clean = df[c("chemical", "source_key")],
    column_tags = list(chemical = "Name"),
    resolution_state = df,
    script_baseline_state = df,
    consensus_summary = concert:::recalc_consensus_summary(df),
    dtxsid_cols = "dtxsid_chemical",
    dedup_group_map = list()
  )
}

project_store <- function(state) {
  store <- review_store(state$resolution_state)
  store$file_info <- list(name = basename(state$input_path), datapath = state$input_path)
  store$numeric_tags <- state$tag_map[c("result", "unit")]
  store$clean <- state$clean_data
  store
}

restart_worker <- function(path, df, reopen) {
  source("scripts/session-benchmark/recovery.R", local = TRUE)
  local_registry()
  db <- open_trial_db(path, "project")
  on.exit(DBI::dbDisconnect(db))
  state <- replay_trial(db, df)
  stopifnot(NROW(state$identity_drift) == 0L)
  if (reopen) {
    store <- review_store(state$resolution_state)
    shiny::testServer(concert::mod_review_results_server, args = list(data_store = store), {
      session$flushReact()
      stopifnot(NROW(store$resolution_state) == 2L, !is.null(output$curation_table))
    })
  } else {
    # A second, independent source decision while the first session stays open.
    decision <- list(
      selector = list(original_row_id = 2L, chemical = "Mixture A"),
      action = "retain_unresolved",
      scope = "aggregate",
      conflict = "scope",
      reason = "Unresolved scope",
      evidence_reference = "fixture:2",
      evidence_fingerprint = concert::identity_evidence_fingerprint(df, 2L)
    )
    save_choice(db, trial_state(db), "script", prepare_event(df, decision, "headless"))
  }
  concert::identity_review_state(state$resolution_state)$accepted_dtxsid
}

review_restart_trial <- function(root) {
  path <- file.path(root, "project.sqlite")
  db <- open_trial_db(path, "project", TRUE)
  on.exit(DBI::dbDisconnect(db))
  review_round_trip(root, path, db)
}

review_round_trip <- function(root, path, db, after_save = function() NULL) {
  local_registry()
  df <- review_fixture()
  store <- review_store(df)
  lookup <- file.path(root, "lookup.sqlite")
  cache <- open_trial_db(lookup, "cache", TRUE)
  cache_write(cache, "registry", "Mixture A", tibble::tibble(.query = "Mixture A", dtxsid = "DTXSID90000001"))
  DBI::dbDisconnect(cache)
  output_state <- new.env(parent = emptyenv())
  shiny::testServer(concert::mod_review_results_server, args = list(data_store = store), {
    current <- shiny::reactivePoll(100, session, function() trial_state(db)$revision, function() trial_state(db))
    session$flushReact()
    original <- current()
    session$setInputs(expert_override_click = list(row = 1L))
    session$setInputs(
      identity_scope_target = "1",
      identity_scope_action = "accept",
      identity_scope_kind = "registered_mixture",
      identity_scope_conflict = "none",
      identity_scope_id = "DTXSID90000001",
      identity_scope_correspondence = TRUE,
      identity_scope_reason = "Checked registry",
      identity_scope_reference = "fixture:1",
      identity_scope_save = 1L
    )
    stopifnot(length(store$identity_decisions) == 1L)
    expected <- concert::identity_review_state(store$resolution_state)$accepted_dtxsid
    event <- prepare_event(df, store$identity_decisions[[1]], "shiny")
    save_choice(db, original, "app", event)
    after_save()
    session$elapse(101)
    stopifnot(current()$revision == 1L, file.remove(lookup))
    external <- callr::r(restart_worker, list(path, df, FALSE), user_profile = FALSE)
    session$elapse(101)
    stopifnot(identical(external, expected))
    output_state$observed <- current()$revision
    output_state$expected <- expected
  })
  history <- trial_history(db)
  ledger <- file.path(root, "exchange.jsonl")
  writeLines(history, ledger, useBytes = TRUE)
  live <- concert:::read_identity_ledger(ledger)
  restored <- callr::r(restart_worker, list(path, df, TRUE), user_profile = FALSE)
  stopifnot(identical(restored, output_state$expected), length(live) == 2L)
  list(
    accepted = restored,
    observed = output_state$observed,
    evidence = identical(live[[1]]$evidence, concert:::identity_evidence_snapshot(df, 1L))
  )
}

await_markers <- function(paths) {
  deadline <- Sys.time() + 45
  while (!all(file.exists(paths))) {
    if (Sys.time() > deadline) {
      stop("Worker synchronization timed out")
    }
    Sys.sleep(0.01)
  }
}

writer_trial <- function(root, worker, event, n) {
  source("scripts/session-benchmark/recovery.R", local = TRUE)
  project <- open_trial_db(file.path(root, "work.sqlite"), "project")
  on.exit(DBI::dbDisconnect(project))
  base <- trial_state(project)
  if (worker %in% c("before", "after")) {
    if (worker == "before") {
      checksum <- event_checksum(base$revision + 1L, "interrupted", base$run, event)
      DBI::dbExecute(project, "BEGIN IMMEDIATE")
      stage_choice(project, base, "interrupted", event, checksum)
    } else {
      save_choice(project, base, "interrupted", event)
    }
    file.create(file.path(root, worker))
    tools::pskill(Sys.getpid(), 9L)
  }
  cache <- open_trial_db(file.path(root, "answers.sqlite"), "cache")
  on.exit(DBI::dbDisconnect(cache), add = TRUE)
  file.create(file.path(root, worker))
  await_markers(file.path(root, "go"))
  attempt <- function(expr) tryCatch(force(expr), error = conditionMessage)
  if (worker == "blocked") {
    t <- proc.time()[["elapsed"]]
    edits <- attempt(save_choice(project, base, worker, event))
    wait <- proc.time()[["elapsed"]] - t
    keys <- attempt(cache_write(cache, "source", "busy", NULL))
    return(list(errors = c(edits, keys), wait = wait))
  }
  if (worker == "sequence") {
    return(vapply(
      seq_len(n),
      function(i) {
        previous <- trial_state(project)
        start <- proc.time()[["elapsed"]]
        save_choice(project, previous, paste0("save-", i), event)
        proc.time()[["elapsed"]] - start
      },
      numeric(1)
    ))
  }
  result <- attempt(save_choice(project, base, worker, event))
  queries <- as.character(seq_len(200) + if (worker == "A") 0L else 199L)
  cache_write(cache, "source", queries, tibble::tibble(.query = queries, value = queries))
  as.character(result)
}

check_project_copy <- function(con, root) {
  # sqliteCopyDatabase replaces an existing destination. Reserve every
  # output of the drill before opening the backup or writing damaged copies.
  root <- file.path(root, "recovery")
  if (!dir.create(root, mode = "0700", showWarnings = FALSE)) {
    stop("Use a fresh recovery directory")
  }
  path <- file.path(root, "backup.sqlite")
  target <- DBI::dbConnect(RSQLite::SQLite(), path, synchronous = "full")
  tryCatch(RSQLite::sqliteCopyDatabase(con, target), finally = DBI::dbDisconnect(target))
  copy <- open_trial_db(path, "project")
  tryCatch(
    stopifnot(identical(trial_history(copy), trial_history(con)), scalar_sql(copy, "PRAGMA integrity_check") == "ok"),
    finally = DBI::dbDisconnect(copy)
  )
  stopifnot(!file.exists(paste0(path, "-wal")))
  damaged <- file.path(root, "damaged.sqlite")
  stopifnot(file.copy(path, damaged))
  bad <- open_trial_db(damaged, "project")
  DBI::dbExecute(bad, "UPDATE events SET payload='{}' WHERE revision=1")
  rejected <- tryCatch(
    {
      trial_history(bad)
      FALSE
    },
    error = function(e) grepl("checksum", conditionMessage(e))
  )
  DBI::dbDisconnect(bad)
  truncated <- file.path(root, "truncated.sqlite")
  writeBin(readBin(path, "raw", n = 100), truncated)
  broken <- tryCatch(
    {
      db <- suppressWarnings(open_trial_db(truncated, "project"))
      DBI::dbDisconnect(db)
      FALSE
    },
    error = function(e) TRUE
  )
  stopifnot(rejected, broken)
  TRUE
}

concurrency_trial <- function(root, n = 100L) {
  path <- file.path(root, "work.sqlite")
  con <- open_trial_db(path, "project", TRUE)
  cache <- open_trial_db(file.path(root, "answers.sqlite"), "cache", TRUE)
  on.exit(DBI::dbDisconnect(cache), add = TRUE)
  on.exit(DBI::dbDisconnect(con), add = TRUE)
  df <- review_fixture()
  decision <- list(
    selector = list(original_row_id = 1L, chemical = "Mixture A"),
    action = "retain_unresolved",
    scope = "aggregate",
    conflict = "scope",
    reason = "Unresolved scope",
    evidence_reference = "fixture:1",
    evidence_fingerprint = concert::identity_evidence_fingerprint(df, 1L)
  )
  event <- prepare_event(df, decision, "test")
  launch <- function(id, change = event) {
    callr::r_bg(writer_trial, list(root, id, change, n), user_profile = FALSE, supervise = TRUE)
  }
  collect <- function(worker) {
    worker$wait(60000)
    if (worker$is_alive()) {
      worker$kill()
      stop("Worker failed to finish")
    }
    worker$get_result()
  }
  go <- file.path(root, "go")
  first <- launch("A")
  decision$reason <- "Keep separate"
  second <- launch("B", prepare_event(df, decision, "other"))
  await_markers(file.path(root, c("A", "B")))
  # Cold writers sometimes exhausted three 50 ms waits on a short lock.
  DBI::dbExecute(con, "BEGIN IMMEDIATE")
  file.create(go)
  Sys.sleep(0.16)
  DBI::dbRollback(con)
  race <- c(collect(first), collect(second))
  won <- sum(race == "1")
  stale <- sum(startsWith(race, "Stale"))
  if (won != 1L || stale != 1L) {
    stop("Unexpected race outcome: ", paste(race, collapse = " / "))
  }
  stopifnot(length(trial_history(con)) == 1L)
  answers <- cache_read(cache, "source", as.character(1:399))
  stopifnot(nrow(answers$rows) == 399L, identical(answers$rows$.query, answers$rows$value))
  file.remove(go)
  blocked <- launch("blocked")
  await_markers(file.path(root, "blocked"))
  DBI::dbExecute(con, "BEGIN IMMEDIATE")
  DBI::dbExecute(cache, "BEGIN IMMEDIATE")
  file.create(go)
  busy <- collect(blocked)
  DBI::dbRollback(cache)
  DBI::dbRollback(con)
  failures <- sum(grepl("database is locked", busy$errors, fixed = TRUE))
  stopifnot(
    failures == 2L,
    length(trial_history(con)) == 1L,
    busy$wait < 2,
    !length(cache_read(cache, "source", "busy")$queried)
  )
  # Hold an old read transaction while another process commits n saves.
  DBI::dbGetQuery(con, "PRAGMA wal_checkpoint(TRUNCATE)")
  DBI::dbBegin(con)
  old <- trial_state(con)
  latency <- collect(launch("sequence"))
  stopifnot(identical(trial_state(con), old))
  wal <- file.size(paste0(path, "-wal"))
  DBI::dbCommit(con)
  previous <- trial_state(con)
  stopifnot(previous$checkpoint == n + 1L)
  for (when in c("before", "after")) {
    process <- launch(when)
    process$wait(60000)
    stopifnot(!process$is_alive(), file.exists(file.path(root, when)), process$get_exit_status() != 0)
    expected <- n + 1L + as.integer(when == "after")
    stopifnot(trial_state(con)$checkpoint == expected, length(trial_history(con)) == expected)
  }
  retry <- save_choice(con, previous, "interrupted", event)
  stopifnot(
    retry == n + 2L,
    length(trial_history(con)) == n + 2L,
    scalar_sql(con, "PRAGMA integrity_check") == "ok",
    scalar_sql(cache, "PRAGMA integrity_check") == "ok"
  )
  restored <- check_project_copy(con, root)
  data.frame(
    won,
    stale,
    durable = retry,
    cache_keys = nrow(answers$rows),
    restored,
    lock_failures = failures,
    lock_ms = busy$wait * 1000,
    median_ms = median(latency) * 1000,
    p95_ms = unname(quantile(latency, 0.95)) * 1000,
    wal_bytes = wal
  )
}
