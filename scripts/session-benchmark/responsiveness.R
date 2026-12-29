source("scripts/session-benchmark/review.R")
source("scripts/session-benchmark/pushdown.R")
source("scripts/session-benchmark/alignment.R")

# Use a non-chemical marker on a private frame. Keep the prior reference
# alive so a changed column must be copied on modification.
reactive_costs <- function(df, n = 10L) {
  store <- shiny::reactiveValues(resolution_state = NULL)
  alternate <- df
  note <- df$row_flag_reason
  note[1] <- "Benchmark"
  alternate$row_flag_reason <- note
  step <- 0L
  assign_frame <- function() {
    step <<- step + 1L
    store$resolution_state <- if (step %% 2L) df else alternate
    invisible(NULL)
  }
  edit_column <- function() {
    copy <- df
    note <- copy$row_flag_reason
    note[1] <- "Benchmark"
    copy$row_flag_reason <- note
    invisible(NULL)
  }
  assign_handle <- function() {
    step <<- step + 1L
    store$handle <- list(run = "fixture", revision = step)
    invisible(NULL)
  }
  # Avoid charging lazy initialization to the first measured setter.
  assign_frame()
  edit_column()
  assign_handle()
  assign_frame()
  samples <- bench::mark(
    assign_frame(),
    edit_column(),
    assign_handle(),
    iterations = n,
    check = FALSE,
    filter_gc = FALSE
  )
  stopifnot(is.na(df$row_flag_reason[1]))
  data.frame(
    operation = c("assign_frame", "edit_column", "assign_handle"),
    ms = as.numeric(samples$median) * 1000,
    allocated = as.numeric(samples$mem_alloc)
  )
}

# Interpose on the existing grouping call. The UI supplies its actual key
# columns, filters and positions. The server still renders the normal widget.
time_review_module <- function(df, db, engine) {
  sql <- engine %in% c("duckdb", "both")
  current <- engine %in% c("current", "both")
  module <- if (current) comparison_review_module() else asNamespace("concert")
  pick <- module$pick_source_aligned_values
  original <- module$deduplicate_review_rows
  stats <- new.env(parent = emptyenv())
  stats$group <- numeric(2)
  stats$tier <- 0
  select <- function(df, prefix) {
    start <- proc.time()
    value <- pick(df, prefix)
    if (prefix == "source_tier") {
      stats$tier <- stats$tier + (proc.time() - start)[["elapsed"]]
    }
    value
  }
  stats$calls <- 0L
  group <- function(df, original_indices, group_cols) {
    stats$calls <- stats$calls + 1L
    begin <- proc.time()
    result <- if (sql) {
      sql_review_groups(db, df, original_indices, group_cols)
    } else {
      original(df, original_indices, group_cols)
    }
    if (stats$calls <= 2L) {
      stats$group[stats$calls] <- (proc.time() - begin)[["elapsed"]]
    }
    result
  }
  if (current) {
    module$deduplicate_review_rows <- group
    module$pick_source_aligned_values <- select
  } else {
    testthat::local_mocked_bindings(
      deduplicate_review_rows = group,
      pick_source_aligned_values = select,
      .package = "concert"
    )
  }
  store <- session_review_store(df)
  shiny::testServer(module$mod_review_results_server, args = list(data_store = store), {
    begin <- proc.time()
    payload <- output$curation_table
    ready <- proc.time() - begin
    first_tier <- stats$tier
    attrs <- jsonlite::fromJSON(payload, simplifyVector = FALSE)$x$tag$attribs
    stopifnot(length(attrs$data$chemical) == 25L, attrs$serverRowCount == 1000L)
    stats$map <- store$dedup_group_map
    stats$display <- review_table_data()
    stats$serialized <- attrs$data
    start <- proc.time()
    session$setInputs(visible_cols = c("chemical", "result"))
    stats$visible <- output$visible_cols_count
    toggle <- proc.time() - start
    stopifnot(identical(payload, output$curation_table))
    update <- store$resolution_state
    reason <- update$row_flag_reason
    reason[1] <- "Test note"
    update$row_flag_reason <- reason
    start <- proc.time()
    store$resolution_state <- update
    assigned <- proc.time()
    session$flushReact()
    after <- output$curation_table
    flushed <- proc.time() - assigned
    stopifnot(stats$calls >= 2L, length(after) == 1L, identical(store$dedup_group_map, stats$map))
    stats$timings <- data.frame(
      engine = engine,
      first_tier = first_tier,
      flush_tier = stats$tier - first_tier,
      first = ready[["elapsed"]],
      first_cpu = sum(ready[1:2]),
      group = stats$group[1],
      toggle = toggle[["elapsed"]],
      toggle_cpu = sum(toggle[1:2]),
      assign = (assigned - start)[["elapsed"]],
      flush = flushed[["elapsed"]],
      flush_cpu = sum(flushed[1:2]),
      regroup = stats$group[2],
      calls = stats$calls,
      page_bytes = nchar(payload, type = "bytes")
    )
  })
  as.list(stats)
}

