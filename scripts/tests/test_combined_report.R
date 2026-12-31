source("scripts/session-benchmark/summary.R", local = TRUE)
source("scripts/tests/session_report.R", local = TRUE)

testthat::test_that("the fivefold target and the cost of storage use separate matching controls", {
  root <- "docs/benchmarks/session-175"
  runs <- utils::read.csv(file.path(root, "runs.csv"))
  runs <- runs[runs$mode == "shiny" & runs$phase == "cold" & runs$rows == 100000L, ]
  runs$variant <- unname(c(release = "release", vectorized = "control", sqlite = "project", both = "indexed")[
    runs$variant
  ])
  ordinary <- runs[runs$variant == "release", ]
  ordinary$variant <- "ordinary"
  runs <- rbind(runs, ordinary)
  runs$total_s <- unname(c(release = 100, ordinary = 40, control = 19, project = 20, indexed = 21)[runs$variant])
  runs$first_s <- runs$total_s / 2
  runs$lookup_bytes <- 217L
  runs$project_bytes <- ifelse(runs$variant %in% c("project", "indexed"), 100L, 0L)
  runs$writer_setup_s <- 0
  result <- summarize_combined_runs(runs)
  testthat::expect_equal(result$total_speedup[result$variant == "ordinary"], 2.5)
  testthat::expect_equal(result$total_speedup[result$variant == "project"], 5)
  testthat::expect_equal(result$control_delta_s[result$variant == "ordinary"], 21)
  testthat::expect_equal(result$control_delta_s[result$variant == "indexed"], 2)
  testthat::expect_identical(result$meets_5x, result$total_s <= 20)
  testthat::expect_true(all(result$budget_s == 20))
  testthat::expect_error(summarize_combined_runs(runs[runs$variant != "ordinary", ]))
  testthat::expect_error(summarize_combined_runs(runs[runs$variant != "control", ]))
  testthat::expect_error(summarize_combined_runs(rbind(runs, runs[1, ])))
})

source("scripts/session-benchmark/project-report.R", local = TRUE)

testthat::test_that("browser timings require three complete visits on the specified backend", {
  folder <- withr::local_tempdir()
  file <- file.path(folder, "100000-project.json")
  page <- function(page) list(page = page, rows = 25L, frame_ms = page + 9.5)
  visit <- list(delivery_ms = 1200, first = page(0L), pages = lapply(c(1L, 10L, 39L, 2L, 0L), page))
  result <- list(version = "1.2", rows = 100000L, backend = "project", runs = rep(list(visit), 3L))
  read <- function(record) {
    jsonlite::write_json(record, file, auto_unbox = TRUE)
    read_browser_visits(folder, 100000L, "project")
  }
  report <- read(result)
  testthat::expect_equal(report$first_view_ms, rep(1209.5, 3))
  testthat::expect_equal(report$page_39_ms, rep(48.5, 3))
  testthat::expect_error(read(within(result, rows <- NULL)))
  testthat::expect_error(read(within(result, backend <- "ordinary")))
  testthat::expect_error(read(within(result, runs <- runs[1:2])))
  result$runs[[3]]$pages[[5]]$rows <- 24L
  testthat::expect_error(read(result))
})

testthat::test_that("a single edit keeps the padded key and a mismatched trial cannot enter the report", {
  folder <- withr::local_tempdir()
  trial <- file.path(folder, "100000", "edit-2")
  dir.create(trial, recursive = TRUE)
  edit <- data.frame(rows = 100000L, trial = 2L, target = "00000020", decisions = 1L, verified = TRUE)
  read <- function(record) {
    utils::write.csv(record, file.path(trial, "results.csv"), row.names = FALSE)
    read_project_trial(folder, 100000L, 2L, edit = TRUE)
  }
  testthat::expect_identical(read(edit), edit)
  testthat::expect_error(read(within(edit, decisions <- NULL)))
  testthat::expect_error(read(within(edit, trial <- 1L)))
  testthat::expect_error(read(within(edit, verified <- FALSE)))
  testthat::expect_error(read(rbind(edit, edit)))
})

project_results <- function(name, ...) {
  utils::read.csv(file.path("docs/benchmarks/session-119", paste0(name, ".csv")), ...)
}

