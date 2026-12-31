source("scripts/session-benchmark/recovery.R")
source("inst/scripts/curation_project.R", local = TRUE)

review_case <- function(root, env = parent.frame()) {
  input <- file.path(root, "samples.csv")
  df <- review_fixture()
  df$result <- c("1.2", "5.1")
  df$unit <- "mg/L"
  clean <- df[c("chemical", "source_key", "result", "unit")]
  utils::write.csv(clean, input, row.names = FALSE)
  tags <- list(chemical = "Name", result = "Result", unit = "Unit")
  state <- list(
    input_path = input,
    clean_data = clean,
    resolution_state = df,
    script_baseline_state = df,
    merged_chemical_tags = list(chemical = "Name"),
    tag_map = tags,
    merged_tags = tags,
    consensus_summary = concert:::recalc_consensus_summary(df)
  )
  path <- file.path(root, "local")
  project <- open_curation_project(path, basename(input), "reviewer", create = TRUE)
  withr::defer(close_curation_project(project), envir = env)
  list(project = project, state = state)
}

testthat::test_that("review flags stay on the selected occurrence across a reorder and matching names", {
  case <- review_case(withr::local_tempdir())
  p <- case$project
  initial <- review_project(p, case$state)
  df <- initial$resolution_state
  updated <- concert:::set_row_flags(df, 2L, "FOLLOW-UP", "inspect")
  saved <- save_project_fields(
    p,
    initial$project_view,
    list(flags = project_flags(updated, list(chemical = "Name"))),
    "flag"
  )
  testthat::expect_identical(review_project(p, case$state)$resolution_state, updated)
  reordered <- case$state
  reordered$resolution_state <- df[2:1, ]
  testthat::expect_identical(review_project(p, reordered)$resolution_state$row_flag, c("FOLLOW-UP", NA_character_))
  reordered$resolution_state$chemical[1] <- "Different mixture"
  testthat::expect_error(review_project(p, reordered), "scope")
  testthat::expect_error(save_project_fields(p, initial$project_view, list(flags = NULL), "clear"), "Stale")
  cleared <- save_project_fields(p, saved, list(flags = NULL), "clear")
  testthat::expect_identical(review_project(p, case$state)$resolution_state, df)
  testthat::expect_identical(cleared, project_view(p))
})

# No connections, reactive values or process-local options cross this boundary.
review_worker <- function(path, state, choice = NULL) {
  source("scripts/session-benchmark/recovery.R", local = TRUE)
  local_registry()
  p <- open_curation_project(path, basename(state$input_path), "second reviewer")
  on.exit(close_curation_project(p))
  accepted <- function(df) concert::identity_review_state(df)$accepted_dtxsid
  if (!is.null(choice)) {
    replayed <- review_project(p, state)
    commit_project_event(p, project_decision(p, replayed$project_view, state$resolution_state, choice))
    return(accepted(replayed$resolution_state))
  }
  store <- project_store(state)
  with_curation_project(
    p,
    shiny::testServer(concert::mod_review_results_server, args = list(data_store = store), {
      session$flushReact()
      stopifnot(!is.null(output$curation_table))
    })
  )
  shiny::isolate(list(
    accepted = accepted(store$resolution_state),
    view = store$project_view,
    choices = store$identity_decisions
  ))
}

