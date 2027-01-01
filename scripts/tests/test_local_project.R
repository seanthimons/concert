source("scripts/session-benchmark/recovery.R")
source("inst/scripts/curation_project.R", local = TRUE)

local_project <- function(root, actor = "reviewer", create = TRUE, env = parent.frame()) {
  path <- file.path(root, "review")
  project <- open_curation_project(path, "samples.csv", actor, create = create)
  withr::defer(close_curation_project(project), envir = env)
  project
}

fixture_input <- function(root) {
  file <- file.path(root, "samples.csv")
  utils::write.csv(review_fixture()[c("chemical", "source_key")], file, row.names = FALSE)
  file
}

testthat::test_that("only an explicitly created project can own the review for this source", {
  root <- withr::local_tempdir()
  input <- fixture_input(root)
  path <- file.path(root, "review")
  testthat::expect_error(local_project(root, create = FALSE), "exist")
  p <- local_project(root)
  testthat::expect_true(file.exists(file.path(path, "state.sqlite")))
  testthat::expect_error(local_project(root), "fresh")
  testthat::expect_error(open_curation_project(path, "another.csv", "analyst"), "source")
  testthat::expect_error(open_curation_project(path, "samples.csv", " "), "recorded_by")
  v <- project_view(p)
  testthat::expect_identical(v$head$revision, 0L)
  v <- project_checkpoint(p, v, input, list(chemical = "Name"))
  testthat::expect_identical(v$head$revision, 1L)
  other <- local_project(root, "analyst", FALSE)
  testthat::expect_identical(project_view(other), v)
  testthat::expect_identical(project_checkpoint(other, v, input, list(chemical = "Name")), v)
  cat("new,003\n", file = input, append = TRUE)
  testthat::expect_error(project_checkpoint(other, v, input, list(chemical = "Name")), "changed")
  newer <- project_checkpoint(other, v, input, list(chemical = "Name"), accept_changed = TRUE)
  testthat::expect_identical(newer$head$revision, 2L)
  testthat::expect_identical(project_view(p), newer)
})

testthat::test_that("a project notices when another sheet of the same workbook is read", {
  root <- withr::local_tempdir()
  input <- file.path(root, "samples.xlsx")
  file.copy("tests/testthat/fixtures/merged_cells.xlsx", input)
  project <- open_curation_project(file.path(root, "review"), "samples.xlsx", "reviewer", create = TRUE)
  withr::defer(close_curation_project(project))
  tags <- list(chemical = "Name")
  # The hidden first sheet is no longer the default, so the default is recorded
  v <- project_checkpoint(project, project_view(project), input, tags)
  testthat::expect_identical(v$fields$checkpoint$sheet, "Site A")
  testthat::expect_identical(project_checkpoint(project, v, input, tags, sheet = "Site A"), v)
  testthat::expect_error(project_checkpoint(project, v, input, tags, sheet = "Site B"), "sheet")
  moved <- project_checkpoint(project, v, input, tags, accept_changed = TRUE, sheet = "Site B")
  testthat::expect_identical(moved$fields$checkpoint$sheet, "Site B")
  testthat::expect_error(project_checkpoint(project, moved, input, tags, sheet = "Site A"), "sheet")
  # The first sheet is not, so checkpoints made before sheets were read still match
  first <- project_checkpoint(project, moved, input, tags, accept_changed = TRUE, sheet = "Archive")
  testthat::expect_named(first$fields$checkpoint, c("sha256", "tags"))
})

fixture_choice <- function(df = review_fixture(), row = 1L) {
  list(
    selector = list(original_row_id = row, chemical = "Mixture A"),
    action = "retain_unresolved",
    scope = "aggregate",
    conflict = "scope",
    reason = "No registry match",
    evidence_reference = "fixture:review",
    evidence_fingerprint = concert::identity_evidence_fingerprint(df, row)
  )
}

