# Source from a fresh R session with the build being evaluated installed.
# One process per measurement keeps Linux process high-water marks comparable.
curation_peak_mib <- function() {
  if (!file.exists("/proc/self/status")) {
    return(NA_real_)
  }
  hwm <- grep("^VmHWM:", readLines("/proc/self/status"), value = TRUE)
  if (length(hwm)) as.numeric(strsplit(trimws(hwm), "[[:space:]]+")[[1]][2]) / 1024 else NA_real_
}

compare_curation_runs <- function(previous, current) {
  before <- previous$state$resolution_state
  after <- current$state$resolution_state
  old <- previous$state$accepted_identity_state$accepted_dtxsid
  new <- current$state$accepted_identity_state$accepted_dtxsid
  lineage <- intersect(c("id", "original_row_id", "synonym_index"), names(before))
  aligned <- identical(previous$state$clean_data, current$state$clean_data) &&
    nrow(before) == nrow(after) &&
    all(lineage %in% names(after)) &&
    all(vapply(lineage, function(k) identical(before[[k]], after[[k]]), logical(1)))
  # Refuse positional comparisons when a split, removal or reorder shifted rows.
  if (!aligned) {
    stop("Inputs or row lineage changed. Inspect cleaning before comparing identities.")
  }
  fields <- grep(
    "(^dtxsid(_|$)|dtxsid_candidate|parent_dtxsid_|_query_details$|^pubchem_cid_candidates$)",
    names(before),
    value = TRUE
  )
  present <- function(x) !is.na(x) & nzchar(x)
  losses <- vapply(
    fields,
    function(k) {
      x <- before[[k]]
      y <- if (k %in% names(after)) after[[k]] else rep(NA_character_, length(x))
      sum(present(x) & !present(y))
    },
    integer(1)
  )
  data.frame(
    cleaning_identical = identical(previous$state$cleaning_result, current$state$cleaning_result),
    added = sum(!present(old) & present(new)),
    lost = sum(present(old) & !present(new)),
    reassigned = sum(present(old) & present(new) & old != new),
    evidence_cells_lost = sum(losses),
    evidence_fields_changed = sum(!vapply(fields, function(k) identical(before[[k]], after[[k]]), logical(1)))
  )
}

# Keep the working cache writable and private, including in child processes.
# Only unchanged, byte-verified seed files are shared after a successful run.
benchmark_hash <- function(paths) {
  vapply(paths, function(path) digest::digest(file = path, algo = "sha256"), character(1), USE.NAMES = FALSE)
}

benchmark_pool <- function(shared) file.path(dirname(dirname(shared)), ".benchmark-references")

benchmark_seed <- function(shared, seed) {
  if (is.null(seed)) {
    return(NULL)
  }
  src <- file.path(seed, "chemicals-v1")
  files <- list.files(src, pattern = "[.]rds$", recursive = TRUE)
  paths <- file.path(src, files)
  index <- file.path(seed, "seed.rds")
  if (file.exists(index)) {
    refs <- readRDS(index)
    if (!all(grepl("^[0-9a-f]{64}$", refs$sha256))) {
      stop("Invalid seed reference.")
    }
    stored <- file.path(benchmark_pool(seed), refs$sha256)
    if (!all(benchmark_hash(stored) == refs$sha256)) {
      stop("Seed checksum mismatch.")
    }
    files <- c(files, refs$file)
    paths <- c(paths, stored)
  }
  if (!length(files) || anyDuplicated(files) || !all(grepl("^([a-zA-Z0-9_-]+/)?[a-zA-Z0-9_-]+[.]rds$", files))) {
    stop("Missing or invalid response cache.")
  }
  targets <- file.path(shared, "chemicals-v1", files)
  for (dir in unique(dirname(targets))) {
    dir.create(dir, recursive = TRUE, mode = "0700", showWarnings = FALSE)
  }
  hashes <- benchmark_hash(paths)
  if (!all(file.copy(paths, targets)) || !all(benchmark_hash(targets) == hashes)) {
    stop("Cannot copy response cache.")
  }
  data.frame(file = files, sha256 = hashes)
}

