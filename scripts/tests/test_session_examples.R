# Execute the curation skill's SQL in a fresh connection against two runs.
source("inst/scripts/curation_snapshots.R", local = TRUE)
source("scripts/tests/snapshot_fixture.R")

testthat::test_that("documented SQL opens only published snapshots and explains the changes", {
  skill <- readLines("inst/skills/concert-curate/SKILL.md")
  first <- match("```sql", skill)
  last <- min(which(skill == "```" & seq_along(skill) > first))
  sql <- trimws(strsplit(paste(skill[(first + 1L):(last - 1L)], collapse = "\n"), ";", fixed = TRUE)[[1]])

  root <- withr::local_tempdir()
  withr::local_dir(root)
  dir.create("output")
  old <- do.call(write_run_snapshot, fixture_snapshot("output", "run-a"))
  data <- fixture_snapshot("output", "run-b", c("00004", "00001", "00002"))
  data$iteration$state$resolution_state$consensus_status[3] <- "manual"
  new <- do.call(write_run_snapshot, data)
  reference <- compare_snapshots(old$path, new$path)
  db <- analytical_db()
  withr::defer(DBI::dbDisconnect(db, shutdown = TRUE))
  for (attach in sql[1:2]) {
    DBI::dbExecute(db, attach)
  }
  answers <- lapply(sql[-(1:2)], function(query) DBI::dbGetQuery(db, query))
  testthat::expect_identical(answers[[1]]$run_id, "run-b")
  testthat::expect_identical(jsonlite::parse_json(answers[[1]]$run_lock)$versions$dsstox, "fixture")
  testthat::expect_identical(answers[[2]]$dtxsid, "DTXSID777")
  testthat::expect_true("chemical" %in% answers[[3]]$field)
  testthat::expect_identical(answers[[4]]$row_flag, "FOLLOW-UP")
  testthat::expect_identical(answers[[5]]$source_key, "00001")
  testthat::expect_equal(nrow(answers[[6]]), 0L)
  testthat::expect_equal(nrow(answers[[7]]), 0L)
  testthat::expect_identical(answers[[8]], reference)
})
