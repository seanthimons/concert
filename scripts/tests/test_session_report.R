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