compact_benchmark_seed <- function(shared, seed) {
  if (is.null(seed)) {
    return(invisible(NULL))
  }
  paths <- file.path(shared, "chemicals-v1", seed$file)
  same <- which(file.exists(paths))
  keep <- same[benchmark_hash(paths[same]) == seed$sha256[same]]
  if (!length(keep)) {
    return(invisible(NULL))
  }
  pool <- benchmark_pool(shared)
  if (!dir.exists(pool)) {
    dir.create(pool, mode = "0700", showWarnings = FALSE)
  }
  targets <- file.path(pool, seed$sha256[keep])
  add <- !file.exists(targets) & !duplicated(targets)
  if (any(add)) {
    tmp <- tempfile(tmpdir = pool, pattern = rep("copy-", sum(add)))
    on.exit(unlink(tmp), add = TRUE)
    if (!all(file.copy(paths[keep[add]], tmp))) {
      stop("Cannot stage references.")
    }
    file.rename(tmp, targets[add])
  }
  if (!all(benchmark_hash(targets) == seed$sha256[keep])) {
    stop("Shared checksum mismatch.")
  }
  saveRDS(seed[keep, ], file.path(shared, "seed.rds"))
  if (!all(file.remove(paths[keep]))) stop("Cannot compact working cache.")
}

save_benchmark_result <- function(result, out) {
  saveRDS(result, file.path(out, "iteration.rds"), compress = "gzip")
}

record_benchmark <- function(out, decisions, recovery) {
  if (isTRUE(recovery == 0L)) {
    # The same decisions file groups cold, warm and offline measurements.
    jsonlite::write_json(
      list(dataset = digest::digest(normalizePath(decisions), algo = "sha256"), completed = as.numeric(Sys.time())),
      file.path(out, "benchmark.json"),
      auto_unbox = TRUE
    )
  }
}

benchmark_curation <- function(decisions, out, mode = c("offline", "cold", "warm"), seed = NULL, baseline = NULL) {
  mode <- match.arg(mode)
  if (file.exists(out)) {
    stop("Use a new output directory for each run.")
  }
  if (mode == "cold" && !is.null(seed)) {
    stop("Cold runs start with no chemical responses.")
  }
  if (mode == "warm" && is.null(seed)) {
    stop("Supply a prior shared cache root for a warm run.")
  }
  shared <- file.path(out, "shared")
  dir.create(out, recursive = TRUE, mode = "0700")
  previous <- benchmark_seed(shared, seed)
  withr::local_options(list(
    concert.chemical_cache = shared,
    concert.dsstox_install = FALSE,
    concert.local_name_ties = "shadow"
  ))
  ns <- asNamespace("concert")
  stages <- c(
    "stage_ingest",
    "stage_clean",
    "stage_curate",
    "stage_review",
    "pending_rows",
    "write_iteration_tables",
    "check_cichem_conflicts",
    "match_wqx",
    "postprocess_curation_candidates",
    "add_resolver_candidates",
    "pubchem_pass",
    "add_structure_parents",
    "stage_harmonize",
    "stage_export"
  )
  # Trace only in this process. Nested and overlapping timings are inclusive.
  events <- new.env(parent = emptyenv())
  clock <- function() unname(proc.time()[3])
  record <- function(stage, start) {
    end <- clock()
    events[[stage]] <- c(events[[stage]], end - start)
    if (stage == "write_iteration_tables" && is.null(events$first)) events$first <- end - begin
  }
  traced <- character()
  on.exit(
    for (name in traced) {
      untrace(name, where = ns)
    },
    add = TRUE
  )
  for (stage in stages) {
    if (inherits(ns[[stage]], "functionWithTrace")) {
      stop("Use a fresh session without active traces.")
    }
    invisible(trace(
      stage,
      where = ns,
      print = FALSE,
      tracer = quote(.bench_start <- unname(proc.time()[3])),
      exit = bquote(.(record)(.(stage), .bench_start))
    ))
    traced <- c(traced, stage)
  }
  invisible(gc())
  begin <- clock()
  result <- concert::curate_iterate(
    decisions,
    out_dir = file.path(out, "review"),
    output_path = file.path(out, "curated.xlsx"),
    group_review = TRUE,
    defer_pubchem = TRUE,
    defer_parents = TRUE,
    offline = mode == "offline"
  )
  total <- clock() - begin
  peak <- curation_peak_mib()
  save_benchmark_result(result, out)
  summary <- data.frame(
    mode = mode,
    concert = as.character(utils::packageVersion("concert")),
    comptoxr = as.character(utils::packageVersion("ComptoxR")),
    input = nrow(result$state$clean_data),
    reviewed = nrow(result$state$resolution_state),
    accepted = result$accepted_identity_rows,
    pending = nrow(result$pending),
    groups = length(unique(result$pending$review_group)),
    recovery = nrow(result$recovery),
    first_seconds = events$first,
    total_seconds = total,
    peak_process_mib = peak
  )
  timing <- data.frame(
    stage = stages,
    calls = vapply(stages, function(k) length(events[[k]]), integer(1)),
    seconds = vapply(stages, function(k) sum(events[[k]]), numeric(1))
  )
  readr::write_csv(timing, file.path(out, "timings.csv"))
  readr::write_csv(summary, file.path(out, "metrics.csv"))
  if (!is.null(baseline)) {
    comparison <- compare_curation_runs(readRDS(baseline), result)
    readr::write_csv(comparison, file.path(out, "comparison.csv"))
    print(comparison)
  }
  compact_benchmark_seed(shared, previous)
  record_benchmark(out, decisions, summary$recovery)
  summary
}

