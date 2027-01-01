source("scripts/session-benchmark/session.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)

export_race <- function(reuse, iterate = FALSE) {
  root <- withr::local_tempdir()
  input <- file.path(root, "input.csv")
  write_session_input(input, 5L)
  tags <- list(chemical = "Name", casrn = "CASRN", result = "Result", unit = "Unit")
  p <- open_curation_project(file.path(root, "local"), basename(input), "first", TRUE)
  withr::defer(close_curation_project(p))
  other <- open_curation_project(p$path, p$source, "second")
  withr::defer(close_curation_project(other))
  start <- project_checkpoint(p, project_view(p), input, tags)
  out <- file.path(root, "exports")
  xlsx <- file.path(if (iterate && reuse) file.path(root, "custom") else out, "review.xlsx")
  lock <- file.path(out, "run_lock.json")
  mapping <- file.path(out, "mapping.csv")
  recipe <- file.path(root, "decisions.R")
  writeLines(
    c(
      paste("input_path <-", deparse(input)),
      paste("tag_map <-", paste(deparse(tags), collapse = " ")),
      "header_row <- 1L",
      "harmonize <- TRUE",
      'format <- "both"'
    ),
    recipe
  )
  files <- c(xlsx, file.path(dirname(xlsx), paste0("review_toxval.", c("csv", "parquet"))), if (iterate) mapping)
  run <- function(write = TRUE, destination = xlsx, check = FALSE) {
    if (iterate && write) {
      return(with_session_responses(
        root,
        with_curation_project(
          p,
          concert::curate_iterate(recipe, out, verbose = FALSE, output_path = destination, check_lock = check)
        )
      ))
    }
    with_session_responses(
      root,
      with_curation_project(
        p,
        concert::curate_headless(
          input,
          xlsx,
          tags,
          format = "both",
          header_row = 1L,
          harmonize = TRUE,
          postprocess_candidates = TRUE,
          verbose = FALSE,
          write_files = write
        )
      )
    )
  }
  testthat::expect_equal(nrow(run(FALSE)$row_data), 5L)
  testthat::expect_false(dir.exists(out))
  if (reuse) {
    if (iterate) {
      run(destination = NULL)
    }
    run()
  }
  checksum <- function() unname(tools::md5sum(files[file.exists(files)]))
  before <- checksum()
  writer <- function(sheets, path) {
    writexl::write_xlsx(sheets, path)
    flags <- data.frame(
      original_row_id = 1L,
      chemical = "Analyte 0001",
      casrn = session_vocabulary(1L)$casrn,
      row_flag = "BAD",
      row_flag_reason = "other review"
    )
    save_project_fields(other, project_view(other), list(flags = flags), "concurrent flag")
  }
  withr::with_options(list(concert.xlsx_writer = writer), {
    testthat::expect_error(run(), "Stale project")
  })
  testthat::expect_identical(project_view(p)$head$revision, start$head$revision + 1L)
  testthat::expect_identical(checksum(), before)
  if (iterate) {
    testthat::expect_false(file.exists(lock))
    testthat::expect_true(file.exists(file.path(out, "status.md")))
    # The workbook and both flat exports are complete before the mapping.
    interrupt <- function() {
      testthat::local_mocked_bindings(
        mapping_table = function(...) stop("interrupted before mapping"),
        .package = "concert"
      )
      run()
    }
    testthat::expect_error(interrupt(), "interrupted before mapping")
    testthat::expect_identical(checksum(), before)
    testthat::expect_false(file.exists(lock))
  }
  result <- run()
  if (iterate) {
    testthat::expect_true(result$done)
    testthat::expect_true(jsonlite::read_json(lock)$done)
    testthat::expect_identical(utils::read.csv(mapping)$row_flag[1], "BAD")
    testthat::expect_true(run(check = TRUE)$current)
    # A previous default workbook can still exist beside the new mapping.
    # Checking its path must not certify it with the custom workbook's lock.
    if (reuse) {
      old <- readxl::read_xlsx(file.path(out, "curated.xlsx"), sheet = "Curated Data")
      testthat::expect_true(is.na(old$row_flag[1]))
      testthat::expect_false(run(destination = NULL, check = TRUE)$current)
    }
    result <- list(row_data = result$state$resolution_state, data = result$state$toxval_output)
  }
  testthat::expect_true(all(file.exists(files)))
  testthat::expect_identical(result$row_data$row_flag[1], "BAD")
  testthat::expect_identical(readxl::read_xlsx(xlsx, sheet = "Curated Data")$row_flag[1], "BAD")
  testthat::expect_equal(arrow::read_parquet(files[3]), result$data, ignore_attr = TRUE)
  testthat::expect_equal(nrow(utils::read.csv(files[2])), nrow(result$data))
}

testthat::test_that("a concurrent review during one-shot export leaves every final file untouched", {
  export_race(FALSE)
  export_race(TRUE)
})

testthat::test_that("a failed promotion restores the whole preceding set", {
  root <- withr::local_tempdir()
  stage <- concert:::project_stage_dir(root)
  final <- file.path(root, c("first", "second", "missing/last"))
  staged <- file.path(stage, basename(final))
  for (path in final[1:2]) {
    writeLines("old", path)
  }
  for (path in staged) {
    writeLines("next", path)
  }
  testthat::expect_error(suppressWarnings(concert:::promote_project_files(staged, final)), "publish")
  testthat::expect_identical(unname(vapply(final[1:2], readLines, character(1))), rep("old", 2L))
  testthat::expect_true(all(file.exists(staged)))
})


testthat::test_that("a stale or interrupted iteration keeps the previous set and withholds completion", {
  export_race(FALSE, TRUE)
  export_race(TRUE, TRUE)
})

kill_project_publisher <- function(out, xlsx, stop_after) {
  source("inst/scripts/curation_project.R", local = TRUE)
  release <- project_output_lease(out)
  on.exit(release())
  files <- concert:::iteration_files(out, xlsx, TRUE, "both")
  stage <- concert:::project_stage_dir(dirname(xlsx))
  report <- concert:::project_stage_dir(out)
  staged <- file.path(c(rep(stage, 3L), report, report), basename(files))
  for (path in staged) {
    writeLines("new", path)
  }
  move <- concert:::move_project_file
  testthat::local_mocked_bindings(
    move_project_file = function(from, to) {
      move(from, to)
      if (identical(to, files[stop_after])) tools::pskill(Sys.getpid(), 9L)
    },
    .package = "concert"
  )
  concert:::promote_project_files(staged, files, file.path(out, ".concert-publishing.json"))
}

testthat::test_that("killing a publisher before or after the last rename leaves one recoverable generation", {
  testthat::skip_on_os("windows")
  root <- withr::local_tempdir()
  for (stop_after in c(1L, 4L, 5L)) {
    out <- file.path(root, paste0("run-", stop_after))
    stopifnot(dir.create(out))
    xlsx <- file.path(root, "external.xlsx")
    files <- concert:::iteration_files(out, xlsx, TRUE, "both")
    for (path in files[1:4]) {
      writeLines("previous", path)
    }
    worker <- callr::r_bg(kill_project_publisher, list(out, xlsx, stop_after), user_profile = FALSE, supervise = TRUE)
    worker$wait(30000L)
    if (worker$is_alive()) {
      worker$kill()
      stop("Publisher failed to exit")
    }
    testthat::expect_true(worker$get_exit_status() != 0L)
    testthat::expect_true(file.exists(file.path(out, ".concert-publishing.json")))
    testthat::expect_identical(file.exists(files), seq_along(files) <= stop_after)
    release <- project_output_lease(out)
    testthat::expect_error(project_output_lease(out), "busy")
    testthat::expect_error(concert:::recover_project_export(out, xlsx, TRUE, "csv"), "original output")
    concert:::recover_project_export(out, xlsx, TRUE, "both")
    release()
    testthat::expect_identical(file.exists(files[5]), stop_after == 5L)
    expected <- if (stop_after == 5L) "new" else "previous"
    testthat::expect_identical(unname(vapply(files[1:4], readLines, character(1))), rep(expected, 4L))
  }
})