testthat::test_that("Shiny and headless processes share committed decisions without the lookup store", {
  local_registry()
  validated <- 0L
  validate <- concert:::validate_identity_membership
  testthat::local_mocked_bindings(
    validate_identity_membership = function(id, ...) {
      validated <<- validated + 1L
      validate(id, ...)
    },
    .package = "concert"
  )
  case <- review_case(withr::local_tempdir())
  p <- case$project
  store <- project_store(case$state)
  with_curation_project(
    p,
    shiny::testServer(concert::mod_review_results_server, args = list(data_store = store), {
      session$flushReact()
      testthat::expect_equal(store$project_view$head$revision, 1L)
      session$setInputs(expert_override_click = list(row = 1L))
      session$setInputs(
        identity_scope_target = "1",
        identity_scope_action = "accept",
        identity_scope_kind = "registered_mixture",
        identity_scope_conflict = "none",
        identity_scope_id = "DTXSID90000001",
        identity_scope_correspondence = TRUE,
        identity_scope_reason = "Checked registry",
        identity_scope_reference = "fixture:1",
        identity_scope_save = 1L
      )
      testthat::expect_identical(validated, 1L)
      testthat::expect_length(project_view(p)$records, 1L)
      testthat::expect_identical(store$project_view, project_view(p))
      replayed <- review_project(p, case$state)
      testthat::expect_identical(validated, 2L)
      accepted <- function(x) concert::identity_review_state(x)$accepted_dtxsid
      testthat::expect_identical(accepted(replayed$resolution_state), c("DTXSID90000001", NA_character_))
      testthat::expect_identical(accepted(replayed$resolution_state), accepted(store$resolution_state))
      df <- case$state$resolution_state
      choice <- list(
        selector = list(original_row_id = 2L, chemical = "Mixture A"),
        action = "retain_unresolved",
        scope = "aggregate",
        conflict = "scope",
        reason = "Unresolved scope",
        evidence_reference = "fixture:2",
        evidence_fingerprint = concert::identity_evidence_fingerprint(df, 2L)
      )
      cache <- file.path(dirname(p$path), "lookup.sqlite")
      db <- open_sqlite_store(cache, "cache", TRUE)
      tryCatch(
        cache_write(db, "registry", "Mixture A", tibble::tibble(.query = "Mixture A", dtxsid = "DTXSID90000001")),
        finally = DBI::dbDisconnect(db)
      )
      testthat::expect_true(file.remove(cache))
      external <- callr::r(review_worker, list(p$path, case$state, choice), user_profile = FALSE)
      testthat::expect_identical(external, accepted(store$resolution_state))
      session$elapse(1200)
      testthat::expect_equal(store$project_view$head$revision, 3L)
      testthat::expect_length(store$identity_decisions, 2L)
      testthat::expect_identical(accepted(store$resolution_state), c("DTXSID90000001", NA_character_))
    })
  )
  testthat::expect_null(getOption("concert.local_project"))
  restored <- callr::r(review_worker, list(p$path, case$state), user_profile = FALSE)
  testthat::expect_identical(restored$accepted, c("DTXSID90000001", NA_character_))
  testthat::expect_identical(restored$view, project_view(p))
  testthat::expect_identical(restored$choices, shiny::isolate(store$identity_decisions))
})

testthat::test_that("a competing commit prevents the Shiny flag from being shown as saved", {
  case <- review_case(withr::local_tempdir())
  p <- case$project
  store <- project_store(case$state)
  store$modal_row_idx <- 2L
  with_curation_project(
    p,
    shiny::testServer(concert::mod_review_results_server, args = list(data_store = store), {
      session$flushReact()
      before <- store$resolution_state
      view <- project_view(p)
      flags <- project_flags(concert:::set_row_flags(before, 1L, "BAD", "check source"), store$column_tags)
      save_project_fields(p, view, list(flags = flags), "concurrent flag")
      session$setInputs(modal_row_flag = "FOLLOW-UP", modal_row_flag_reason = "inspect", modal_apply_row_flag = 1L)
      testthat::expect_identical(store$resolution_state, before)
      testthat::expect_identical(store$project_view, view)
      session$elapse(1200)
      testthat::expect_identical(store$resolution_state$row_flag, c("BAD", NA_character_))
      # The existing modal applies the edit to both occurrences in this group.
      store$modal_row_idx <- 2L
      session$setInputs(modal_row_flag = "FOLLOW-UP", modal_row_flag_reason = "inspect", modal_apply_row_flag = 2L)
      testthat::expect_identical(store$resolution_state$row_flag, rep("FOLLOW-UP", 2L))
      testthat::expect_identical(store$project_view, project_view(p))
      testthat::expect_identical(review_project(p, case$state)$resolution_state$row_flag, rep("FOLLOW-UP", 2L))
    })
  )
})

