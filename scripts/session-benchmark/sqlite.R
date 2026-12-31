# Disposable profiles exercise the same store as the opt-in local workflow.
source("inst/scripts/curation_project.R", local = TRUE)

open_trial_db <- open_sqlite_store
trial_write <- sqlite_write
trial_state <- store_head
trial_history <- store_history
verify_trial_head <- verify_store_head
trial_search_checksums <- lookup_checksums

# Timings always fail on storage errors. Separately exercise the release's
# ability to run without its disposable cache. Never retry a failed write,
# trust an unreadable block, or handle errors from the service or ledger.
with_cache_trial <- function(con, code, allow_bypass = FALSE) {
  # Exercise the actual adapter below the recovery journal. Older releases
  # without that layer still need the original benchmark bindings.
  if (exists("read_shared_chemicals", asNamespace("concert"), inherits = FALSE)) {
    return(with_lookup_store(con, code, allow_bypass))
  }
  methods <- lookup_methods(con, allow_bypass)
  testthat::local_mocked_bindings(
    read_chemical_cache = methods$read_chemical_cache,
    checkpoint_chemicals = methods$checkpoint_chemicals,
    .package = "concert"
  )
  if (exists("search_evidence_checksums", asNamespace("concert"), inherits = FALSE)) {
    testthat::local_mocked_bindings(
      search_evidence_checksums = methods$search_evidence_checksums,
      .package = "concert"
    )
  } else {
    # The release embeds an RDS path in its key. Check the active options
    # when a checkpoint is used, even if they changed inside the trial.
    tie_version <- concert:::local_tie_version
    testthat::local_mocked_bindings(
      local_tie_version = function() {
        version <- tie_version()
        if (!is.null(version) && !is.null(concert:::cichem_path())) {
          stop("SQLite with local tie checks requires the candidate build")
        }
        version
      },
      .package = "concert"
    )
  }
  force(code)
}

copy_lookup_seed <- function(con, root) {
  files <- list.files(file.path(root, "chemicals-v1"), pattern = "[.]rds$", full.names = TRUE)
  stopifnot(length(files) > 0L)
  for (path in files) {
    stored <- readRDS(path)
    stopifnot(is.character(stored$queried))
    cache_write(con, path, stored$queried, stored$rows)
    restored <- cache_read(con, path, stored$queried)
    if (!identical(stored$queried, restored$queried) || !identical(stored$rows, restored$rows)) {
      stop("Cache round trip changed a response for ", basename(path))
    }
  }
}

replay_trial <- function(con, df) {
  ledger <- tempfile(fileext = ".jsonl")
  on.exit(unlink(ledger))
  writeLines(trial_history(con), ledger, useBytes = TRUE)
  concert::apply_identity_decisions(
    list(resolution_state = df),
    concert:::read_identity_ledger(ledger),
    on_drift = "report"
  )
}