benchmark_responsiveness <- function(checkpoints, rows, root, sql_first = FALSE) {
  stopifnot(dir.create(root, recursive = TRUE, mode = "0700"))
  df <- session_frame(checkpoints, rows)
  costs <- reactive_costs(df)
  utils::write.csv(costs, file.path(root, "assign.csv"), row.names = FALSE)
  db <- analytical_db()
  on.exit(DBI::dbDisconnect(db, shutdown = TRUE))
  engines <- c("release", "current", "duckdb", "both")
  if (sql_first) {
    engines <- rev(engines)
  }
  results <- lapply(engines, function(engine) {
    invisible(gc())
    time_review_module(df, db, engine)
  })
  a <- results[[1]]
  for (b in results[-1]) {
    stopifnot(
      identical(a$map, b$map),
      identical(a$display, b$display),
      identical(a$serialized, b$serialized),
      identical(a$visible, b$visible)
    )
  }
  out <- do.call(rbind, lapply(results, "[[", "timings"))
  utils::write.csv(out, file.path(root, "module.csv"), row.names = FALSE)

  # Equivalent 25-row server-side slices of the actual deduplicated frame.
  path <- file.path(root, "representatives.duckdb")
  display <- a$display
  begin <- proc.time()
  target <- analytical_db(path)
  tryCatch(
    {
      DBI::dbWriteTable(target, "display", as.data.frame(display))
      DBI::dbExecute(target, "CHECKPOINT")
    },
    finally = DBI::dbDisconnect(target, shutdown = TRUE)
  )
  stopifnot(Sys.chmod(path, "0400"))
  ready <- (proc.time() - begin)[["elapsed"]]
  reader <- analytical_db(path, TRUE)
  on.exit(DBI::dbDisconnect(reader, shutdown = TRUE), add = TRUE)
  frame_page <- function() display[501:525, , drop = FALSE]
  sql_page <- function() DBI::dbGetQuery(reader, "SELECT * FROM display WHERE rowid BETWEEN 500 AND 524 ORDER BY rowid")
  stopifnot(identical(as.list(frame_page()), as.list(sql_page())))
  pages <- bench::mark(frame_page(), sql_page(), iterations = 20L, check = FALSE, filter_gc = FALSE)
  page <- data.frame(
    engine = c("frame", "duckdb"),
    build = c(0, ready),
    disk = c(0, file.size(path)),
    ms = as.numeric(pages$median) * 1000,
    allocated = as.numeric(pages$mem_alloc)
  )
  utils::write.csv(page, file.path(root, "page.csv"), row.names = FALSE)
  list(costs = costs, module = out, page = page)
}

benchmark_cas <- function(df, repeats = 3L) {
  con <- analytical_db()
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  input <- df[c("original_row_id", "source_key", "chemical", "casrn", "result", "unit")]
  cas <- input$casrn
  # Ensure changes and replicated audits, even when the profile's original
  # file needed no CAS repairs.
  idx <- seq.int(1L, nrow(input), by = 100L)
  cas[idx] <- gsub("-", "", cas[idx], fixed = TRUE)
  input$casrn <- cas
  expected <- release_cas(input)
  stopifnot(nrow(expected$audit_trail) >= length(idx))
  trial <- function(method, fn, i) {
    start <- proc.time()
    result <- fn()
    elapsed <- proc.time() - start
    stopifnot(identical(expected, result))
    data.frame(method, i, elapsed = elapsed[["elapsed"]], cpu = sum(elapsed[1:2]), audits = nrow(result$audit_trail))
  }
  do.call(
    rbind,
    lapply(seq_len(repeats), function(i) {
      rbind(
        trial("release", function() release_cas(input), i),
        trial("duckdb", function() sql_cas_projection(con, input), i)
      )
    })
  )
}
