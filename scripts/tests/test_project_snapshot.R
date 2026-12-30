source("scripts/tests/snapshot_fixture.R", local = TRUE)
source("inst/scripts/curation_snapshots.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)

testthat::test_that("current points only to verified completed snapshots for the same source and revision", {
  root <- withr::local_tempdir()
  data <- project_fixture(root)
  p <- data$project
  make <- function(id) do.call(prepare_project_snapshot, c(data, list(run_id = id)))
  testthat::expect_null(current_project_snapshot(p))
  testthat::expect_error(make("../outside"), "run")
  testthat::expect_error(make("initial"), "run")
  job <- make("first")
  late <- make("late")
  testthat::expect_null(current_project_snapshot(p))
  testthat::expect_identical(finish_project_snapshot(p, job), "advanced")
  testthat::expect_identical(finish_project_snapshot(p, job), "advanced")
  testthat::expect_identical(finish_project_snapshot(p, late), "reconcile")
  first <- current_project_snapshot(p)
  testthat::expect_identical(first$run_id, "first")
  testthat::expect_error(make("stale"), "Stale")
  data$iteration$state$project_view <- project_view(p)
  b <- make("second")
  edit <- save_project_fields(p, project_view(p), list(flags = NULL), "clear")
  testthat::expect_identical(finish_project_snapshot(p, b), "reconcile")
  testthat::expect_identical(current_project_snapshot(p), first)
  data$iteration$state$project_view <- edit
  lock <- jsonlite::read_json(data$lock)
  lock$versions$project <- project_stamp(edit)
  jsonlite::write_json(lock, data$lock, auto_unbox = TRUE)
  data$iteration$review_complete <- FALSE
  testthat::expect_identical(finish_project_snapshot(p, make("incomplete")), "reconcile")
  testthat::expect_identical(current_project_snapshot(p), first)
  data$iteration$review_complete <- TRUE
  data$iteration$state$input_path <- file.path(root, "other.csv")
  testthat::expect_error(make("wrong-source"), "source")
  testthat::expect_identical(current_project_snapshot(p), first)
  DBI::dbExecute(p$db, "UPDATE project SET run='initial'")
  testthat::expect_error(project_view(p), "history|pointer")
})

testthat::test_that("tampering with a prepared run, catalog or file cannot silently change the visible version", {
  root <- withr::local_tempdir()
  data <- project_fixture(root)
  p <- data$project
  job <- do.call(prepare_project_snapshot, c(data, list(run_id = "one")))
  changed <- job
  changed$plan$tables$rows$chemical[1] <- "wrong"
  testthat::expect_error(finish_project_snapshot(p, changed), "checksum|changed")
  testthat::expect_null(current_project_snapshot(p))
  testthat::expect_identical(finish_project_snapshot(p, job), "advanced")
  receipt <- current_project_snapshot(p)
  stopifnot(file.rename(receipt$path, paste0(receipt$path, ".preserved")))
  testthat::expect_error(current_project_snapshot(p), "Missing")
  stopifnot(file.copy(paste0(receipt$path, ".preserved"), receipt$path))
  stopifnot(Sys.chmod(receipt$path, "0600"))
  writeBin(as.raw(1L), receipt$path)
  stopifnot(Sys.chmod(receipt$path, "0400"))
  testthat::expect_error(current_project_snapshot(p), "checksum")
})

testthat::test_that("an old result cannot be attributed to a new revision by swapping the project view", {
  root <- withr::local_tempdir()
  data <- project_fixture(root)
  p <- data$project
  lock <- jsonlite::read_json(data$lock)
  lock$versions$project <- with_curation_project(p, getOption("concert.local_project")$stamp())
  jsonlite::write_json(lock, data$lock, auto_unbox = TRUE)
  data$iteration$state$project_view <- save_project_fields(p, project_view(p), list(flags = NULL), "update")
  testthat::expect_error(do.call(prepare_project_snapshot, c(data, list(run_id = "old"))), "lock")
  testthat::expect_equal(scalar_sql(p$db, "SELECT COUNT(*) FROM jobs"), 0L)
})

testthat::test_that("an interrupted publication can reconstruct the same job after reconnecting", {
  data <- project_fixture(withr::local_tempdir())
  p <- data$project
  job <- do.call(prepare_project_snapshot, c(data, list(run_id = "paused")))
  plan <- job$plan
  # The first process published the sealed file and exited before registration.
  receipt <- publish_snapshot(file.path(p$path, project_run_name("paused")), plan$runs$content_sha256, function(stage) {
    build_snapshot(stage, plan)
  })
  testthat::expect_null(current_project_snapshot(p))
  other <- open_curation_project(p$path, p$source, "second writer")
  withr::defer(close_curation_project(other))
  data$project <- other
  changed <- data
  changed$iteration$review_complete <- FALSE
  testthat::expect_error(do.call(prepare_project_snapshot, c(changed, list(run_id = "paused"))), "Conflicting")
  resumed <- do.call(prepare_project_snapshot, c(data, list(run_id = "paused")))
  testthat::expect_identical(finish_project_snapshot(other, resumed), "advanced")
  testthat::expect_identical(current_project_snapshot(p), receipt)
  testthat::expect_identical(scalar_sql(p$db, "SELECT COUNT(*) FROM jobs"), 1L)
})
