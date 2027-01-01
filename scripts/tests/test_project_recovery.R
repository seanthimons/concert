source("scripts/session-benchmark/session.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)
source("inst/scripts/curation_snapshots.R", local = TRUE)

stop_during_search <- function(root, project, point) {
  source("scripts/session-benchmark/session.R", local = TRUE)
  source("inst/scripts/curation_project.R", local = TRUE)
  input <- file.path(root, "input.csv")
  stop_here <- function() {
    stopifnot(file.create(file.path(root, "killed")))
    tools::pskill(Sys.getpid(), 9L)
  }
  decode <- concert:::ctx_batch_rows
  decoded <- 0L
  testthat::local_mocked_bindings(
    ctx_batch_rows = function(response, queries) {
      decoded <<- decoded + 1L
      if (point == "third" && decoded == 3L) {
        stop_here()
      }
      decode(response, queries)
    },
    search_cas_columns = function(...) stop_here(),
    .package = "concert"
  )
  run <- function(cache = NULL) {
    tags <- if (point == "third") list(chemical = "Name") else list(chemical = "Name", casrn = "CASRN")
    state <- concert::stage_clean(concert::stage_ingest(input, tags, header_row = 1L))
    with_session_responses(root, concert::stage_curate(state, cache_dir = cache, postprocess_candidates = FALSE))
  }
  if (project) {
    p <- open_curation_project(file.path(root, "project"), "input.csv", "tester")
    on.exit(close_curation_project(p))
    with_curation_project(p, run())
  } else {
    run(file.path(root, "work"))
  }
}

crash_search <- function(root, project = TRUE, point = "third") {
  worker <- callr::r_bg(stop_during_search, list(root, project, point), user_profile = FALSE, supervise = TRUE)
  worker$wait(90000L)
  if (worker$is_alive()) {
    worker$kill()
    stop("Search did not exit")
  }
  if (!file.exists(file.path(root, "killed"))) {
    worker$get_result()
  }
  testthat::expect_true(worker$get_exit_status() != 0L)
  testthat::expect_true(file.exists(file.path(root, "killed")))
  stopifnot(unlink(file.path(root, "lookup"), recursive = TRUE) == 0L)
}

testthat::test_that("a killed exact search resumes only unanswered names from a verified backup", {
  testthat::skip_on_os("windows")
  root <- withr::local_tempdir()
  input <- file.path(root, "input.csv")
  write_session_input(input, 405L)
  p <- open_curation_project(file.path(root, "project"), "input.csv", "tester", TRUE)
  withr::defer(close_curation_project(p))
  crash_search(root)
  backup <- backup_curation_project(p, file.path(root, "backup"), archive = TRUE)
  restored <- restore_curation_project(backup$manifest, backup$sha256, file.path(root, "restored"), "tester")
  withr::defer(close_curation_project(restored))
  state <- concert::stage_clean(concert::stage_ingest(input, list(chemical = "Name"), header_row = 1L))
  run <- function(root) with_session_responses(root, concert::stage_curate(state, postprocess_candidates = FALSE))
  resumed <- with_curation_project(restored, run(root))
  control <- run(file.path(root, "cold"))
  testthat::expect_identical(control$lookups, 405L)
  testthat::expect_identical(resumed$lookups, 5L)
  testthat::expect_identical(resumed$resolution_state, control$resolution_state)
  testthat::expect_identical(resumed$consensus_summary, control$consensus_summary)
  testthat::expect_identical(resumed$search_failures, control$search_failures)
  testthat::expect_identical(project_view(restored)$head, project_view(p)$head)
})

testthat::test_that("an explicitly cached ordinary run keeps name evidence after a crash before CAS", {
  testthat::skip_on_os("windows")
  root <- withr::local_tempdir()
  input <- file.path(root, "input.csv")
  write_session_input(input, 40L)
  crash_search(root, FALSE, "cas")
  tags <- list(chemical = "Name", casrn = "CASRN")
  state <- concert::stage_clean(concert::stage_ingest(input, tags, header_row = 1L))
  run <- function(root, cache = NULL) {
    with_session_responses(
      root,
      concert::stage_curate(
        state,
        cache_dir = cache,
        postprocess_candidates = FALSE
      )
    )
  }
  resumed <- run(root, file.path(root, "work"))
  control <- run(file.path(root, "control"))
  testthat::expect_identical(resumed$lookups, control$lookups - 40L)
  testthat::expect_identical(resumed$resolution_state, control$resolution_state)
  testthat::expect_identical(resumed$consensus_summary, control$consensus_summary)
})

testthat::test_that("an old writer, another plan, and damaged evidence cannot displace committed answers", {
  root <- withr::local_tempdir()
  p <- open_curation_project(file.path(root, "local"), "input.csv", "tester", TRUE)
  withr::defer(close_curation_project(p))
  with_curation_project(p, {
    binding <- getOption("concert.local_project")
    start <- function(plan = "plan", reset = FALSE) {
      concert:::open_curation_checkpoint(plan, 3L, binding, reset = reset)
    }
    current <- start()
    old <- start()
    record <- function(checkpoint, name) {
      withr::with_options(
        list(concert.curation_checkpoint = checkpoint),
        concert:::checkpoint_answers("name", name, tibble::tibble(.query = name, answer = "confirmed"))
      )
    }
    record(current, "a")
    testthat::expect_error(record(old, "b"), "Stale search")
    testthat::expect_equal(binding$search_progress("plan")$confirmed, 1L)
    testthat::expect_null(start("different")$last)
    saved <- withr::with_options(
      list(concert.curation_checkpoint = start()),
      concert:::checkpoint_read("name", c("a", "b"))
    )
    testthat::expect_identical(saved$queried, "a")
    testthat::expect_identical(saved$rows$answer, "confirmed")
    reset <- start(reset = TRUE)
    testthat::expect_null(reset$last)
    testthat::expect_error(record(current, "b"), "Stale search")
    record(reset, "new")
    DBI::dbExecute(p$db, "UPDATE search_journal SET payload=X'00' WHERE seq=1")
    testthat::expect_error(start(), "checksum")
    testthat::expect_error(backup_curation_project(p, file.path(root, "bad")), "checksum")
  })
})
