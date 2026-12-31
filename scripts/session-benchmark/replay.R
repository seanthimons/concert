# Re-run a trusted, frozen review benchmark with its copied response seed.
# The decisions script and original evidence are read-only inputs.
source("scripts/benchmark_curation.R")
source("scripts/session-benchmark/sqlite.R")

verify_iteration <- function(control, result, attached_view = NULL) {
  before <- readRDS(control)
  after <- readRDS(result)
  if (!is.null(attached_view)) {
    stopifnot(is.null(before$state$project_view), identical(after$state$project_view, attached_view))
    after$state$project_view <- NULL
  }
  report <- compare_curation_runs(before, after)
  stopifnot(identical(names(before), names(after)), identical(names(before$state), names(after$state)))
  outer <- setdiff(names(before), "state")
  fields <- setdiff(names(before$state), "parent_cache_path")
  changed <- fields[!vapply(fields, function(k) identical(before$state[[k]], after$state[[k]]), logical(1))]
  if (length(changed)) {
    stop("Changed review state: ", paste(changed, collapse = ", "))
  }
  stopifnot(identical(before[outer], after[outer]))
  report
}

replay_session <- function(
  decisions,
  seed,
  out,
  engine = c("rds", "sqlite"),
  formulations = NULL,
  cas = NULL,
  project = FALSE
) {
  engine <- match.arg(engine)
  stopifnot(!file.exists(out), dir.create(out, recursive = TRUE, mode = "0700"))
  out <- normalizePath(out)
  baseline <- file.path(seed, "iteration.rds")
  checksum <- benchmark_hash(baseline)
  benchmark_seed(out, seed)
  withr::local_options(list(
    concert.chemical_cache = out,
    concert.dsstox_install = FALSE,
    concert.candidate_evidence = "shadow",
    concert.name_ambiguity = "shadow",
    concert.identity_scope = "shadow",
    concert.cas_evidence = "shadow",
    concert.local_name_ties = "shadow",
    concert.cas_only = "shadow",
    concert.formulation_context = formulations,
    concert.cas_context = cas
  ))
  # Seed import is a one-time cost, separate from steady-state review.
  seed_seconds <- 0
  if (engine == "sqlite") {
    db <- open_trial_db(file.path(out, "lookup.sqlite"), "cache", TRUE)
    on.exit(DBI::dbDisconnect(db), add = TRUE)
    seed_seconds <- system.time(copy_lookup_seed(db, out))[["elapsed"]]
  }
  if (project) {
    # Import into a disposable sibling. Never write the original recipe,
    # checkpoint or lookup cache. Check every pre-existing field after replay.
    settings <- concert:::read_decisions(decisions)
    p <- open_curation_project(file.path(out, "local"), basename(settings$input_path), "fixture", TRUE)
    on.exit(close_curation_project(p), add = TRUE)
    before <- readRDS(baseline)$state
    view <- project_checkpoint(p, project_view(p), settings$input_path, settings$tag_map)
    if (NROW(settings$row_flags)) {
      import_project_flags(p, view, before, settings$row_flags)
      original <- normalizePath(decisions, mustWork = TRUE)
      decisions <- file.path(out, "decisions.R")
      writeLines(
        c(sprintf("sys.source(%s, envir = environment())", encodeString(original, quote = '"')), "row_flags <- NULL"),
        decisions
      )
    }
    rm(before)
    stopifnot(isTRUE(DBI::dbIsValid(p$db)))
  }
  marks <- new.env(parent = emptyenv())
  first <- function() {
    if (is.null(marks$first)) marks$first <- proc.time()
  }
  ns <- asNamespace("concert")
  invisible(trace("write_iteration_tables", where = ns, print = FALSE, exit = bquote(.(first)())))
  on.exit(untrace("write_iteration_tables", where = ns), add = TRUE)
  run <- function() {
    concert::curate_iterate(
      decisions,
      out_dir = file.path(out, "review"),
      output_path = file.path(out, "curated.xlsx"),
      group_review = TRUE,
      defer_pubchem = TRUE,
      defer_parents = TRUE,
      offline = FALSE
    )
  }
  invisible(gc())
  start <- proc.time()
  if (project) {
    ans <- with_curation_project(
      p,
      if (engine == "sqlite") with_lookup_store(db, run(), allow_bypass = FALSE) else run()
    )
  } else {
    ans <- if (engine == "sqlite") with_cache_trial(db, run()) else run()
  }
  elapsed <- proc.time() - start
  save_benchmark_result(ans, out)
  persisted <- proc.time() - start
  stopifnot(!is.null(marks$first), nrow(ans$recovery) == 0L)
  result <- data.frame(
    engine,
    first = (marks$first - start)[["elapsed"]],
    elapsed = elapsed[["elapsed"]],
    persisted = persisted[["elapsed"]],
    cpu = sum(persisted[1:2]),
    peak = curation_peak_mib(),
    seed_seconds,
    accepted = ans$accepted_identity_rows,
    pending = nrow(ans$pending),
    groups = length(unique(ans$pending$review_group)),
    recovery = nrow(ans$recovery)
  )
  if (engine == "sqlite") {
    stopifnot(scalar_sql(db, "PRAGMA integrity_check") == "ok", scalar_sql(db, "SELECT count(*) FROM answers") > 0)
  }
  check <- verify_iteration(baseline, file.path(out, "iteration.rds"), if (project) project_view(p))
  stopifnot(identical(checksum, benchmark_hash(baseline)))
  utils::write.csv(cbind(result, check), file.path(out, "timing.csv"), row.names = FALSE)
  cbind(result, check)
}
