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
  disabled <- FALSE
  access <- function(expr, skipped) {
    if (!allow_bypass) {
      return(force(expr))
    }
    if (disabled) {
      return(skipped)
    }
    tryCatch(force(expr), error = function(e) {
      disabled <<- TRUE
      warning("Lookup cache disabled for this run. Requests will continue without it.", call. = FALSE)
      skipped
    })
  }
  testthat::local_mocked_bindings(
    read_chemical_cache = function(path, queries = NULL, refresh = concert:::.lookup_cache$refresh) {
      access(cache_read(con, path, queries, refresh), list(queried = character(), rows = NULL))
    },
    checkpoint_chemicals = function(path, queried, rows, invalidate = character()) {
      access(cache_write(con, path, queried, rows, invalidate), invisible(NULL))
    },
    .package = "concert"
  )
  if (exists("search_evidence_checksums", asNamespace("concert"), inherits = FALSE)) {
    testthat::local_mocked_bindings(
      search_evidence_checksums = function(shared_dir) trial_search_checksums(con, shared_dir),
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