testthat::test_that("project mappings survive restart, stale references block harmonization, and the application cache stays private", {
  case <- review_case(withr::local_tempdir())
  p <- case$project
  store <- project_store(case$state)
  state <- review_project(p, case$state)
  store$project_view <- state$project_view
  refs <- concert:::resolve_harmonization_references()
  store$reference_lists <- refs
  store$unit_map_working <- refs$unit_map
  store$corrections_working <- refs$corrections
  store$media_map_working <- refs$media_map
  store$project <- with_curation_project(p, getOption("concert.local_project"))
  shiny::testServer(concert::mod_harmonize_server, args = list(data_store = store), {
    session$flushReact()
    session$setInputs(
      modal_from_unit = "study-unit",
      modal_to_unit = "mg/L",
      modal_multiplier = 0.25,
      modal_category = "concentration",
      modal_confidence = "HIGH",
      modal_source = "user",
      save_unit_mapping = 1L
    )
    testthat::expect_identical(store$unit_map_working, project_view(p)$fields$unit_map)
    session$setInputs(modal_corr_pattern = "^lost$", modal_corr_replacement = "5.2", save_correction = 1L)
    testthat::expect_identical(store$corrections_working, project_view(p)$fields$corrections)
    session$setInputs(
      modal_media_term = "custom-sample",
      modal_media_canonical = "soil",
      modal_media_active = TRUE,
      save_media_mapping = 1L
    )
    testthat::expect_identical(store$media_map_working, project_view(p)$fields$media_map)
    testthat::expect_true("custom-sample" %in% store$media_map_working$term)
    restored <- harmonize_project(p, review_project(p, case$state))
    testthat::expect_identical(restored$harmonization_refs$unit_map, store$unit_map_working)
    testthat::expect_identical(restored$harmonization_refs$media_map, store$media_map_working)
    testthat::expect_identical(restored$harmonization_refs$corrections, store$corrections_working)
    testthat::expect_error(harmonize_project(p, state), "Stale")
    testthat::expect_identical(store$project_view, project_view(p))
  })
})

testthat::test_that("background refresh cannot adopt a new source or submit an old editor", {
  case <- review_case(withr::local_tempdir())
  p <- case$project
  store <- project_store(case$state)
  with_curation_project(
    p,
    shiny::testServer(concert::mod_review_results_server, args = list(data_store = store), {
      session$flushReact()
      store$modal_row_idx <- 1L
      store$identity_modal_context <- list(old = 1L)
      save_project_fields(p, project_view(p), list(flags = NULL), "clear")
      session$elapse(1200)
      testthat::expect_null(store$identity_modal_context)
      testthat::expect_null(store$modal_row_idx)
      before <- store$project_view
      other <- case$state
      other$tag_map$unit <- "Changed"
      next_view <- review_project(p, other, accept_changed = TRUE)$project_view
      session$elapse(1200)
      testthat::expect_identical(store$project_view, before)
      testthat::expect_identical(project_view(p), next_view)
      testthat::expect_error(concert:::check_project_review(store), class = "shiny.silent.error")
    }),
    accept_changed = TRUE
  )
})

testthat::test_that("a new project leaves the portable workbook inputs identical to ordinary review", {
  case <- review_case(withr::local_tempdir())
  expected <- concert::stage_review(case$state)
  reviewed <- review_project(case$project, case$state)
  reviewed$project_view <- NULL
  testthat::expect_identical(reviewed, expected)
})

testthat::test_that("imported content-scoped flags replay exactly and stop on a wider match", {
  case <- review_case(withr::local_tempdir())
  p <- case$project
  flags <- data.frame(name = "Mixture A", source_key = "00002", flag = "FOLLOW-UP", reason = "hold")
  expected <- concert::stage_review(case$state, row_flags = flags)
  initial <- review_project(p, case$state)
  bad <- flags
  bad$source_key <- "00001"
  testthat::expect_error(import_project_flags(p, initial$project_view, expected, bad), "replay")
  testthat::expect_identical(project_view(p), initial$project_view)
  v <- import_project_flags(p, initial$project_view, expected, flags)
  testthat::expect_identical(import_project_flags(p, v, expected, flags), v)
  replayed <- review_project(p, case$state)
  replayed$project_view <- NULL
  testthat::expect_identical(replayed, expected)
  changed <- case$state
  changed$resolution_state$source_key[1] <- "00002"
  testthat::expect_error(review_project(p, changed, accept_changed = TRUE), "scope")
  testthat::expect_identical(project_view(p), v)
  cleared <- save_project_fields(p, v, list(flags = NULL), "clear")
  testthat::expect_null(cleared$fields$flag_inputs)
  testthat::expect_true(all(is.na(review_project(p, case$state)$resolution_state$row_flag)))
})

