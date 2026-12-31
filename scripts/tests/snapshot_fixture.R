# Minimal review against two stable, deliberately non-numeric source keys.
snapshot_fixture <- function(root, keys = c("00003", "00001", "00002")) {
  stopifnot(dir.create(root, showWarnings = FALSE, mode = "0700"))
  input <- file.path(root, "sample.csv")
  decisions <- file.path(root, "decisions.R")
  writeLines("input_path <- 'sample.csv'", decisions)
  raw <- data.frame(key = keys, chemical = "Sample", stringsAsFactors = FALSE)
  utils::write.csv(raw, input, row.names = FALSE)
  df <- concert:::init_resolution_state(tibble::tibble(
    original_row_id = c(3L, 7L, 12L),
    key = keys,
    chemical = "Sample",
    dtxsid_chemical = c("DTXSID123", NA_character_, "DTXSID125"),
    consensus_dtxsid = dtxsid_chemical,
    consensus_status = c("single", "error", "single"),
    tied_dtxsids_chemical = c("DTXSID100; DTXSID123", NA_character_, NA_character_),
    pubchem_dtxsid_candidates = c(NA_character_, "123:DTXSID777|bad", NA_character_),
    resolver_dtxsid_candidate = c(NA_character_, NA_character_, "DTXSID999"),
    resolver_query_details = c(
      NA_character_,
      NA_character_,
      '[{"query":"name","role":"wqx_canonical","candidates":["DTXSID888"]}]'
    )
  ))
  df$row_flag <- c(NA_character_, "FOLLOW-UP", NA_character_)
  df$row_flag_reason <- c(NA_character_, "Evidence pending", NA_character_)
  state <- list(
    input_path = input,
    raw_df = raw,
    clean_data = raw,
    resolution_state = df,
    accepted_identity_state = concert::identity_review_state(df),
    merged_chemical_tags = list(chemical = "Name")
  )
  pending <- data.frame(row_index = 7L, pending_type = "no_match", review_group = "group-2")
  iteration <- list(done = FALSE, state = state, pending = pending, recovery = data.frame(stage = character()))
  files <- setNames(
    lapply(c(input, decisions), function(path) digest::digest(file = path, algo = "sha256")),
    c("sample.csv", "decisions.R")
  )
  lock <- file.path(root, "run_lock.json")
  versions <- list(
    concert = as.character(utils::packageVersion("concert")),
    ComptoxR = as.character(utils::packageVersion("ComptoxR")),
    dsstox = "fixture"
  )
  jsonlite::write_json(list(versions = versions, files = files, done = FALSE), lock, auto_unbox = TRUE)
  list(iteration = iteration, lock = lock, decisions = decisions, key = "key", revision = 2L)
}

fixture_snapshot <- function(root, id, ...) {
  data <- snapshot_fixture(file.path(root, paste0("seed-", id)), ...)
  c(data, list(run_id = id, path = file.path(root, paste0(id, ".duckdb"))))
}

project_fixture <- function(root, env = parent.frame()) {
  data <- snapshot_fixture(file.path(root, "seed"))
  state <- data$iteration$state
  project <- open_curation_project(file.path(root, "project"), basename(state$input_path), "reviewer", TRUE)
  withr::defer(close_curation_project(project), envir = env)
  view <- project_checkpoint(project, project_view(project), state$input_path, state$merged_chemical_tags)
  data$iteration$state$project_view <- view
  data$iteration$pending <- data$iteration$pending[0, ]
  data$iteration$done <- data$iteration$review_complete <- TRUE
  lock <- jsonlite::read_json(data$lock)
  lock$done <- TRUE
  lock$versions$project <- project_stamp(view)
  jsonlite::write_json(lock, data$lock, auto_unbox = TRUE)
  data$project <- project
  data$revision <- NULL
  data
}