testthat::test_that("a durable decision is idempotent, rejects stale edits and reports changed evidence", {
  root <- withr::local_tempdir()
  df <- review_fixture()
  p <- local_project(root)
  v <- project_checkpoint(p, project_view(p), fixture_input(root), list(chemical = "Name"))
  other <- local_project(root, "another reviewer", FALSE)
  first <- project_decision(p, v, df, fixture_choice(), "request-1")
  competing <- project_decision(other, v, df, fixture_choice(df, 2L), "request-2")
  testthat::expect_identical(commit_project_event(p, first), 2L)
  testthat::expect_identical(commit_project_event(other, first), 2L)
  testthat::expect_error(commit_project_event(other, competing), "Stale")
  testthat::expect_error(
    commit_project_event(other, project_decision(other, v, df, fixture_choice(df, 2L), "request-1")),
    "reused"
  )
  latest <- project_view(other)
  testthat::expect_length(latest$records, 1L)
  replayed <- project_replay(latest, df)
  expected <- concert::apply_identity_decisions(list(resolution_state = df), list(fixture_choice()))
  testthat::expect_identical(replayed$resolution_state, expected$resolution_state)
  df$dtxsid_chemical[1] <- "DTXSID90000002"
  testthat::expect_error(project_decision(p, latest, df, fixture_choice(), "changed"), "evidence changed")
  testthat::expect_equal(nrow(project_replay(latest, df, "report")$identity_drift), 1L)
  testthat::expect_identical(project_view(p), latest)
})

testthat::test_that("explicit ledger exchange preserves history, catches divergent choices and never rewrites the input", {
  root <- withr::local_tempdir()
  input <- fixture_input(root)
  p <- local_project(root)
  df <- review_fixture()
  v <- project_checkpoint(p, project_view(p), input, list(chemical = "Name"))
  source <- file.path(root, "decisions.jsonl")
  a <- fixture_choice()
  b <- fixture_choice(row = 2L)
  changed <- a
  changed$reason <- "Different interpretation"
  drop <- list(selector = a$selector, action = "withdraw", reason = "incorrect")
  concert:::append_identity_ledger(source, list(a, drop, changed))
  lines <- readLines(source, encoding = "UTF-8")
  next_view <- import_project_decisions(p, v, df, source)
  testthat::expect_identical(next_view$records, lines)
  testthat::expect_identical(project_choices(next_view), concert:::read_identity_ledger(source))
  testthat::expect_identical(import_project_decisions(p, next_view, df, source), next_view)
  testthat::expect_error(export_project_decisions(p, source), "fresh")
  testthat::expect_identical(readLines(source, encoding = "UTF-8"), lines)

  fork <- file.path(root, "fork.jsonl")
  concert:::append_identity_ledger(fork, list(a, b))
  merged <- import_project_decisions(p, next_view, df, fork)
  testthat::expect_length(merged$records, 4L)
  testthat::expect_identical(project_choices(merged)[[1]]$reason, changed$reason)
  testthat::expect_identical(import_project_decisions(p, merged, df, fork), merged)
  conflict <- a
  conflict$reason <- "Independent edit"
  concert:::append_identity_ledger(fork, list(conflict))
  testthat::expect_error(import_project_decisions(p, merged, df, fork), "Conflicting")
  testthat::expect_identical(project_view(p), merged)

  copy <- file.path(root, "copy.jsonl")
  export_project_decisions(p, copy)
  testthat::expect_identical(readLines(copy), merged$records)
  testthat::expect_identical(concert:::read_identity_ledger(copy), project_choices(merged))
  event <- project_decision(p, merged, df, drop)
  commit_project_event(p, event)
  testthat::expect_length(project_choices(project_view(p)), 1L)
})

testthat::test_that("an invalid import commits no prefix and a portable list replays identically", {
  root <- withr::local_tempdir()
  p <- local_project(root)
  df <- review_fixture()
  v <- project_checkpoint(p, project_view(p), fixture_input(root), list(chemical = "Name"))
  a <- fixture_choice()
  b <- fixture_choice(row = 2L)
  bad <- b
  bad$evidence_fingerprint <- "changed"
  testthat::expect_error(import_project_decisions(p, v, df, list(a, bad)), "evidence changed")
  testthat::expect_identical(project_view(p), v)
  after <- import_project_decisions(p, v, df, list(a, b))
  testthat::expect_identical(
    project_replay(after, df)$resolution_state,
    concert::apply_identity_decisions(list(resolution_state = df), list(a, b))$resolution_state
  )
  testthat::expect_identical(import_project_decisions(p, after, df, list(a, b)), after)
})

