---
name: concert-curate
description: Curate chemical names, CAS numbers and measurements headlessly with CONCERT, or connect existing CONCERT results to an R targets pipeline. Use for identity joins from mapping.csv, checking freshness, and reading harmonized ToxVal Parquet.
---

# CONCERT headless curation loop

## Pipeline inputs and targets

For an existing curation, start here. For a new dataset, follow Setup and Loop, then return here. Keep dataset decisions in `decisions.R` and the identity ledger. Leave package code unchanged.

1. From the curation working directory, run `CONCERT_SKIP_INSTALL=1 Rscript <runner> check <out_dir>/decisions.R` with the project's installed package. If the run used a separate output directory, pass `--out-dir <dir>` and read the results there. Exit 0 means current and done. Exit 3 means rerun the loop. On any other error, diagnose it before continuing. Check that the required output exists.
2. For identity joins, read **`<out_dir>/mapping.csv`** as text. Keep `original_row_id` and the split key `multi_analyte_part_index` when present. Verify join cardinality. Use `dtxsid` as the accepted ID. Preserve blanks, reviewed `wqx_name`, flags and blockers. Never fill a blank from lookup candidates.
3. For harmonized measurements, read **`*_toxval.parquet`** with `arrow::read_parquet()`. Set `harmonize <- TRUE` and `format <- "parquet"` in `decisions.R`. Use `toxval_identity_mode <- "accepted"` when accepted identities are required.
4. In `_targets.R`, follow “Using CONCERT with targets” in `vignette("headless-curation", package = "concert")`. Run `concert::curate_iterate(decisions_path, check_lock = TRUE)` inside a `format = "file"` target with `cue = targets::tar_cue(mode = "always")`. Require `current`, `done` and an existing file. Read the file in a downstream target. Keep review outside `tar_make()`.

If a file is missing or stale, regenerate it with the loop. Never parse Excel sheets to build a mapping or as a fallback. Reserve the workbook for human review and Shiny restore.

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
