---
name: concert-curate
description: Curate chemical names, CAS numbers and measurements headlessly with CONCERT, or connect existing CONCERT results to an R targets pipeline. Use for identity joins from mapping.csv, checking freshness, and reading harmonized ToxVal Parquet.
---

# CONCERT headless curation loop

## Pipeline inputs and targets

For an existing curation, start here. For a new dataset, follow Setup and Loop, then return here. Keep dataset decisions in `decisions.R` and the identity ledger unless using an [explicit local project](#optional-local-review-projects). Leave package code unchanged.

1. From the curation working directory, run `CONCERT_SKIP_INSTALL=1 Rscript <runner> check <out_dir>/decisions.R` with the project's installed package. If the run used a separate output directory, pass `--out-dir <dir>` and read the results there. Exit 0 means current and done. Exit 3 means rerun the loop. On any other error, diagnose it before continuing. Check that the required output exists.
2. For identity joins, read **`<out_dir>/mapping.csv`** as text. Keep `original_row_id` and the split key `multi_analyte_part_index` when present. Verify join cardinality. Use `dtxsid` as the accepted ID. Preserve blanks, reviewed `wqx_name`, flags and blockers. Never fill a blank from lookup candidates.
3. For harmonized measurements, read **`*_toxval.parquet`** with `arrow::read_parquet()`. Set `harmonize <- TRUE` and `format <- "parquet"` in `decisions.R`. Use `toxval_identity_mode <- "accepted"` when accepted identities are required.
4. In `_targets.R`, follow “Using CONCERT with targets” in `vignette("headless-curation", package = "concert")`. Run `concert::curate_iterate(decisions_path, check_lock = TRUE)` inside a `format = "file"` target with `cue = targets::tar_cue(mode = "always")`. Require `current`, `done` and an existing file. Read the file in a downstream target. Keep review outside `tar_make()`.

If a file is missing or stale, regenerate it with the loop. Never parse Excel sheets to build a mapping or as a fallback. Reserve the workbook for human review and Shiny restore.

## Optional local review projects

Use this workflow when Shiny and headless reviewers need the same decisions. The project is opt-in. Ordinary runs keep the existing JSONL workflow, lookup cache and workbook writer. Keep the original input, recipe, references and ledger for rollback.

### Create or reopen a review

Use a trusted private directory on one machine with local file locking and hard links. Avoid network drives and synced folders. RSQLite must report a SQLite library of at least 3.51.3. Install RSQLite and withr separately if needed. Only open trusted projects and backups. They contain typed R data and may contain identifying review notes.

Set `input_path` to the actual input file, `recorded_by` to the reviewer's name and `project_dir` to a fresh directory under an existing private parent. Reuse that path and the same source filename on later runs. Open the project and any lookup cache separately in each process. Start workers before opening connections. Never use or close a parent process's connection in a child. Use one project and reviewer per Shiny process. Browser sessions in that process share the reviewer name.

```r
store <- new.env()
for (file in c("curation_snapshots.R", "curation_project.R")) {
  sys.source(system.file("scripts", file, package = "concert", mustWork = TRUE), envir = store)
}

in_review_project <- function(run, create = FALSE, accept_changed = FALSE) {
  p <- store$open_curation_project(project_dir, basename(input_path), recorded_by, create)
  on.exit(store$close_curation_project(p))
  store$with_curation_project(p, run(p), accept_changed = accept_changed)
}
```

### Run a headless review

Set `decisions_path` to a trusted working copy of the recipe with the same input and tags. Set `out_dir` to a fresh review directory separate from any existing ledger workspace. Keep automatic suggestion acceptance off and supply review edits through the project. Use `create = TRUE` once, then omit it.

```r
iteration <- in_review_project(function(p) {
  concert::curate_iterate(decisions_path, out_dir = out_dir)
}, create = TRUE)
```

Wrap `curate_headless()` the same way for a one-off export. Each run records its starting project head before searching. A reviewer edit or a newer publication can invalidate a run. Replay from the latest review after a conflict. Project exports are written privately and promoted only after the final head check. A failed attempt may leave an earlier verified workbook in place.

For iterations, rerun the wrapper with `check_lock = TRUE` inside `curate_iterate()` and the original flags. Require both `current` and `done` before consuming final files. The completion lock is written last. Interrupting file promotion can leave an incomplete set of paths. Rerun the same call with the same output paths and format to repair it. Leave private staging directories, the publication journal and writer database in place. Concurrent runs need separate destinations. Review reports alone do not indicate completion.

### Review in Shiny

```r
in_review_project(function(p) concert::run_app(host = "127.0.0.1"))
```

Upload the same source, apply the same tags and run curation. The app replays saved decisions against the current evidence. It checks for committed revisions every second. If another reviewer saves first, reload and check the evidence before editing again. If the revision changes while Shiny prepares a download, wait for the review to refresh and request the file again. An input or tag change requires explicit review. For an intentional update, make a backup and use `accept_changed = TRUE` for that headless run only. Scope checks and evidence drift still apply. The upload limit stays at 50 MiB.

Opening Shiny inside a project opts in to saving a private copy of the upload and typed session data in `state.sqlite`. A reviewer can keep a draft and the last reviewed session. Recurring saves include cleaning and split choices, tags, search settings, review evidence and harmonization. Use distinct reviewer names in separate processes for independent work. A stale browser cannot overwrite a newer saved session. Protect this directory and every backup like the source data. The reviewer name provides no access control.

The app queues one supervised curation process at a time per Shiny R process. Both full searches and selected-row retries show progress. Set `ctx_api_key` in the launching environment and install ComptoxR before starting Shiny. Install or update any local DSSTox reference before the run. Workers open their own database connections and never install DSSTox during a job.

**Stop curation** and browser disconnects stop the worker or remove its queued request. In a local project, reopen as the same reviewer, choose the saved draft or reviewed session, then choose **Resume curation** or **Resume selected rows**. The saved upload replaces the deleted Shiny temporary file. A previous review stays usable if the new computation fails. Changed source rows, tags, review edits or a newer project head can invalidate a pending result. Inspect the current review before starting again. Outside a project, the temporary resume data lasts only for the connected session.

### Recover an interrupted search

CONCERT checkpoints confirmed answers, including explicit misses, as lookups return. A single answer can cover many repeated rows. The progress count shows cleaned rows with some saved evidence. A row may still need other lookups or review. Set `options(concert.checkpoint_rows = 50L)` before starting to use smaller batches. The default and maximum are 200 distinct queries per checkpoint. Failed or omitted replies remain retryable. The pipeline reassembles results against the full cleaned input so duplicate chemicals, ties and split children retain their scope.

For headless work, rerun the original call with the same project and reviewer, `cache_dir` for a standalone `curate_headless()` run, or `out_dir` for `curate_iterate()`. Input bytes, cleaned data, layout, tags, settings and reference versions determine which batches match. Review `recovery.csv` or the workbook's adjacent `.recovery.csv` and use `strict = TRUE` when unresolved service failures must prevent export. Disabling the shared chemical cache leaves private checkpoints in place.

### Exchange decisions

For migration, start from a reviewed iteration and a separate fresh project. Keep the original ledger and recipe unchanged. In the working recipe remove separate identity decisions, ledger paths, review picks, overrides, flags, review evidence and candidate validation inputs. The importer handles identity decisions and reviewed row flags. Reconcile other edits explicitly before switching workflows.

Inside `in_review_project(function(p) { ... })`, set `previous` to the trusted prior iteration and `ledger` to its JSONL path or legacy list. Register the source and tags, replay the ledger against the original decision input and verify the result on a new run. For legacy flags, pass the exact reviewed table as `flags`.

```r
s <- previous$state
v <- store$project_checkpoint(p, store$project_view(p), input_path, s$tag_map, sheet = s$detection$sheet)
if (!is.null(flags)) v <- store$import_project_flags(p, v, s, flags)
v <- store$import_project_decisions(p, v, s$identity_decision_input, ledger)
store$export_project_decisions(p, fresh_jsonl_path)
```

JSONL carries the identity history. Keep a project backup for flags, working maps, settings and published runs. Check accepted IDs, pending rows and evidence against the original review before retiring any workflow. To roll back, reopen the untouched ledger workspace without the wrapper. Export and reconcile any newer decisions first.

For an individual choice, prepare `event <- store$project_decision(p, v, df, choice)` against the current decision input. Save with `store$commit_project_event(p, event)`. Retry an uncertain save with that same event, including its request ID. A stale edit needs a fresh review. Use `store$project_replay(v, df, "report")` to inspect drift. Reconfirm only after review with `store$reconfirm_project_decision(p, v, df, drift_row, note)` and commit the returned event.

### Publish and back up a project

Set `key` to a stable, unique, nonblank source column and `backup_dir` to a fresh directory. Run after curation. The analytical step builds and checks a closed DuckDB file outside the SQLite write transaction. A changed revision, unresolved review or late result stays available for reconciliation. Only a verified, complete run can advance the current pointer.

```r
run_id <- store$project_request()
status <- in_review_project(function(p) {
  job <- store$prepare_project_snapshot(
    p, iteration, file.path(out_dir, "run_lock.json"), decisions_path, key, run_id
  )
  store$finish_project_snapshot(p, job)
})
receipt <- in_review_project(function(p) store$backup_curation_project(p, backup_dir, archive = TRUE))
```

Use `in_review_project(store$current_project_snapshot)` to retrieve the current receipt. Check the run lock separately for freshness. If publication stops, retry with the same run ID, inputs and revision. A backup can also be made before publication. It copies committed SQLite state online and packs all sealed runs into Zstandard Parquet. Omit `archive = TRUE` for exact DuckDB file copies. Keep the manifest SHA-256 separately. Leave the database, WAL and shared memory files together. Copying a live main file alone can lose decisions.

### Restore a separate copy

Choose a fresh `restore_dir`. The restore verifies the manifest, database and analytical contents before exposing the new project. Rebuilt DuckDB files can have different physical layouts. Check the review before pointing later sessions at the restored path.

```r
restored <- store$restore_curation_project(receipt$manifest, receipt$sha256, restore_dir, recorded_by)
store$project_view(restored)$head
```

Close the inspection connection with `store$close_curation_project(restored)`. Verified backups include project uploads, typed Shiny sessions and committed search batches, even before the first finished review. Keep headless source files, recipes, external references, reports and any ordinary RDS caches separately. Backups exclude temporary work and the disposable lookup cache.

### Optional lookup storage and faster Excel export

Keep RDS for ordinary chemical lookups. For a large, frequently updated cache, use a separate private SQLite path and R 4.5 or newer with Zstandard. Start with an empty cache by passing `create = TRUE` once. Switching does not import RDS answers. Wrap only calls that should use that store.

```r
with_indexed_lookups <- function(run, create = FALSE) {
  db <- store$open_sqlite_store(lookup_path, "cache", create)
  on.exit(DBI::dbDisconnect(db))
  store$with_lookup_store(db, run(), allow_bypass = FALSE)
}
```

For example, use `with_indexed_lookups(function() in_review_project(function(p) concert::run_app()), create = TRUE)`. The normal cache opt-out still applies. The strict example stops on store failure. The helper's default permits a warning and a fresh lookup. Keep the cache separate from project history.

For the large workbook benchmark, load the optional writer once before starting the app. It requires writexl 2.0.1, Rcpp, a C++17 compiler with OpenMP and the minizip and zlib development libraries. Allocate up to four threads per process. Allow room for multiple simultaneous users. Unsupported sheets use the ordinary writer.

```r
sys.source(system.file("scripts", "parallel_workbook.R", package = "concert", mustWork = TRUE), envir = store)
writer <- store$parallel_workbook_writer(threads = 4L)
withr::with_options(list(concert.xlsx_writer = writer), {
  in_review_project(function(p) concert::run_app(host = "127.0.0.1"))
})
```

## Optional read-only DuckDB snapshots

Use a private, ignored directory on persistent local storage with hard-link support. Put the R session's temporary directory on local disk as well. Each connection gets private scratch space. The helper sets DuckDB's memory limit to 1 GB and its temporary directory limit to 2 GB. Peak process memory and allocated disk space can exceed these settings. Check free space before a large build or restoration, including space for R, the original, the archive and the restored copy.

Keep the ledger, decisions, input files and run lock. The snapshot is a historical record of a finished `curate_iterate()` call. A run with pending work can be inspected even when `done` is false. Record new choices in the usual decision workflow.

Use the result returned by that call as `iteration`. Set `out_dir` and `decisions_path` to the paths used for that run. Set `key` to a unique, nonblank source column that remains stable across runs. Preserve leading zeros. Row positions cannot serve as keys. The writer stops if it cannot associate a pending or drift record with one source row. Use the decision revision the run read, or `0L` for an unnumbered legacy ledger.

```r
store <- new.env()
sys.source(system.file("scripts", "curation_snapshots.R", package = "concert", mustWork = TRUE), envir = store)
receipt <- store$write_run_snapshot(
  iteration, lock = file.path(out_dir, "run_lock.json"), decisions = decisions_path,
  key = key, revision = decision_revision, run_id = "run-b",
  path = file.path(out_dir, "run-b.duckdb")
)
stopifnot(identical(store$verify_snapshot(receipt$path), receipt))
```

Use a unique final name per run. The writer checks file hashes, stages privately, checkpoints, closes and verifies the file, then publishes without replacement. Retry the same inputs and revision at the same path after an interrupted publication. A conflict requires investigation. Never open a private build. Keep the receipt separately and compare its file checksum before trusting a copy.

Every table carries `run_id`. `"rows"` holds resolution state and accepted identity. Join review tables on `run_id` and `source_key`. `snapshot_row` records order within a physical table. `candidates` includes direct lookups and normalized suggestions, with source attribution. `evidence` exposes non-null identity fields in long form. A candidate alone never establishes acceptance. `decisions_applied` describes recorded choices, flags and overrides. `table_checks` lists available tables, row counts and checksums. Optional tables include `raw`, `clean`, `cleaned`, `cleaning_audit`, `harmonized`, `harmonization_audit`, `toxval`, `review_evidence` and diagnostic reports.

Use a fresh DuckDB connection from the project root. Replace the two paths and sample key with your own. The first query returns the full run lock, including reference versions and input checksums. The last query compares accepted IDs, consensus IDs and status across runs.

```sql
ATTACH 'output/run-a.duckdb' AS prior (READ_ONLY);
ATTACH 'output/run-b.duckdb' AS current_run (READ_ONLY);

SELECT run_id, done, review_complete, decision_revision, row_count, pending_count, recovery_count,
       source_key_column, source_sha256, run_lock
FROM current_run.runs;

SELECT c.source_key, c.source, c.query, c.cid, c.dtxsid, c.role, r.accepted_dtxsid
FROM current_run.candidates c
JOIN current_run."rows" r USING (run_id, source_key)
WHERE c.source_key = '00001' ORDER BY c.source, c.dtxsid;

SELECT field, value FROM current_run.evidence WHERE source_key = '00001' ORDER BY field;
SELECT * FROM current_run.decisions_applied WHERE source_key = '00001';
SELECT source_key, row_index, pending_type FROM current_run.pending ORDER BY source_key;
SELECT source_key, reason, changed_columns FROM current_run.drift ORDER BY source_key;
SELECT * FROM current_run.recovery ORDER BY snapshot_row;

SELECT coalesce(a.source_key, b.source_key) AS source_key,
       CASE WHEN a.source_key IS NULL THEN 'added'
            WHEN b.source_key IS NULL THEN 'removed' ELSE 'changed' END AS change,
       a.consensus_status AS old_status, b.consensus_status AS new_status,
       a.accepted_dtxsid AS old_id, b.accepted_dtxsid AS new_id,
       a.consensus_dtxsid AS old_consensus, b.consensus_dtxsid AS new_consensus
FROM prior."rows" a FULL OUTER JOIN current_run."rows" b USING (source_key)
WHERE a.source_key IS NULL OR b.source_key IS NULL
   OR a.accepted_dtxsid IS DISTINCT FROM b.accepted_dtxsid
   OR a.consensus_status IS DISTINCT FROM b.consensus_status
   OR a.consensus_dtxsid IS DISTINCT FROM b.consensus_dtxsid
ORDER BY 1;
```

For one project, pass receipts newest first to `store$snapshot_archive_candidates(receipts, keep = 2L, protected = protected_ids)`. Include the current run, pinned baselines and open readers in `protected_ids`. An export may finish before review does. The planner requires both `done` and `review_complete` and skips outstanding recovery work. It cannot discover active readers independently. It never deletes files.

For an eligible receipt, verify its original checksum, then write a new archive directory. Store the returned manifest SHA-256 separately. Restore to a fresh filename and compare against the original before considering retirement. Keep decision history independently of analytical retention.

```r
stopifnot(identical(store$verify_snapshot(older$path), older))
archive <- store$archive_snapshot(older$path, archive_dir)
restored <- store$restore_snapshot(archive$path, archive$sha256, restored_path)
stopifnot(store$check_restoration(older$path, restored$path))
```

## Setup

For a pinned project, set `export CONCERT_SKIP_INSTALL=1` before invoking the runner, including during setup. Otherwise it tries to install the latest release on every invocation and falls back to the installed version if installation fails.

This skill ships inside the concert package. From any repo, locate it with `Rscript -e 'system.file("skills/concert-curate/SKILL.md", package = "concert")'`; do not copy it per repo.

```bash
Rscript -e 'system.file("scripts/curate_loop.R", package = "concert")'   # locate the runner
Rscript <runner> --template <input.csv> <out_dir> [--harmonize]
```

This writes `<out_dir>/decisions.R` with the detected header row, suggested column tags, the pinned reference-list snapshot, and a commented schema example for every other decision object.

## Loop

```bash
Rscript <runner> <out_dir>/decisions.R      # exit 0 = done, exit 2 = rows pending
```

Each run:

1. Read `<out_dir>/status.md`. If it has an `## Error` section, fix the cause in `decisions.R` and re-run.
2. Read `<out_dir>/pending.csv`. One row per unresolved data row. It includes the cleaned name and CAS, CompTox candidates, and, when enabled, PubChem and salt-parent candidates.
3. Add decisions for every pending row (see table below). Prefer a root-cause fix over a per-row pick when one correction clears many rows.
4. Re-run. Curation searches are cached under `<out_dir>/cache/`; changed names or lookup switches require new searches.

Stop after 10 iterations if `pending.csv` is not shrinking. Report what is left and why.

## Decision per pending_type

| pending_type | What it means | Decision object |
|---|---|---|
| `multi_analyte` | Cell names several analytes ("Lead + Zinc"). `suggested_split` shows the parts. | `multi_analyte_resolutions`: `name`, `casrn` (both as shown in `pending.csv`; blank `casrn` matches blank CAS only), `action` (`split`, `keep`, `rename`), optional `value` (rename value, or split parts separated by `;`) and `note` |
| `disagree` | Name and CAS conflict, or a stripped name lacks CAS confirmation. Inspect the IDs, preferred names and tiers in `candidates`. | `review_picks` with the correct `dtxsid`, or `row_flags` if neither candidate is right |
| `suggested` | Scored candidate below the auto-accept bar. `suggested_dtxsid` is CONCERT's pick. | Leave `accept_suggestions <- TRUE` to accept all, or override individual rows with `review_picks` |
| `no_match` | Nothing in CompTox matched. | Fix the name with `value_corrections` or a reference-list override, supply a `review_picks` DTXSID you know, or `row_flags` with `FOLLOW-UP` |
| `identity_drift` | An identity decision in the ledger was recorded against evidence that has since changed (new input, new concert or DSSTox version). The decision was not applied. `drift_decision` shows what it was, `drift_changed_columns` what changed (when the decision carries a snapshot); the rest of the row shows the evidence now. | Review the row again, then use the ledger commands below: `reconfirm` if the decision still holds, `record` to change or withdraw it. |

Row keys are content-based: `name` is the cleaned name, `casrn` the cleaned CAS. Unmatched keys are listed under `## Unmatched decisions` in `status.md`; fix the key rather than adding duplicates.

A measurement that is not one chemical ("Hardness", "Total suspended solids") resolves to a WQX characteristic, not a DTXSID. When concert's `wqx_name` in `pending.csv` is right, confirm it with `row_flags` `VERIFIED`. When another characteristic is right, add a `review_picks` row with `wqx_name` in place of `dtxsid`; the name is checked against the WQX dictionary and an alias becomes its canonical name. Each `review_picks` row carries exactly one of `dtxsid` or `wqx_name`.

A pick or flag covers every row with its `name` (and `casrn`). Rows that clean to the same name sometimes need different answers ("Ammonia, total" and "Ammonia, total (as N)", or one name reported by two sources). Add a column named after an input column, such as `source_label`, to the `review_picks` or `row_flags` table: the row then covers only input rows holding that value. A blank value narrows nothing. Later rows override earlier ones, so a broad row followed by a narrow one works. Do not write a script to apply per-source decisions.

## Identity decision ledger

Row-scoped identity decisions (accept a DTXSID for one source row, or keep it unresolved with a scope) live in a JSON Lines file that `decisions.R` names: `identity_decisions <- "identity_decisions.jsonl"`. Never edit that file and never write a script to change it. Use the runner, after a complete run with the current `decisions.R`:

```bash
Rscript <runner> record <out_dir>/decisions.R batch.csv --by owner
Rscript <runner> reconfirm <out_dir>/decisions.R --expect 3 --note "CAS unchanged; only the preferred name moved" --by owner
```

`batch.csv` has one decision per line: `row_index` (from `pending.csv`), `action` (`accept`, `retain_unresolved`, `withdraw`), `scope`, `conflict`, `selected_dtxsid`, `correspondence` (`TRUE` for `accept`), `reason`, `evidence_reference`; add `name` to pick one part of a split row. The latest line per source row wins, so recording a row again replaces its decision. `--by` names who decided, not who typed. `reconfirm` covers every drifted decision unless `--rows 3,7` narrows it, and refuses when the count is not `--expect`. Both commands write nothing if any decision fails, and both need a re-run to take effect. If the run itself stops on a ledger line (its row no longer exists, or its DTXSID is no longer valid), record a `withdraw` for that `row_index`: a batch of only withdrawals needs no completed run. A `decisions.R` that still holds an R list of decisions is converted once with `Rscript <runner> migrate <out_dir>/decisions.R`.

## PubChem and salt-parent candidates

The template enables `pubchem <- TRUE` and `desalt <- TRUE`. These lookups can take time: PubChem searches each unique unresolved name and fetches synonyms for its CIDs; desalting searches CompTox for eligible parent names. A large unresolved set or changed names can make a run slow. The runner caches unchanged curation searches between runs. Set either switch to `FALSE` in `decisions.R` when its candidates are unnecessary. With `desalt`, resolved rows also get structure-based `parent_*_<workflow>` columns from the chemi standardizer; `desalt_workflows` picks `"qsar-ready"`, `"ms-ready"`, or both (default).

For `no_match` rows, inspect `pubchem_query`, `pubchem_cid_candidates`, `pubchem_dtxsid_candidates`, `parent_name_candidate`, `parent_dtxsid_candidates`, `resolver_dtxsid_candidate`, `resolver_name`, `tied_dtxsids`, and their lookup statuses in `pending.csv`. `tied_dtxsids` lists DTXSIDs that CompTox ranks equally for the name; pick by the analyte the source meant (e.g. acid versus anion). PubChem IDs and parent IDs are leads for review, never accepted resolutions. A parent DTXSID identifies the parent, not its salt. Confirm the correct chemical identity and use `review_picks` only for a verified DTXSID of the original analyte; otherwise correct the name or flag the row `FOLLOW-UP`.

## Root-cause tools, cheapest first

1. `cleaning_steps`: switch off a cleaning step that mangles this dataset (`chiral`, `truncated`, `isotopes`, ...).
2. `reference_list_snapshot$<list>$overrides`: add stop words, block patterns, strip terms, or functional categories. Set `source = "agent"`, `active = TRUE`. `strip_terms` also take `match_mode` (`literal_word`, `literal_exact`, `regex`).
3. `value_corrections`: column-scoped pattern/replacement applied before cleaning. Use for prefixes, suffixes, known-bad CAS values, unit typos.
4. `tag_map`: wrong or missing tags cause most `no_match` rows. Every `Result` needs a `Unit`.

Do not pick a DTXSID you have not seen in `candidates` unless you are certain. Picks are validated against CompTox; unknown IDs abort the run.

## Flags

`row_flags` takes `flag` in `FOLLOW-UP` (needs a human), `BAD` (row is not a chemical or is unusable), `VERIFIED` (you confirmed the existing resolution). Always give a `reason`. Check `row_flag` in `mapping.csv` after the queue closes.

## Harmonization

Set `harmonize <- TRUE` when measurements should be parsed and unit-converted into the ToxVal schema. Then `media`, `source_name`, `corrections`, and the unit/media map snapshots apply. Harmonization warnings appear in the workbook sheets, not in `pending.csv`.

## Done

`done: TRUE` means no row is pending. It does not mean every match is right. Before reporting:

1. Read `## Low-similarity matches` in `status.md`. These are accepted DTXSIDs whose preferred name barely resembles the input name (past misses: "Total PFAS" to "Total Furans", "COD" to "Total Oxygen Demand", "TKN" to nitrogen gas). For each row add `row_flags` with `VERIFIED` if correct, `review_picks` if wrong, or `FOLLOW-UP` if unsure.
2. Compare `preferred_name` in `mapping.csv` with each source name for analogs (methyl vs ethyl, salt vs parent, gas vs ion). Automatic and `accept_suggestions` hits get no other second look.
3. Re-run until the low-similarity section is empty or every row in it is flagged.

Hand off the checked outputs from **Pipeline inputs and targets**. Report any outstanding `FOLLOW-UP` rows even when the queue is complete.

- `mapping.csv` records `identity_status`, `identity_blockers` and `decided_by` (`automatic`, `pick`, `accepted_suggestion`, `identity_decision`, `flag`) alongside the identifiers.
- Keep `run_lock.json` with its run. CONCERT checks the input, decisions, ledger, literal file references and installed versions. Name additional inputs explicitly in `decisions.R`.
- For a trial run that leaves the committed outputs alone, add `--out-dir <scratch_dir> --output <scratch_dir>/curated.xlsx`. Do not copy or rewrite `decisions.R` for this.
- `<out_dir>/replay.R` reproduces the run with one `curate_headless()` call. Include it for reproducibility.

Report: rows resolved by CONCERT, rows you picked, rows you flagged and why, and any reference-list or value corrections you introduced.