testthat::test_that("reconfirmation requires the exact drift that the reviewer inspected", {
  root <- withr::local_tempdir()
  p <- local_project(root)
  df <- review_fixture()
  v <- project_checkpoint(p, project_view(p), fixture_input(root), list(chemical = "Name"))
  commit_project_event(p, project_decision(p, v, df, fixture_choice()))
  active <- project_view(p)
  df$dtxsid_chemical[1] <- "DTXSID90000002"
  drift <- project_replay(active, df, "report")$identity_drift
  changed <- df
  changed$dtxsid_chemical[1] <- "DTXSID90000003"
  testthat::expect_error(reconfirm_project_decision(p, active, changed, drift, "reviewed"), "changed")
  testthat::expect_error(reconfirm_project_decision(p, active, df, drift, " "), "note")
  event <- reconfirm_project_decision(p, active, df, drift, "checked current registry entry")
  commit_project_event(p, event)
  latest <- project_view(p)
  testthat::expect_length(latest$records, 2L)
  testthat::expect_identical(project_choices(latest)[[1]]$replaces, drift$recorded_fingerprint)
  testthat::expect_identical(project_choices(latest)[[1]]$recorded_by, "reviewer")
  testthat::expect_equal(NROW(project_replay(latest, df, "report")$identity_drift), 0L)
})

testthat::test_that("bad configuration cannot poison the next replay", {
  root <- withr::local_tempdir()
  p <- local_project(root)
  view <- project_checkpoint(p, project_view(p), fixture_input(root), list(chemical = "Name"))
  malformed <- list(
    list(flags = data.frame(original_row_id = 1L, row_flag = "FOLLOW-UP", row_flag_reason = "incomplete")),
    list(flags = data.frame(original_row_id = 1L, chemical = "Sample", row_flag = "unknown", row_flag_reason = "")),
    list(unit_map = list(from_unit = "invalid")),
    list(corrections = data.frame(pattern = "invalid")),
    list(media_map = data.frame(term = "invalid")),
    list(review_decision_evidence = list(schema_version = -1L)),
    list(review_overrides = function(df) df)
  )
  for (bad in malformed) {
    testthat::expect_error(save_project_fields(p, view, bad, "reject malformed setting"))
    testthat::expect_identical(project_view(p), view)
  }
  DBI::dbExecute(p$db, "UPDATE project SET settings='{}'")
  testthat::expect_error(project_view(p), "settings")
  testthat::expect_error(save_project_fields(p, view, list(flags = NULL), "bad settings"), "settings")
  testthat::expect_equal(scalar_sql(p$db, "SELECT COUNT(*) FROM events"), 1L)
})

interrupt_review <- function(path, prepared, when, marker) {
  source("inst/scripts/curation_project.R", local = TRUE)
  p <- open_curation_project(path, "samples.csv", "reviewer")
  on.exit(close_curation_project(p))
  if (when == "before") {
    head <- prepared$head
    hash <- event_checksum(head$revision + 1L, prepared$request, head$run, prepared$payload)
    DBI::dbExecute(p$db, "BEGIN IMMEDIATE")
    stage_choice(p$db, head, prepared$request, prepared$payload, hash)
  } else {
    commit_project_event(p, prepared)
  }
  stopifnot(file.create(marker))
  tools::pskill(Sys.getpid(), 9L)
}

testthat::test_that("crashing on either side of a local review commit never changes its scope or duplicates it", {
  testthat::skip_on_os("windows")
  root <- withr::local_tempdir()
  p <- local_project(root)
  base <- project_checkpoint(p, project_view(p), fixture_input(root), list(chemical = "Name"))
  decision <- project_decision(p, base, review_fixture(), fixture_choice(), "interrupted")
  stale <- project_decision(p, base, review_fixture(), fixture_choice(row = 2L), "different")
  for (when in c("before", "after")) {
    marker <- file.path(root, when)
    worker <- callr::r_bg(
      interrupt_review,
      list(p$path, decision, when, marker),
      user_profile = FALSE,
      supervise = TRUE
    )
    worker$wait(60000)
    if (worker$is_alive()) {
      worker$kill()
      stop("Interrupted writer failed to exit")
    }
    testthat::expect_true(file.exists(marker))
    testthat::expect_true(worker$get_exit_status() != 0L)
    if (when == "before") {
      testthat::expect_identical(project_view(p), base)
    }
  }
  reopened <- local_project(root, "second reviewer", FALSE)
  testthat::expect_identical(commit_project_event(reopened, decision), 2L)
  testthat::expect_error(commit_project_event(reopened, stale), "Stale")
  view <- project_view(reopened)
  testthat::expect_identical(project_view(p), view)
  testthat::expect_length(view$records, 1L)
  testthat::expect_identical(project_choices(view)[[1]]$selector$original_row_id, 1L)
  testthat::expect_identical(scalar_sql(p$db, "PRAGMA integrity_check"), "ok")
})
