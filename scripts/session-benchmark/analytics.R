source("scripts/session-benchmark/review.R")
source("scripts/session-benchmark/pushdown.R")

# A result row per operation, including the first invocation. Check values
# outside the measured interval. Always use the same five-column fixture.
measure_query <- function(engine, operation, run, verify, n) {
  do.call(
    rbind,
    lapply(seq_len(n), function(i) {
      start <- proc.time()
      result <- run()
      cost <- proc.time() - start
      verify(result)
      data.frame(engine, operation, i, elapsed = cost[["elapsed"]], cpu = sum(cost[1:2]))
    })
  )
}

analytics_comparison <- function(df) {
  # A removal, an addition, and an update per thousand observations.
  next_run <- df[c("source_key", "consensus_status")]
  next_run$source_key[1] <- "99999999"
  next_run$consensus_status[seq.int(2L, nrow(df), by = 1000L)] <- "changed"
  names(next_run)[2] <- "next_status"
  next_run
}

frame_query <- function(df, other, op, start, arrow = FALSE) {
  value <- switch(
    op,
    page = dplyr::filter(df, original_row_id >= start, original_row_id < start + 25L),
    status = dplyr::count(df, consensus_status, name = "records"),
    conflicts = dplyr::select(
      dplyr::filter(df, consensus_status == "disagree"),
      source_key,
      dtxsid_chemical,
      dtxsid_casrn
    ),
    comparison = dplyr::filter(
      dplyr::full_join(dplyr::select(df, source_key, consensus_status), other, by = "source_key"),
      is.na(consensus_status) | is.na(next_status) | consensus_status != next_status
    )
  )
  if (arrow) dplyr::collect(value) else value
}

duck_query <- function(con, op, start) {
  sql <- switch(
    op,
    page = sprintf(
      "SELECT * FROM observations WHERE original_row_id BETWEEN %d AND %d ORDER BY original_row_id",
      start,
      start + 24L
    ),
    status = "SELECT consensus_status, count(*)::INTEGER AS records FROM observations GROUP BY consensus_status",
    conflicts = "SELECT source_key, dtxsid_chemical, dtxsid_casrn FROM observations WHERE consensus_status = 'disagree'",
    comparison = "SELECT source_key, consensus_status, next_status FROM observations FULL OUTER JOIN later USING (source_key)
      WHERE consensus_status IS DISTINCT FROM next_status"
  )
  DBI::dbGetQuery(con, sql)
}

benchmark_queries <- function(checkpoints, rows, root, repeats = 5L) {
  stopifnot(dir.create(root, mode = "0700", recursive = TRUE))
  df <- as.data.frame(session_frame(checkpoints, rows))
  other <- analytics_comparison(df)
  start <- as.integer(rows %/% 2L + 1L)
  path <- function(file) file.path(root, file)
  parquet <- path("observations.parquet")
  comparison <- path("later.parquet")
  rds <- path("observations.rds")
  disk <- path("analytical.duckdb")
  populate <- function(con) {
    DBI::dbWriteTable(con, "observations", df)
    DBI::dbWriteTable(con, "later", other)
  }
  memory <- analytical_db()
  on.exit(DBI::dbDisconnect(memory, shutdown = TRUE), add = TRUE)
  build <- function(engine, expr, paths) {
    start <- proc.time()
    force(expr)
    elapsed <- proc.time() - start
    data.frame(engine, elapsed = elapsed[["elapsed"]], cpu = sum(elapsed[1:2]), bytes = sum(file.size(paths)))
  }
  builds <- rbind(
    build("memory", populate(memory), character()),
    build(
      "disk",
      {
        writer <- analytical_db(disk)
        tryCatch(
          {
            populate(writer)
            DBI::dbExecute(writer, "CHECKPOINT")
          },
          finally = DBI::dbDisconnect(writer, shutdown = TRUE)
        )
        stopifnot(Sys.chmod(disk, "0400"))
      },
      disk
    ),
    build(
      "arrow",
      {
        arrow::write_parquet(df, parquet, compression = "zstd")
        arrow::write_parquet(other, comparison, compression = "zstd")
      },
      c(parquet, comparison)
    ),
    build("rds", saveRDS(list(df, other), rds, compress = "gzip"), rds)
  )
  utils::write.csv(builds, path("build.csv"), row.names = FALSE)
  db <- analytical_db(disk, TRUE)
  on.exit(DBI::dbDisconnect(db, shutdown = TRUE), add = TRUE)
  inputs <- arrow::open_dataset(parquet)
  second <- arrow::open_dataset(comparison)
  operations <- c("page", "status", "conflicts", "comparison")
  results <- lapply(operations, function(op) {
    normalize <- function(ans) {
      if (op == "status") {
        ans$records <- as.integer(ans$records)
      }
      # Unordered results may legitimately be returned in different order.
      if (op != "page") {
        ans <- ans[order(ans[[1]]), , drop = FALSE]
      }
      as.list(ans)
    }
    expected <- normalize(frame_query(df, other, op, start))
    if (op == "comparison") {
      stopifnot(length(expected$source_key) == 2L + rows %/% 1000L)
    }
    verify <- function(value) {
      if (!identical(normalize(value), expected)) stop("Different analytical result for ", op)
    }
    methods <- list(
      frame = function() frame_query(df, other, op, start),
      memory = function() duck_query(memory, op, start),
      disk = function() duck_query(db, op, start),
      arrow = function() frame_query(inputs, second, op, start, TRUE),
      rds = function() {
        restored <- readRDS(rds)
        frame_query(restored[[1]], restored[[2]], op, start)
      }
    )
    do.call(
      rbind,
      lapply(names(methods), function(name) {
        measure_query(name, op, methods[[name]], verify, if (name == "rds") 3L else repeats)
      })
    )
  })
  results <- do.call(rbind, results)
  utils::write.csv(results, path("queries.csv"), row.names = FALSE)
  results
}

benchmark_checkpoints <- function(path, dir, repeats = 3L) {
  stopifnot(dir.create(dir, mode = "0700", recursive = TRUE))
  checkpoint <- readRDS(path)
  stopifnot(is.data.frame(checkpoint$results))
  results <- lapply(c("gzip", "zstd", "none"), function(codec) {
    dest <- file.path(dir, paste0(codec, ".rds"))
    compression <- if (codec == "none") FALSE else codec
    do.call(
      rbind,
      lapply(seq_len(repeats), function(i) {
        start <- proc.time()
        saveRDS(checkpoint, dest, compress = compression)
        saved <- proc.time()
        restored <- readRDS(dest)
        end <- proc.time()
        stopifnot(identical(checkpoint, restored))
        data.frame(
          codec,
          rows = nrow(restored$results),
          i,
          bytes = file.size(dest),
          write = (saved - start)[["elapsed"]],
          read = (end - saved)[["elapsed"]],
          cpu = sum((end - start)[1:2])
        )
      })
    )
  })
  results <- do.call(rbind, results)
  utils::write.csv(results, file.path(dir, "checkpoints.csv"), row.names = FALSE)
  results
}