# Stress duplicate expansion and advisory detection separately from network time.
benchmark_cleaning <- function(n = 100000L, block = 50000L) {
  stopifnot(n > 0, block > 0)
  terms <- c("Water", "ethanol", "NaCl", "C9-12", "Fragrance", "oil blend", "benzene (carcinogen)", "CuSO4")
  count <- audit <- formulas <- 0L
  start <- proc.time()[[3]]
  for (first in seq.int(1L, n, by = block)) {
    ids <- first:min(n, first + block - 1L)
    x <- terms[1L + (ids - 1L) %% length(terms)]
    cleaned <- concert::run_cleaning_pipeline(data.frame(id = ids, chemical = x), list(chemical = "Name"))
    count <- count + nrow(cleaned$cleaned_data)
    audit <- audit + nrow(cleaned$audit_trail)
    formulas <- formulas + sum(concert::is_formula_name(x))
  }
  data.frame(
    input = n,
    block = block,
    cleaned = count,
    audit = audit,
    formulas = formulas,
    seconds = proc.time()[[3]] - start,
    peak_process_mib = curation_peak_mib()
  )
}

# Exercise the small POST circuit and prove recovery from the same seed.
# Use synthetic values and mocked transports. No live credentials are needed.
benchmark_outage <- function(out) {
  if (file.exists(out)) {
    stop("Use a new output directory.")
  }
  dir.create(out, recursive = TRUE, mode = "0700")
  input <- file.path(out, "synthetic.csv")
  decisions <- file.path(out, "decisions.R")
  readr::write_csv(
    data.frame(chemical = sprintf("Synthetic sample %03d", 1:50), cas = rep(c("64-17-5", "67-64-1"), 25)),
    input
  )
  writeLines(
    c(sprintf("input_path <- %s", deparse(input)), 'tag_map <- list(chemical="Name",cas="CASRN")', "header_row <- 1L"),
    decisions
  )
  withr::local_options(list(concert.cichem_path = FALSE))
  withr::local_envvar(c(batch_limit = "200"))
  calls <- 0L
  testthat::local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      calls <<- calls + 1L
      if (calls <= 2L) {
        stop(errorCondition("HTTP 503 response", status = 503L, class = "comptoxr_http_result_error"))
      }
      tibble::tibble(searchValue = query, dtxsid = NA_character_, preferredName = NA_character_, rank = NA_integer_)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    .package = "ComptoxR"
  )
  first <- file.path(out, "outage")
  failed <- benchmark_curation(decisions, first, "cold")
  stopifnot(calls == 2L, failed$recovery >= 52L)
  restored <- benchmark_curation(
    decisions,
    file.path(out, "restored"),
    "warm",
    seed = file.path(first, "shared"),
    baseline = file.path(first, "iteration.rds")
  )
  stopifnot(calls > 2L, restored$recovery == 0L)
  rbind(failed, restored)
}
