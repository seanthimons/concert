source("scripts/session-benchmark/session.R", local = TRUE)
source("inst/scripts/curation_project.R", local = TRUE)

export_race <- function(reuse) {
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
  xlsx <- file.path(out, "review.xlsx")
  files <- c(xlsx, file.path(out, paste0("review_toxval.", c("csv", "parquet"))))
  run <- function(write = TRUE) {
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
  result <- run()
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
