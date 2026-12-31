# Combine only complete, independently checked triples from profile.py.
# No paths, chemical data, package logs or test fixtures enter these reports.
session_phase <- function(root, mode, rows, variant, trial, phase) {
  directory <- file.path(root, paste(mode, rows, variant, trial, sep = "-"))
  path <- function(extension) file.path(directory, paste0(phase, extension))
  if (!file.exists(path(".verified.json"))) {
    stop("Unverified phase: ", directory, "/", phase)
  }
  receipt <- jsonlite::read_json(path(".verified.json"))
  result <- jsonlite::read_json(path(".json"))
  stages <- utils::read.csv(path(".csv"))
  samples <- utils::read.csv(path(".samples"), header = FALSE, col.names = c("time", "rss", "disk", "wal"))
  workflow <- c(
    "upload",
    if (mode == "shiny") c("tag", "preflight"),
    "clean",
    "curate",
    "review",
    "harmonize",
    "export"
  )
  if (variant %in% c("project", "indexed")) {
    workflow <- c("project_open", workflow, "project_close")
  }
  if (variant %in% c("sqlite", "both", "indexed")) {
    workflow <- c("lookup_open", workflow, "lookup_close")
  }
  added <- if (phase == "append") 100L else 0L
  stopifnot(
    identical(stages$stage, workflow),
    all(stages$status == "ok"),
    all(stages$mode == mode),
    all(stages$rows == rows),
    all(stages$phase == phase),
    all(stages$elapsed >= 0),
    all(stages$cpu >= 0),
    nrow(samples) > 0,
    result$rows == rows + added,
    result$conflicts == result$rows %/% 20L,
    result$first_key == "00000001",
    result$lookups == switch(phase, cold = 3950L, warm = 0L, append = 395L),
    receipt$xlsx_bytes > 0L,
    receipt$parquet_bytes > 0L
  )
  if (mode == "shiny") {
    stopifnot(result$groups == 1000L + added, result$page == 25L)
  }
  hashes <- c(result$identity, result$audit, result$toxval, receipt$parquet_sha256)
  stopifnot(length(hashes) == 4L, all(grepl("^[0-9a-f]{64}$", hashes)))
  before <- seq_len(match("review", workflow))
  summary <- data.frame(
    mode,
    rows,
    variant,
    trial,
    phase,
    records = result$rows,
    lookup_keys = result$lookups,
    first_s = round(sum(stages$elapsed[before]), 3),
    first_cpu_s = round(sum(stages$cpu[before]), 3),
    total_s = round(sum(stages$elapsed), 3),
    total_cpu_s = round(sum(stages$cpu), 3),
    process_s = round(diff(range(samples$time)), 3),
    # The parity digests run after export, before any SQLite disconnect.
    through_review_mib = max(stages$rss_mib[before]),
    through_export_mib = max(stages$rss_mib[seq_len(match("export", workflow))]),
    rss_mib = round(max(stages$rss_mib, samples$rss), 2),
    disk_mib = round(max(stages$disk_mib, samples$disk), 2),
    wal_bytes = max(samples$wal),
    xlsx_bytes = receipt$xlsx_bytes,
    parquet_bytes = receipt$parquet_bytes
  )
  parity <- data.frame(
    mode,
    rows,
    phase,
    identity = result$identity,
    audit = result$audit,
    toxval = result$toxval,
    exported = receipt$parquet_sha256
  )
  list(summary = summary, stages = cbind(variant, trial, stages), parity = parity)
}

# Compare the medians of whole runs. Summing stage medians can mix trials.
summarize_session_runs <- function(runs) {
  saved <- function(values, variant) {
    baseline <- values[variant == "release"]
    stopifnot(length(baseline) == 1L, baseline > 0)
    round(100 * (1 - values / baseline), 2)
  }
  runs |>
    dplyr::summarise(
      trials = dplyr::n(),
      first_s = stats::median(first_s),
      first_cpu_s = stats::median(first_cpu_s),
      min_s = min(total_s),
      max_s = max(total_s),
      total_s = stats::median(total_s),
      total_cpu_s = stats::median(total_cpu_s),
      through_review_mib = max(through_review_mib),
      through_export_mib = max(through_export_mib),
      peak_rss_mib = max(rss_mib),
      peak_disk_mib = max(disk_mib),
      peak_wal_bytes = max(wal_bytes),
      .by = c(mode, rows, variant, phase)
    ) |>
    dplyr::mutate(
      first_saved_pct = saved(first_s, variant),
      total_saved_pct = saved(total_s, variant),
      cpu_saved_pct = saved(total_cpu_s, variant),
      .by = c(mode, rows, phase)
    )
}

# Report the release target separately from the incremental cost of local
# storage. Require matched variants for each trial, including the RDS control.
combined_variants <- c("release", "ordinary", "control", "project", "indexed")

summarize_combined_runs <- function(runs) {
  groups <- c("mode", "rows", "phase", "trial")
  stopifnot(
    nrow(runs) > 0L,
    all(runs$variant %in% combined_variants),
    !anyDuplicated(runs[c(groups, "variant")]),
    nrow(runs) == length(combined_variants) * nrow(unique(runs[groups])),
    all(runs$total_s > 0 & runs$first_s > 0)
  )
  extra <- dplyr::summarise(
    runs,
    project_bytes = max(project_bytes),
    lookup_bytes = max(lookup_bytes),
    writer_setup_s = stats::median(writer_setup_s),
    .by = c(mode, rows, variant, phase)
  )
  summarize_session_runs(runs) |>
    dplyr::left_join(extra, by = c("mode", "rows", "variant", "phase"), relationship = "one-to-one") |>
    dplyr::mutate(
      first_speedup = first_s[variant == "release"] / first_s,
      total_speedup = total_s[variant == "release"] / total_s,
      budget_s = total_s[variant == "release"] / 5,
      meets_5x = total_s <= budget_s,
      control_delta_s = total_s - total_s[variant == "control"],
      .by = c(mode, rows, phase)
    )
}

