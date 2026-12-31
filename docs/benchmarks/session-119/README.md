# Local review projects and large exports

**Shiny met the 5× goal at one million rows with the SQLite project and
parallel Excel writer.** The median cold session took **119.9 seconds**
through both downloads, down from **708.9 seconds** on v0.7.6. All nine
paired Shiny project runs at this size beat 5×. Smaller inputs and headless runs improved
by less. The [original spike](../session-175/README.md) measured an earlier
build with different optimizations.

Use [SQLite for shared review history on one host](../../../inst/skills/concert-curate/SKILL.md#optional-local-review-projects).
Keep ordinary lookups in RDS. Enable the [parallel writer](../../../inst/skills/concert-curate/SKILL.md#optional-lookup-storage-and-faster-excel-export)
when the host can spare four threads. Keep read-only DuckDB snapshots for
analysis and use verified compressed Parquet copies for retention. Existing
projects and lookup caches require no migration. Keep the 50 MiB upload cap
and check [Excel row limits](../session-175/probes.md#ingestion-and-limits) separately.

[Methods and commands](methods.md) · [60 medians and ranges](medians.csv) ·
[180 sessions](runs.csv) · [1,476 stages](stages.csv) · [Release checks](checks.csv)

## Upload through Excel and ToxVal Parquet

Each time is the median in seconds of three complete runs. The release
and updated defaults use the standard Excel writer. Parallel uses the same
processing with the optional writer. Project adds SQLite for review state.
Indexed also moves the lookup cache to a different SQLite file. Speedup
compares Project with the release. Warm repeats the input and append reruns
the workflow with 100 new names and rows.

| Workflow | Rows | Phase | v0.7.6 | Defaults | Parallel | Project | Indexed | Project speedup |
| --- | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Shiny | 100k | Cold | 72.8 | 36.1 | 19.0 | 20.6 | 21.2 | 3.54× |
| Shiny | 100k | Warm | 74.4 | 33.6 | 19.0 | 19.3 | 21.8 | 3.85× |
| Shiny | 100k | Append | 76.7 | 33.9 | 19.1 | 20.1 | 19.0 | 3.83× |
| Shiny | 1M | Cold | 708.9 | 306.6 | 109.1 | 119.9 | 114.5 | **5.91×** |
| Shiny | 1M | Warm | 724.5 | 287.3 | 105.0 | 116.9 | 113.4 | **6.20×** |
| Shiny | 1M | Append | 722.7 | 300.0 | 109.5 | 111.5 | 116.9 | **6.48×** |
| Headless | 100k | Cold | 45.0 | 29.9 | 14.8 | 16.2 | 17.0 | 2.78× |
| Headless | 100k | Warm | 39.8 | 26.1 | 11.7 | 11.5 | 12.4 | 3.47× |
| Headless | 100k | Append | 44.6 | 28.7 | 13.8 | 14.2 | 14.1 | 3.14× |
| Headless | 1M | Cold | 428.8 | 272.0 | 103.9 | 110.2 | 108.9 | 3.89× |
| Headless | 1M | Warm | 395.0 | 262.9 | 92.4 | 89.8 | 87.8 | 4.40× |
| Headless | 1M | Append | 440.4 | 282.7 | 106.6 | 109.0 | 107.7 | 4.04× |

The input repeats 1,000 chemical names and 200 result strings with one
identifier conflict per 20 rows. Service responses are fixed. Timers include
opening and closing the stores and the work of the Shiny server. They exclude
startup, independent verification, network latency and browser painting.
Writer setup took 4.605 s on first compilation and a median 0.081 s across
108 loads, timed separately. The release and updated defaults each use
a serial writer. Results describe one session at a time.

In a separate calculation that includes R startup, fixture creation, writer
setup and in-process output hashing, the million-row Shiny medians still
cleared 5×. Cold took 726.1 s on the release and 136.4 s with the project
(5.32×). Warm and append reached 5.56× and 5.76×. These are the sampled
R process times in [runs.csv](runs.csv), before independent file checks.

## What saved time

On a cold million-row Shiny run, the first server page was ready at **56.3 s**
with the project, down from **243.3 s**. Paging cleaned tables on the server
and reusing repeated conversions reduced the work before export. The standard
writer still took most of the remaining time. These are individual stage
medians in seconds. They need not add to a whole-session median.

| Shiny at 1M, cold | Curation | Harmonization | Both exports | Session CPU seconds |
| --- | ---: | ---: | ---: | ---: |
| v0.7.6 | 160.6 | 187.4 | 278.9 | 692.3 |
| Updated defaults | 34.1 | 12.5 | 238.6 | 290.8 |
| Parallel | 32.4 | 10.8 | 44.1 | 178.4 |
| Project | 36.0 | 11.3 | 50.5 | 199.0 |

The project added **2.0–12.0 s** to the million-row Shiny medians relative
to the same parallel build without a project. The difference includes
variation in other stages. A cold project open took 1.02 s. Moving lookup
answers to SQLite had mixed effects and grew the small cold cache from
403 to 553 kB. Consider it for [large caches with frequent partial updates](../session-175/probes.md#chemical-lookup-storage).

Peak Shiny workspace across the million-row runs fell from **7.91 to
1.10 GiB** with the parallel writer and project. The updated standard writer
still needed 7.91 GiB. Peak process memory, including verification, fell from
7.09 to 4.95 GiB. The cold Excel download grew from 569.0 to 570.1 MB.
Budget for simultaneous users and keep the standard writer available for
unsupported sheets.

## Opening a review in Chromium

The [18 visits](browser.csv) began with the automated baseline already in
memory. First view includes widget delivery and rendering 25 groups.
The first page change is measured separately. Each cell is a median of
three visits. Later page times pool the other four changes per visit.

| Rows | Variant | First view (s) | First page change (ms) | Later pages (ms) |
| ---: | --- | ---: | ---: | ---: |
| 100k | v0.7.6 | 7.10 | 722 | 93 |
| 100k | Updated, no project | 2.66 | 110 | 93 |
| 100k | Updated, SQLite project | 2.16 | 144 | 98 |
| 1M | v0.7.6 | 56.12 | 7,360 | 93 |
| 1M | Updated, no project | 5.41 | 142 | 100 |
| 1M | Updated, SQLite project | 4.59 | 120 | 92 |

Most of the 12.2× first-view gain at 1M happened before the widget reached
the browser. The median time from delivery to first frame went from 277 to
230 ms. These visits overlap work measured by the session benchmark. The
updated variants share the rendering path. Their difference alone does
not establish that SQLite accelerates rendering.

## Retaining the review

All [synthetic restores](storage.csv) and [copies of the two saved reviews](backup-replay.csv)
retained their decisions, pending work and logical tables. A plain backup
contains SQLite, the immutable DuckDB snapshot and a manifest. The compact
backup keeps SQLite and replaces the snapshot with Zstandard Parquet and
restore metadata. The last column includes one copy of the separate RDS
checkpoint on each side. Source files, lookup caches and downloads stay
outside both totals. Sizes are medians in decimal MB.

| Review | Plain | Compact | Saved | RDS checkpoint | Saved with RDS |
| --- | ---: | ---: | ---: | ---: | ---: |
| 100k rows | 12.89 | 3.30 | 74.4% | 15.32 | 34.0% |
| 1M rows | 97.30 | 34.18 | 64.9% | 146.44 | 25.9% |
| Chemical Janitor | 12.89 | 2.78 | 78.5% | 5.54 | 54.9% |
| Stratum | 43.56 | 16.81 | 61.4% | 31.08 | 35.8% |

At 1M, snapshot publication took 126.3 s. Plain backup took 41.6 s,
compact backup 90.4 s, restore 62.5 s and the independent comparison
102.1 s. Run archival work outside the interactive request. Retain the
original and the exact R checkpoint until the restored copy passes
verification. All four reviews had unresolved rows and correctly remained
in reconciliation.

## Editing and recovery

| [Single edit](edits.csv) | Prepare (ms) | Commit (ms) | Read from second connection (ms) | Replay (ms) |
| --- | ---: | ---: | ---: | ---: |
| 100k | 62 | 22 | 2 | 14 |
| 1M | 238 | 44 | 3 | 178 |

These medians exclude loading the checkpoint and opening the connections.
The edit retained an unresolved row and left a repeated occurrence alone.
A retry produced one record. An attached Shiny session polls for new
revisions once per second.

In [three writer races](concurrency.csv), each of 300 competing pairs
produced one commit and one stale rejection. All 300 winner retries were
idempotent. A reader remained at revision 1 while writes advanced to 101.
Each live backup restored revision 51. The 95th percentile of successful
commit time ranged from 10 to 14 ms in this 200-row contention test.
Use a trusted local filesystem on one host. Process interruption tests
do not establish power-loss recovery or safety on a network share.

## Replaying saved work

The [24 offline replays](review-runs.csv) used captured answers for two
real reviews. The following medians include writing the gzip RDS checkpoint.
Both reviews stop with pending rows, so faster workbook export has no
effect. The observed savings were **11.5% for Chemical Janitor** and
**7.4% for Stratum** with the SQLite project.

| Review | v0.7.6 (s) | Updated without a project (s) | Project (s) | Indexed (s) | Project speedup |
| --- | ---: | ---: | ---: | ---: | ---: |
| Chemical Janitor | 24.06 | 21.80 | 21.30 | 21.45 | 1.13× |
| Stratum | 61.19 | 58.03 | 56.68 | 56.90 | 1.08× |

All original state fields and outputs matched apart from the temporary
cache path. The [review checks](replay.csv) cover identities, source keys,
pending groups, evidence, cleaning audits, harmonization and shadow results.
Chemical Janitor retained 9,584 accepted identities and 2,554 pending items
in 861 groups. Stratum retained 16,548 accepted identities and 13,168 pending
items in 13,168 groups. Both datasets had zero recovery rows and zero
live requests.

## Existing Shiny limitation

Both v0.7.6 and the installed candidate can clear the cleaned table when
cleaning extracts a CAS number from a name. The [cleaning module](../../../R/mod_clean_data.R)
stores the rows and adds a tag. The [app](../../../inst/app/app.R) sees the
tag change and resets the cleaned data. In a separate 1,200-row check with
six-digit synthetic names, the table went to zero rows on both builds.
The input file stayed intact. The timed fixture uses four-digit names and
does not exercise this reset. No extraction or tagging rule was changed.

## Verification

All 180 synthetic sessions matched the [v0.7.6 checks](../session-175/checks.csv)
for chemical identities, cleaning audits, ToxVal data and exported Parquet
bytes. The driver verified [headless search checkpoint bytes](checkpoint-hashes.csv)
and 4,500 decompressed [workbook components](workbook-parts.csv), excluding
ZIP metadata and timestamps in two XML files. This tests the measured
inputs and leaves the original chemistry and acceptance rules in place.

Run `Rscript --vanilla scripts/tests/test_combined_report.R` from the
repository root to recompute the published session totals and medians and
check the replays, backups and races. Follow the [full method](methods.md)
to recheck the underlying files. The [local workflow guide](../../../inst/skills/concert-curate/SKILL.md#optional-local-review-projects)
covers ledger imports, rollback, optional storage and the writer.
