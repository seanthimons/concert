source("scripts/session-benchmark/summary.R", local = TRUE)

testthat::test_that("the fivefold target and the cost of storage use separate matching controls", {
  root <- "docs/benchmarks/session-175"
  runs <- utils::read.csv(file.path(root, "runs.csv"))
  runs <- runs[runs$mode == "shiny" & runs$phase == "cold" & runs$rows == 100000L, ]
  runs$variant <- unname(c(release = "release", vectorized = "control", sqlite = "project", both = "indexed")[
    runs$variant
  ])
  runs$total_s <- unname(c(release = 100, control = 19, project = 20, indexed = 21)[runs$variant])
  runs$first_s <- runs$total_s / 2
  runs$lookup_bytes <- 217L
  runs$project_bytes <- ifelse(runs$variant %in% c("project", "indexed"), 100L, 0L)
  runs$writer_setup_s <- 0
  result <- summarize_combined_runs(runs)
  testthat::expect_equal(result$total_speedup[result$variant == "project"], 5)
  testthat::expect_equal(result$control_delta_s[result$variant == "indexed"], 2)
  testthat::expect_identical(result$meets_5x, result$total_s <= 20)
  testthat::expect_true(all(result$budget_s == 20))
  testthat::expect_error(summarize_combined_runs(runs[runs$variant != "control", ]))
  testthat::expect_error(summarize_combined_runs(rbind(runs, runs[1, ])))
})