session_summary <- function(root, sizes = c(100000L, 1000000L), trials = 1:3, combined = FALSE) {
  grid <- expand.grid(
    mode = c("headless", "shiny"),
    rows = sizes,
    variant = if (combined) {
      combined_variants
    } else {
      c("release", "sqlite", "vectorized", "both")
    },
    trial = trials,
    phase = c("cold", "warm", "append"),
    stringsAsFactors = FALSE
  )
  if (!combined) {
    grid <- grid[grid$mode == "shiny" | grid$variant %in% c("release", "sqlite"), ]
  }
  measurements <- lapply(seq_len(nrow(grid)), function(i) do.call(session_phase, c(list(root), as.list(grid[i, ]))))
  collect <- function(name) do.call(rbind, lapply(measurements, "[[", name))
  checks <- unique(collect("parity"))
  # A mode-specific source label is retained in the release ToxVal export.
  # Require full equality within mode and common identities/audits across modes.
  if (
    anyDuplicated(checks[c("mode", "rows", "phase")]) ||
      anyDuplicated(unique(checks[c("rows", "phase", "identity", "audit")])[c("rows", "phase")])
  ) {
    stop("Release parity failed")
  }
  cold <- checks[checks$phase == "cold", setdiff(names(checks), "phase")]
  warm <- checks[checks$phase == "warm", names(cold)]
  if (!identical(as.list(cold), as.list(warm))) {
    stop("Warm replay changed")
  }
  runs <- collect("summary")
  if (combined) {
    received <- lapply(seq_len(nrow(runs)), function(i) {
      r <- runs[i, ]
      path <- file.path(root, paste(r$mode, r$rows, r$variant, r$trial, sep = "-"), paste0(r$phase, ".checked.json"))
      receipt <- jsonlite::read_json(path)
      stopifnot(
        isTRUE(all.equal(receipt$seconds, r$total_s)),
        receipt$parts == if (r$mode == "shiny") 24L else 26L,
        (receipt$project_bytes > 0) == (r$variant %in% c("project", "indexed")),
        receipt$lookup_bytes > 0
      )
      result <- jsonlite::read_json(file.path(
        root,
        paste(r$mode, r$rows, r$variant, r$trial, sep = "-"),
        paste0(r$phase, ".json")
      ))
      if (r$variant != "release") {
        stopifnot(identical(result$streamed, r$variant != "ordinary"))
      }
      data.frame(
        receipt[c("parts", "project_bytes", "lookup_bytes")],
        writer_setup_s = if (r$variant == "release") 0 else result$writer_setup_s
      )
    })
    runs <- cbind(runs, do.call(rbind, received))
  }
  medians <- if (combined) summarize_combined_runs(runs) else summarize_session_runs(runs)
  list(runs = runs, stages = collect("stages"), checks = checks, medians = medians)
}

# The final append export remains on disk. Check every column against the
# other workflow and recompute both sets of source-dependent hashes.
compare_session_exports <- function(root, rows) {
  load_table <- function(mode) {
    directory <- file.path(root, paste(mode, rows, "release", 1L, sep = "-"))
    path <- file.path(directory, "session_toxval.parquet")
    receipt <- jsonlite::read_json(file.path(directory, "append.verified.json"))
    stopifnot(identical(digest::digest(file = path, algo = "sha256"), receipt$parquet_sha256))
    arrow::read_parquet(path, as_data_frame = FALSE)
  }
  batch <- function(data, start, label) {
    df <- as.data.frame(data$Slice(start, min(50000L, nrow(data) - start)))
    stopifnot(all(df$source == label), identical(df$source_hash, concert:::generate_source_hash(df)))
    df[setdiff(names(df), c("source", "source_hash"))]
  }
  headless <- load_table("headless")
  shiny <- load_table("shiny")
  stopifnot(
    nrow(headless) == rows + 100L,
    identical(dim(headless), dim(shiny)),
    identical(names(headless), names(shiny)),
    all(c("source", "source_hash") %in% names(headless))
  )
  for (offset in seq.int(0L, nrow(headless) - 1L, by = 50000L)) {
    stopifnot(identical(batch(headless, offset, "input"), batch(shiny, offset, "input.csv")))
  }
  invisible(TRUE)
}

write_session_report <- function(root, out, sizes = c(100000L, 1000000L), trials = 1:3, combined = FALSE) {
  result <- session_summary(root, sizes, trials, combined)
  if (combined) {
    # The combined runner checks each file before removing the temporary
    # exports. Compare all retained digests with the pinned release too.
    reference <- utils::read.csv("docs/benchmarks/session-175/checks.csv")
    expected <- reference[reference$rows %in% sizes, ]
    stopifnot(
      nrow(expected) == nrow(result$checks),
      nrow(merge(expected, result$checks, by = names(expected))) == nrow(expected)
    )
  } else {
    for (n in sizes) {
      compare_session_exports(root, n)
    }
  }
  stopifnot(dir.create(out, recursive = TRUE))
  for (name in names(result)) {
    utils::write.csv(result[[name]], file.path(out, paste0(name, ".csv")), row.names = FALSE)
  }
  invisible(result)
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  stopifnot(length(args) == 2L || (length(args) == 3L && args[3] == "--combined"))
  write_session_report(args[1], args[2], combined = length(args) == 3L)
}