testthat::test_that("a skipped compound remains pinned through the same review override engine", {
  case <- review_case(withr::local_tempdir())
  p <- case$project
  store <- project_store(case$state)
  with_curation_project(
    p,
    shiny::testServer(concert::mod_review_results_server, args = list(data_store = store), {
      session$flushReact()
      session$setInputs(resolve_row_choice = list(row = 1L, column = "__none__"))
      testthat::expect_true(all(store$resolution_state$.pinned))
      testthat::expect_identical(review_project(p, case$state)$resolution_state$.pinned, store$resolution_state$.pinned)
      testthat::expect_identical(store$project_view, project_view(p))
    })
  )
})

testthat::test_that("a validated modal result cannot be saved against changed chemical evidence", {
  case <- review_case(withr::local_tempdir())
  p <- case$project
  state <- review_project(p, case$state)
  df <- state$resolution_state
  ctx <- concert:::gui_identity_context(df, 1L, case$state$merged_chemical_tags)[[1]]
  review <- concert:::gui_apply_identity_decision(
    df,
    NULL,
    NULL,
    df,
    ctx,
    "retain_unresolved",
    "aggregate",
    "scope",
    NULL,
    FALSE,
    "Keep separate",
    "fixture"
  )
  df$dtxsid_chemical[1L] <- "DTXSID90000002"
  fields <- list(review_decision_evidence = review$review_decision_evidence)
  testthat::expect_error(save_project_fields(p, state$project_view, fields, "review", df, review), "evidence changed")
  testthat::expect_identical(project_view(p), state$project_view)
})

testthat::test_that("keeping a row unresolved is durable without claiming an accepted identity", {
  case <- review_case(withr::local_tempdir())
  p <- case$project
  store <- project_store(case$state)
  with_curation_project(
    p,
    shiny::testServer(concert::mod_review_results_server, args = list(data_store = store), {
      session$flushReact()
      session$setInputs(expert_override_click = list(row = 1L))
      session$setInputs(
        identity_scope_target = "1",
        identity_scope_action = "retain_unresolved",
        identity_scope_kind = "aggregate",
        identity_scope_conflict = "scope",
        identity_scope_id = "",
        identity_scope_correspondence = FALSE,
        identity_scope_reason = "Keep separate",
        identity_scope_reference = "fixture:1",
        identity_scope_save = 1L
      )
      testthat::expect_length(project_view(p)$records, 1L)
      testthat::expect_identical(store$project_view, project_view(p))
      replay <- review_project(p, case$state)$resolution_state
      testthat::expect_identical(replay$identity_scope_reviewed, c(TRUE, FALSE))
      testthat::expect_false(any(replay$identity_decision_current))
      testthat::expect_true(all(is.na(concert::identity_review_state(replay)$accepted_dtxsid)))
    })
  )
})

testthat::test_that("a second writer cannot leave a stale download available while an export finishes", {
  local_registry()
  case <- review_case(withr::local_tempdir())
  p <- case$project
  other <- open_curation_project(p$path, p$source, "second reviewer")
  withr::defer(close_curation_project(other))
  store <- project_store(case$state)
  store$raw <- case$state$clean_data
  updated <- concert:::set_row_flags(case$state$resolution_state, 2L, "FOLLOW-UP", "inspect")
  fields <- list(flags = project_flags(updated, list(chemical = "Name")))
  writer <- function(sheets, path) {
    writexl::write_xlsx(sheets, path)
    save_project_fields(other, project_view(other), fields, "Review flags")
  }
  with_curation_project(
    p,
    shiny::testServer(concert::mod_review_results_server, args = list(data_store = store), {
      session$flushReact()
      before <- store$project_view
      testthat::expect_true(file.exists(output$download_csv))
      withr::with_options(list(concert.xlsx_writer = writer), {
        testthat::expect_error(output$download_curated, class = "shiny.silent.error")
      })
      testthat::expect_identical(store$project_view, before)
      testthat::expect_identical(project_view(other)$head$revision, before$head$revision + 1L)
      testthat::expect_error(output$download_csv, class = "shiny.silent.error")
      testthat::expect_error(output$download_replay_script, class = "shiny.silent.error")
      session$elapse(1200)
      testthat::expect_identical(store$project_view, project_view(other))
      testthat::expect_identical(utils::read.csv(output$download_csv)$row_flag, updated$row_flag)
      curated <- readxl::read_xlsx(output$download_curated, sheet = "Curated Data")
      testthat::expect_identical(curated$row_flag, updated$row_flag)
    })
  )
})
