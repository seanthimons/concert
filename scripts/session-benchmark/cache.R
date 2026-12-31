source("scripts/session-benchmark/sqlite.R")

# Stress the number of distinct queries independently of the measurement row count.
cache_trial <- function(root, n, engine, repeats = 5L) {
  stopifnot(dir.create(root, recursive = TRUE, mode = "0700"))
  keys <- sprintf("Analyte %07d", seq_len(n + 100L))
  hit <- which(seq_along(keys) %% 20L != 0L)
  data <- tibble::tibble(
    .query = keys[hit],
    searchValue = keys[hit],
    preferredName = keys[hit],
    dtxsid = sprintf("DTXSID9%08d", hit),
    rank = 9L,
    searchName = "Approved Name"
  )
  path <- file.path(root, "exact-v1.rds")
  files <- path
  if (engine == "sqlite") {
    db <- file.path(root, "lookup.sqlite")
    con <- open_trial_db(db, "cache", TRUE)
    on.exit(DBI::dbDisconnect(con))
    files <- paste0(db, c("", "-wal", "-shm"))
    read <- function(x, refresh = FALSE) cache_read(con, path, x, refresh)
    write <- function(x, y) cache_write(con, path, x, y)
  } else {
    read <- function(x, refresh = FALSE) concert:::read_chemical_cache(path, x, refresh)
    write <- function(x, y) concert:::checkpoint_chemicals(path, x, y)
  }
  old <- keys[seq_len(n)]
  fresh <- tail(keys, 100L)
  cold <- data[hit <= n, ]
  add <- data[hit > n, ]
  small <- old[seq_len(100L)]
  sparse <- old[round(seq(1, n, length.out = 100L))]
  clock <- function() proc.time()[["elapsed"]]
  # Check responses outside each timed interval.
  measure <- function(operation, run, verify, times = repeats) {
    force(operation)
    do.call(
      rbind,
      lapply(seq_len(times), function(i) {
        begin <- clock()
        ans <- run()
        elapsed <- clock() - begin
        verify(ans)
        sizes <- file.size(files)
        data.frame(
          engine,
          keys = n,
          operation,
          i,
          elapsed,
          bytes = sum(sizes, na.rm = TRUE),
          wal = if (length(files) > 1L) sizes[2] else 0
        )
      })
    )
  }
  check <- function(q, response) {
    stopifnot(identical(q, response$queried), identical(response$rows, data[data$.query %in% q, , drop = FALSE]))
  }
  lookup <- function(op, q) measure(op, function() read(q), function(x) check(q, x))
  # Price checkpoint validation separately from returning the answers.
  # Both stores use the same synthetic keys and an absent batch file.
  evidence <- function() {
    testthat::local_mocked_bindings(chemical_cache_path = function(source) path, .package = "concert")
    checksum <- if (engine == "sqlite") {
      function() trial_search_checksums(con, root)
    } else {
      function() unname(tools::md5sum(c(path, file.path(root, "lookups.rds"))))
    }
    expected <- checksum()
    stopifnot(length(expected) == 2L, !is.na(expected[1]), is.na(expected[2]))
    measure("evidence", checksum, function(x) stopifnot(identical(x, expected)))
  }
  out <- rbind(
    measure("populate", function() write(old, cold), function(x) check(old, read(old)), 1L),
    lookup("all", old),
    evidence(),
    lookup("adjacent_100", small),
    lookup("sparse_100", sparse),
    measure("append_100", function() write(fresh, add), function(x) check(fresh, read(fresh)), 1L),
    measure("replace_100", function() write(fresh, add), function(x) check(fresh, read(fresh))),
    measure(
      "refresh_100",
      function() {
        read(fresh, TRUE)
        stopifnot(!length(read(fresh)$queried))
        write(fresh, add)
      },
      function(x) check(fresh, read(fresh))
    )
  )
  check(keys, read(keys))
  if (engine == "sqlite") {
    stopifnot(scalar_sql(con, "PRAGMA integrity_check") == "ok")
    DBI::dbGetQuery(con, "PRAGMA wal_checkpoint(TRUNCATE)")
  }
  out$closed_bytes <- file.size(files[1])
  out
}

benchmark_lookup <- function(out, sizes = c(1000L, 25000L, 100000L)) {
  stopifnot(!dir.exists(out))
  # Charge namespace initialization to neither store.
  invisible(lapply(c("concert", "RSQLite", "DBI", "jsonlite", "digest", "fs", "tibble", "dplyr"), loadNamespace))
  grid <- expand.grid(keys = sizes, engine = c("rds", "sqlite"), stringsAsFactors = FALSE)
  results <- lapply(seq_len(nrow(grid)), function(i) {
    run <- grid[i, ]
    cache_trial(file.path(out, paste(run$engine, run$keys, sep = "-")), run$keys, run$engine)
  })
  results <- do.call(rbind, results)
  utils::write.csv(results, file.path(out, "cache.csv"), row.names = FALSE)
  results
}

# Price explicit opt-out at the search boundary, including request processing.
# The disabled call must fetch all names and leave the warm results untouched.
benchmark_search_modes <- function(root, engine = c("rds", "sqlite")) {
  source("scripts/session-benchmark/session.R", local = TRUE)
  engine <- match.arg(engine)
  stopifnot(dir.create(root, recursive = TRUE, mode = "0700"))
  terms <- session_vocabulary()$chemical
  operation <- function(mode) {
    result <- with_session_responses(root, {
      if (mode == "disabled") {
        withr::local_options(list(concert.chemical_cache = FALSE))
      }
      start <- proc.time()
      if (mode == "refresh") {
        concert:::read_chemical_cache(concert:::chemical_cache_path("search_equal_bulk"), terms, refresh = TRUE)
      }
      rows <- concert:::search_exact(terms)
      times <- proc.time() - start
      list(answer = rows, elapsed = times[["elapsed"]], cpu = sum(times[1:2]))
    })
    stopifnot(result$lookups == if (mode %in% c("warm", "reuse")) 0L else length(terms))
    data.frame(
      engine,
      mode,
      elapsed = result$elapsed,
      cpu = result$cpu,
      queries = result$lookups,
      hash = digest::digest(result$answer, "sha256")
    )
  }
  run <- function() do.call(rbind, lapply(c("cold", "warm", "disabled", "reuse", "refresh"), operation))
  if (engine == "sqlite") {
    con <- open_trial_db(file.path(root, "lookup.sqlite"), "cache", TRUE)
    on.exit(DBI::dbDisconnect(con))
    out <- with_cache_trial(con, run())
  } else {
    out <- run()
  }
  stopifnot(length(unique(out$hash)) == 1L)
  out
}