testthat::test_that("all compact review copies retain the protected controls and their pending work", {
  original <- utils::read.csv("docs/benchmarks/session-175/replay.csv")
  replay <- project_results("replay")
  testthat::expect_equal(nrow(replay), 4L)
  testthat::expect_equal(nrow(merge(original, replay, by = names(replay))), nrow(original))
  copies <- project_results("backup-replay")
  testthat::expect_equal(nrow(copies), 6L)
  testthat::expect_true(all(table(copies$dataset, copies$trial) == 1L))
  testthat::expect_true(all(copies$verified & copies$status == "reconcile"))
  testthat::expect_true(all(copies$archived_bytes < copies$plain_bytes))
  testthat::expect_true(all(copies$plain_bytes > copies$duckdb_bytes + copies$sqlite_bytes))
  counts <- unique(replay[c("dataset", "accepted", "pending")])
  testthat::expect_equal(nrow(merge(copies, counts, by = c("dataset", "pending"))), nrow(copies))
  testthat::expect_equal(copies$rows, ifelse(copies$dataset == "janitor", 12138L, 29720L))
})

testthat::test_that("the published comparison includes every matched session and every export", {
  runs <- project_results("runs")
  stages <- project_results("stages")
  testthat::expect_equal(nrow(runs), 180L)
  testthat::expect_equal(nrow(stages), 1476L)
  testthat::expect_true(all(table(runs$mode, runs$rows, runs$variant, runs$trial, runs$phase) == 1L))
  expect_session_totals(runs, stages)
  testthat::expect_equal(runs$parts, ifelse(runs$mode == "shiny", 24L, 26L))
  testthat::expect_equal(runs$project_bytes > 0, runs$variant %in% c("project", "indexed"))
  testthat::expect_true(all(runs$lookup_bytes > 0 & runs$xlsx_bytes > 0 & runs$parquet_bytes > 0))
  testthat::expect_true(all(runs$writer_setup_s[runs$variant %in% c("release", "ordinary")] == 0))
  checks <- utils::read.csv("docs/benchmarks/session-175/checks.csv")
  testthat::expect_identical(project_results("checks"), checks)
  medians <- summarize_combined_runs(runs)
  testthat::expect_equal(nrow(medians), 60L)
  testthat::expect_true(all(medians$trials == 3L))
  testthat::expect_equal(medians, project_results("medians"))
})

testthat::test_that("the browser, backup and edit reports cover both sizes and all three trials", {
  browser <- project_results("browser")
  testthat::expect_equal(nrow(browser), 18L)
  testthat::expect_true(all(table(browser$rows, browser$variant, browser$visit) == 1L))
  testthat::expect_equal(browser$first_view_ms, browser$delivery_ms + browser$render_ms)
  pages <- browser[startsWith(names(browser), "page_")]
  testthat::expect_equal(ncol(pages), 5L)
  testthat::expect_true(all(pages > 0))
  storage <- project_results("storage")
  edits <- project_results("edits", colClasses = c(target = "character"))
  for (result in list(edits, storage)) {
    testthat::expect_equal(nrow(result), 6L)
    testthat::expect_true(all(table(result$rows, result$trial) == 1L))
    testthat::expect_true(all(result$verified))
  }
  testthat::expect_equal(storage$pending, storage$rows %/% 20L)
  testthat::expect_true(all(storage$status == "reconcile" & storage$restored_duckdb_bytes > 0))
  testthat::expect_true(all(
    storage$archived_bytes < storage$plain_bytes & storage$archived_bytes > storage$sqlite_bytes
  ))
  testthat::expect_true(all(edits$decisions == 1L & edits$target == "00000020"))
})

testthat::test_that("the recorded races and replays retain every reviewed decision", {
  races <- project_results("concurrency")
  testthat::expect_equal(races$trial, 1:3)
  testthat::expect_true(all(races$committed == 100 & races$stale == 100 & races$retries == 100))
  testthat::expect_true(all(races$verified & races$reader_revision == 1 & races$backup_revision == 51))
  testthat::expect_equal(races$final_revision, races$committed + 1L)
  reviews <- project_results("review-runs")
  testthat::expect_equal(nrow(reviews), 24L)
  testthat::expect_true(all(table(reviews$dataset, reviews$trial, reviews$variant) == 1L))
  testthat::expect_true(all(reviews$first <= reviews$elapsed & reviews$elapsed <= reviews$persisted))
  testthat::expect_equal(reviews$engine == "sqlite", reviews$variant == "indexed")
  expected <- project_results("replay")
  testthat::expect_equal(nrow(merge(reviews, expected, by = names(expected))), nrow(reviews))
})
