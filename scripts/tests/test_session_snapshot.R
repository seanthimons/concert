source("scripts/tests/snapshot_fixture.R")
source("inst/scripts/curation_snapshots.R", local = TRUE)

testthat::test_that("an explicit snapshot preserves source attribution and review status without touching the ledger", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "run-a")
  desc <- do.call(write_run_snapshot, args)
  testthat::expect_equal(desc$revision, 2)
  testthat::expect_false(desc$done)
  testthat::expect_identical(desc, do.call(write_run_snapshot, args))
  testthat::expect_false(file.exists(paste0(desc$path, ".wal")))
  db <- analytical_db(desc$path, read_only = TRUE)
  withr::defer(DBI::dbDisconnect(db, shutdown = TRUE))
  select <- function(sql) DBI::dbGetQuery(db, sql)
  testthat::expect_identical(select("SELECT source_key FROM pending")$source_key, "00001")
  testthat::expect_identical(
    select("SELECT source_key FROM decisions_applied WHERE row_flag='FOLLOW-UP'")$source_key,
    "00001"
  )
  testthat::expect_equal(select("SELECT count(*) AS n FROM drift")$n, 0)
  testthat::expect_equal(select("SELECT count(*) AS n FROM candidates")$n, 6)
  testthat::expect_identical(
    select("SELECT role FROM candidates WHERE dtxsid='DTXSID888'")$role,
    "vocabulary_name_candidate"
  )
  testthat::expect_identical(select("SELECT cid FROM candidates WHERE source='pubchem'")$cid, "123")
  testthat::expect_identical(
    select("SELECT value FROM evidence WHERE source_key='00003' AND field='chemical'")$value,
    "Sample"
  )
  testthat::expect_error(DBI::dbExecute(db, 'DELETE FROM "rows"'), "read-only|read.only")
})

testthat::test_that("untagged source_dtxsid and tagged IDs remain metadata on each source row", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "source-ids")
  rows <- args$iteration$state$resolution_state
  rows$source_dtxsid <- c(" dtxsid7020182 ", "DTXSID7020182", NA_character_)
  rows$vendor_id <- c("DTXSID911", NA_character_, "DTXSID123")
  args$iteration$state$resolution_state <- rows
  args$iteration$state$merged_chemical_tags$vendor_id <- "DTXSID"
  receipt <- do.call(write_run_snapshot, args)
  db <- analytical_db(receipt$path, read_only = TRUE)
  withr::defer(DBI::dbDisconnect(db, shutdown = TRUE))
  metadata <- DBI::dbGetQuery(
    db,
    "SELECT source_key, source, dtxsid FROM candidates WHERE role='source_metadata' ORDER BY source_key, source"
  )
  testthat::expect_identical(metadata$source_key, c("00001", "00002", "00003", "00003"))
  testthat::expect_identical(metadata$source, paste0("source:", rep(c("source_dtxsid", "vendor_id"), 2L)))
  testthat::expect_identical(metadata$dtxsid, c("DTXSID7020182", "DTXSID123", "DTXSID7020182", "DTXSID911"))
  selected <- DBI::dbGetQuery(db, 'SELECT consensus_dtxsid FROM "rows" ORDER BY snapshot_row')
  testthat::expect_identical(selected$consensus_dtxsid, rows$consensus_dtxsid)
})

testthat::test_that("a source_key input remains both a join key and an evidence field", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "key-evidence")
  rows <- args$iteration$state$resolution_state
  rows$source_key <- rows$key
  rows$key <- NULL
  args$iteration$state$resolution_state <- rows
  args$key <- "source_key"
  receipt <- do.call(write_run_snapshot, args)
  db <- analytical_db(receipt$path, read_only = TRUE)
  withr::defer(DBI::dbDisconnect(db, shutdown = TRUE))
  result <- DBI::dbGetQuery(db, "SELECT source_key, value FROM evidence WHERE field='source_key' ORDER BY snapshot_row")
  testthat::expect_identical(result$source_key, rows$source_key)
  testthat::expect_identical(result$value, rows$source_key)
})

testthat::test_that("invalid locks, shifted keys and conflicting publications fail closed", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "run-b")
  bad <- args
  bad$iteration$state$resolution_state$key <- c("a", "a", "b")
  testthat::expect_error(do.call(write_run_snapshot, bad), "source key")
  bad$iteration$state$resolution_state$key <- c("a", "", "b")
  testthat::expect_error(do.call(write_run_snapshot, bad), "source key")
  bad <- args
  bad$iteration$done <- TRUE
  testthat::expect_error(do.call(write_run_snapshot, bad), "lock")
  bad <- args
  bad$iteration$pending$row_index <- 1L
  testthat::expect_error(do.call(write_run_snapshot, bad), "lineage")
  testthat::expect_false(file.exists(args$path))
  desc <- do.call(write_run_snapshot, args)
  changed <- args
  changed$iteration$state$resolution_state$chemical[1] <- "changed"
  testthat::expect_error(do.call(write_run_snapshot, changed), "conflict")
  cat("# stale", file = args$decisions, append = TRUE)
  testthat::expect_error(do.call(write_run_snapshot, args), "lock")
  testthat::expect_identical(desc$sha256, digest::digest(file = desc$path, algo = "sha256"))
})

