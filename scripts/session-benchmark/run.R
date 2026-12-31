# Run under profile.py so memory and open, unlinked workbook files are sampled.
source("scripts/session-benchmark/session.R")

run_profile <- function(work, mode, rows, phase, cache = "rds", variant = NULL) {
  root <- normalizePath(work, mustWork = TRUE)
  log <- file.path(root, paste0(phase, ".tsv"))
  stopifnot(!file.exists(log), phase %in% c("cold", "warm", "append"))
  append <- if (phase == "append") 100L else 0L
  input <- file.path(root, "input.csv")
  write_session_input(input, rows, append)
  measure <- function(stage, expr) {
    stamp <- function(event) {
      cpu <- proc.time()
      cat(
        stage,
        event,
        sprintf("%.6f", as.numeric(Sys.time())),
        cpu[["user.self"]] + cpu[["sys.self"]],
        as.numeric(strsplit(grep("^VmRSS:", readLines("/proc/self/status"), value = TRUE), "[[:space:]]+")[[1]][2]) /
          1024,
        sep = "\t",
        file = log,
        append = TRUE
      )
      cat("\n", file = log, append = TRUE)
    }
    stamp("start")
    result <- force(expr)
    stamp("end")
    result
  }
  if (!is.null(variant)) {
    stopifnot(cache == "rds")
    source("scripts/session-benchmark/combined.R", local = TRUE)
    result <- combined_session(mode, input, root, measure, phase, variant)
  } else if (cache == "sqlite") {
    source("scripts/session-benchmark/sqlite.R", local = TRUE)
    db <- measure("lookup_open", open_trial_db(file.path(root, "lookup.sqlite"), "cache", create = phase == "cold"))
    result <- tryCatch(
      with_cache_trial(db, run_session(mode, input, root, measure)),
      finally = measure("lookup_close", DBI::dbDisconnect(db))
    )
  } else {
    stopifnot(cache == "rds")
    result <- run_session(mode, input, root, measure)
  }
  stopifnot(result$rows == rows + append, result$conflicts == (rows + append) %/% 20L, result$first_key == "00000001")
  if (phase == "warm") {
    control <- jsonlite::read_json(file.path(root, "cold.json"))
    stopifnot(
      result$lookups == 0L,
      identical(result$identity, control$identity),
      identical(result$audit, control$audit),
      identical(result$toxval, control$toxval)
    )
  }
  jsonlite::write_json(result, file.path(root, paste0(phase, ".json")), auto_unbox = TRUE)
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  run_profile(
    args[1],
    args[2],
    as.integer(args[3]),
    args[4],
    if (length(args) > 4) args[5] else "rds",
    if (length(args) > 5) args[6]
  )
}
