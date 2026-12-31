# Verify both published experiments independently of the per-run receipts.
expect_session_totals <- function(runs, stages) {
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
}