testthat::test_that("an unsealed or changed snapshot cannot be trusted for publication", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "damaged")
  args$iteration$state$review_decision_evidence <- list(decisions = list(list(reason = "Kept for review")))
  desc <- do.call(write_run_snapshot, args)
  Sys.chmod(desc$path, "0600")
  testthat::expect_error(verify_snapshot(desc$path), "sealed")
  db <- analytical_db(desc$path)
  tryCatch(
    {
      testthat::expect_match(DBI::dbReadTable(db, "review_evidence")$record, "Kept for review")
      DBI::dbExecute(db, 'UPDATE "rows" SET chemical = NULL WHERE snapshot_row = 1')
      DBI::dbExecute(db, "CHECKPOINT")
    },
    finally = DBI::dbDisconnect(db, shutdown = TRUE)
  )
  Sys.chmod(desc$path, "0400")
  testthat::expect_error(verify_snapshot(desc$path), "checksum")
  testthat::expect_error(do.call(write_run_snapshot, args), "checksum")
})

testthat::test_that("legacy picks and accepted suggestions are visible as applied decisions", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "legacy")
  rows <- args$iteration$state$resolution_state
  rows$row_flag <- NA_character_
  rows$.resolution_method <- c("user-pick", "bulk-accept", "suggested-accept")
  args$iteration$state$resolution_state <- rows
  applied <- snapshot_tables(args$iteration, args$key)$decisions_applied
  testthat::expect_identical(applied$source_key, rows$key)
})

testthat::test_that("a stale final journal or mismatched run counts cannot be published", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "unsafe")
  bad <- args
  bad$iteration$accepted_identity_rows <- 30L
  testthat::expect_error(do.call(write_run_snapshot, bad), "identity count")
  args <- fixture_snapshot(root, "stale")
  file.create(paste0(args$path, ".wal"))
  testthat::expect_error(do.call(write_run_snapshot, args), "journal")
  testthat::expect_false(file.exists(args$path))
})

testthat::test_that("a journal arriving during a private build blocks publication and stays intact", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "late-journal")
  plan <- do.call(snapshot_plan, args[setdiff(names(args), "path")])
  wal <- paste0(args$path, ".wal")
  contents <- charToRaw("unexamined journal")
  build <- function(stage) {
    build_snapshot(stage, plan)
    writeBin(contents, wal)
  }
  testthat::expect_error(publish_snapshot(args$path, plan$runs$content_sha256, build), "journal")
  testthat::expect_false(file.exists(args$path))
  testthat::expect_identical(readBin(wal, "raw", length(contents)), contents)
})

testthat::test_that("the recorded input checksum always belongs to the verified run lock", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "source-change")
  input <- args$iteration$state$input_path
  original <- file_sha256(input)
  store <- new.env(parent = environment())
  sys.source("inst/scripts/curation_snapshots.R", envir = store)
  # Simulate the next run replacing its input after the lock check.
  store$snapshot_tables <- function(iteration, key) {
    writeLines("next input", input)
    snapshot_tables(iteration, key)
  }
  plan <- do.call(store$snapshot_plan, args[setdiff(names(args), "path")])
  testthat::expect_identical(plan$runs$source_sha256, original)
  testthat::expect_error(do.call(write_run_snapshot, args), "Files changed")
  testthat::expect_false(file.exists(args$path))
})

testthat::test_that("candidate and evidence views are verified before accepting a retry", {
  root <- withr::local_tempdir()
  args <- fixture_snapshot(root, "broken-views")
  desc <- do.call(write_run_snapshot, args)
  Sys.chmod(desc$path, "0600")
  db <- analytical_db(desc$path)
  tryCatch(
    {
      DBI::dbExecute(db, "CREATE OR REPLACE VIEW candidates AS SELECT * FROM candidate_details WHERE FALSE")
      DBI::dbExecute(db, "CHECKPOINT")
    },
    finally = DBI::dbDisconnect(db, shutdown = TRUE)
  )
  Sys.chmod(desc$path, "0400")
  testthat::expect_error(verify_snapshot(desc$path), "view")
  testthat::expect_error(do.call(write_run_snapshot, args), "view")
})

testthat::test_that("wide table verification checks the last column and the original row order", {
  db <- analytical_db()
  withr::defer(DBI::dbDisconnect(db, shutdown = TRUE))
  n <- 100000L
  # 81 fields cross the eight million cell read boundary. Store the rows
  # backwards to check that the verifier follows the recorded ordinal.
  fields <- paste0("value_", 1:81)
  data <- as.data.frame(setNames(rep(list(seq_len(n)), length(fields)), fields))
  expected <- frame_checksum(data)
  data$run_id <- "wide"
  data$snapshot_row <- seq_len(n)
  DBI::dbWriteTable(db, "wide", data[rev(seq_len(n)), ])
  testthat::expect_identical(snapshot_table_checksum(db, "wide", n, "wide"), expected)
  DBI::dbExecute(db, "UPDATE wide SET value_81 = -1 WHERE snapshot_row = 1")
  testthat::expect_false(identical(snapshot_table_checksum(db, "wide", n, "wide"), expected))
  DBI::dbExecute(db, "UPDATE wide SET snapshot_row = 2 WHERE snapshot_row = 1")
  testthat::expect_error(snapshot_table_checksum(db, "wide", n, "wide"), "Incomplete snapshot rows")
})
