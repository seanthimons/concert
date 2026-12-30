source("scripts/session-benchmark/summary.R", local = TRUE)

testthat::test_that("time savings use the matching release median and peaks include the slow outlier", {
  runs <- data.frame(
    mode = "shiny",
    rows = 100000L,
    variant = rep(c("both", "release"), each = 3L),
    phase = "cold",
    first_s = c(3, 2, 10, 9, 6, 4),
    first_cpu_s = 1,
    total_s = c(12, 9, 200, 10, 11, 9),
    total_cpu_s = c(6, 5, 8, 10, 9, 8),
    through_review_mib = c(1, 1, 7, 3, 3, 4),
    through_export_mib = c(2, 3, 15, 7, 4, 5),
    rss_mib = c(3, 4, 50, 7, 6, 5),
    disk_mib = 80,
    wal_bytes = 100L
  )
  warm <- transform(runs, phase = "warm", total_s = 10)
  out <- summarize_session_runs(rbind(runs, warm))
  cold <- out[out$variant == "both" & out$phase == "cold", ]
  testthat::expect_equal(nrow(out), 4L)
  testthat::expect_equal(cold$trials, 3L)
  testthat::expect_equal(cold$first_saved_pct, 50)
  testthat::expect_equal(cold$total_saved_pct, -20)
  testthat::expect_equal(cold$cpu_saved_pct, 33.33)
  testthat::expect_equal(c(cold$min_s, cold$total_s, cold$max_s), c(9, 12, 200))
  testthat::expect_equal(c(cold$through_review_mib, cold$through_export_mib, cold$peak_rss_mib), c(7, 15, 50))
  testthat::expect_true(all(out$total_saved_pct[out$phase == "warm" | out$variant == "release"] == 0))
})

published_results <- function(name) {
  utils::read.csv(file.path("docs", "benchmarks", "session-175", paste0(name, ".csv")))
}

testthat::test_that("published stages reproduce the matched session times, medians and savings", {
  runs <- published_results("runs")
  stages <- published_results("stages")
  testthat::expect_equal(nrow(runs), 108L)
  testthat::expect_equal(nrow(stages), 900L)
  testthat::expect_true(all(stages$status == "ok"))
  testthat::expect_equal(anyDuplicated(runs[c("mode", "rows", "variant", "trial", "phase")]), 0L)
  testthat::expect_equal(runs$records, runs$rows + 100L * (runs$phase == "append"))
  lookup <- c(cold = 3950L, warm = 0L, append = 395L)
  testthat::expect_equal(runs$lookup_keys, unname(lookup[runs$phase]))
  totals <- dplyr::summarise(
    stages,
    first_s = cumsum(elapsed)[stage == "review"],
    first_cpu_s = cumsum(cpu)[stage == "review"],
    total_s = sum(elapsed),
    total_cpu_s = sum(cpu),
    through_review_mib = cummax(rss_mib)[stage == "review"],
    through_export_mib = cummax(rss_mib)[stage == "export"],
    .by = c(mode, rows, variant, trial, phase)
  )
  testthat::expect_equal(totals, runs[names(totals)])
  medians <- summarize_session_runs(runs)
  testthat::expect_equal(nrow(medians), 36L)
  testthat::expect_true(all(medians$trials == 3L))
  testthat::expect_equal(medians, published_results("medians"))
})

testthat::test_that("published replay, storage and recovery records agree with the controls", {
  checks <- published_results("checks")
  testthat::expect_equal(nrow(checks), 12L)
  testthat::expect_true(all(table(checks$mode, checks$rows, checks$phase) == 1L))
  repeated <- checks[checks$phase != "append", setdiff(names(checks), "phase")]
  testthat::expect_equal(nrow(unique(repeated)), 4L)
  testthat::expect_equal(nrow(unique(checks[c("rows", "phase", "identity", "audit")])), 6L)
  replay <- published_results("replay")
  testthat::expect_equal(nrow(replay), 12L)
  testthat::expect_true(all(replay$cleaning_identical))
  deltas <- c("added", "lost", "reassigned", "evidence_cells_lost", "evidence_fields_changed", "recovery", "queries")
  testthat::expect_true(all(replay[deltas] == 0L))
  snapshots <- published_results("snapshots")
  testthat::expect_equal(nrow(snapshots), 12L)
  testthat::expect_true(all(snapshots$parity & snapshots$drift == 0L & snapshots$recovery == 0L))
  pinned <- unique(replay[c("dataset", "accepted", "pending")])
  testthat::expect_equal(nrow(pinned), 2L)
  copies <- snapshots[snapshots$dataset %in% pinned$dataset, names(pinned)]
  testthat::expect_equal(nrow(copies), 6L)
  testthat::expect_equal(as.list(unique(copies)), as.list(pinned))
  races <- published_results("concurrency")
  testthat::expect_equal(nrow(races), 3L)
  testthat::expect_true(all(races$won == 1L & races$stale == 1L & races$durable == 102L & races$restored))
})
