# The installed implementation handles all storage, state replay and export.
# Only the external service fixtures in session.R are substituted.
combined_session <- function(mode, input, root, measure, phase, variant) {
  stopifnot(variant %in% c("ordinary", "control", "project", "indexed"))
  scripts <- system.file("scripts", package = "concert", mustWork = TRUE)
  if (variant == "ordinary") {
    # Measure what an upgrade alone delivers, without loading optional components.
    stopifnot(
      file.exists(file.path(scripts, "curation_project.R")),
      is.null(getOption("concert.xlsx_writer")),
      is.null(getOption("concert.local_project")),
      is.null(getOption("concert.lookup_store"))
    )
    result <- run_session(mode, input, root, measure)
    result$streamed <- FALSE
    result$writer_setup_s <- 0
    return(result)
  }
  source(file.path(scripts, "curation_project.R"), local = TRUE)
  source(file.path(scripts, "parallel_workbook.R"), local = TRUE)
  start <- proc.time()[["elapsed"]]
  writer <- parallel_workbook_writer(cache_dir = file.path(dirname(dirname(root)), "writer-cache"))
  setup <- proc.time()[["elapsed"]] - start
  streamed <- FALSE
  withr::local_options(list(concert.xlsx_writer = function(sheets, path) {
    streamed <<- writer(sheets, path)
    invisible(path)
  }))
  execute <- function() {
    if (variant == "control") {
      return(run_session(mode, input, root, measure))
    }
    p <- measure(
      "project_open",
      open_curation_project(file.path(root, "project"), basename(input), "fixture", create = phase == "cold")
    )
    on.exit(measure("project_close", close_curation_project(p)))
    project <- list(
      review = function(state) review_project(p, state, accept_changed = phase == "append"),
      harmonize = function(state) harmonize_project(p, state),
      view = function() project_view(p)
    )
    result <- with_curation_project(
      p,
      run_session(mode, input, root, measure, project),
      accept_changed = phase == "append"
    )
    view <- project_view(p)
    stopifnot(
      view$head$revision == if (phase == "append") 2L else 1L,
      identical(view$fields$checkpoint$sha256, digest::digest(file = input, algo = "sha256"))
    )
    result$revision <- view$head$revision
    result
  }
  if (variant == "indexed") {
    db <- measure("lookup_open", open_sqlite_store(file.path(root, "chemical_cache.sqlite"), "cache", phase == "cold"))
    result <- tryCatch(
      with_lookup_store(db, execute(), allow_bypass = FALSE),
      finally = measure("lookup_close", DBI::dbDisconnect(db))
    )
  } else {
    result <- execute()
  }
  stopifnot(streamed)
  result$streamed <- streamed
  result$writer_setup_s <- setup
  result
}
