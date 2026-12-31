# Reproduce the local project measurements

The [published results](README.md) compare v0.7.6 (`2f2bdb8`) with
candidate `402a22e` using the runner at `2426dbd`. The release was also
the tip of upstream main at the start of the experiment. The installed
code was unchanged between the candidate and the runner. The [initial
spike](../session-175/README.md) and a four-way development pilot are
separate experiments. Their observations are excluded from these medians.

The host ran Debian 13 on KVM, with four AMD EPYC 9354P virtual CPUs,
15 GiB RAM and local ext4. The environment used R 4.6.1, Rcpp 1.1.2,
RSQLite and SQLite 3.54.1, DuckDB 1.5.5, Arrow 25.0.1, Shiny 1.14.0
and [the same dependencies as the spike](../session-175/packages.csv).
BLAS used one thread. The operating system file cache remained warm.

Run everything from a clean checkout of this branch on Linux. Use the
[isolated library setup](../../../scripts/session-benchmark/README.md) to
install **v0.7.6** and the **candidate** into different empty libraries.
Keep the restored dependencies in `deps`. Include RSQLite, Rcpp, withr
and writexl 2.0.1. The writer uses a C++17 compiler with OpenMP, zlib and
minizip development headers. The SQLite lookup variant needs R 4.5 or later
with Zstandard. Use a private local filesystem with hard links, 16 GiB of
RAM and ample space for the release workbook and scratch files. These
experiments require no API key. Each trial uses fresh simulated inputs.

## Upload through both downloads

```bash
R_LIBS="$deps" bash scripts/session-benchmark/combined.sh \
  "$work/control" "$work/candidate" "$work/combined"
```

Use a new destination. The driver checks both library paths because the
version strings match. It runs one process at a time. Each triple shares
a private cache and input name across three fresh R processes. Cold starts
empty. Warm reads the same input and reuses answers. Append adds 100 new
names and source rows. Every twentieth row deliberately has conflicting
identifiers. The release and candidate receive identical service responses.

| Variant | Processing and export | Review storage | Chemical responses |
| --- | --- | --- | --- |
| `release` | v0.7.6 | Ordinary session | RDS |
| `ordinary` | Candidate with standard writer | Ordinary session | RDS |
| `control` | Candidate with parallel writer | Ordinary session | RDS |
| `project` | Same candidate | SQLite project | RDS |
| `indexed` | Same candidate | SQLite project | Separate SQLite cache |

Shiny uses the actual modules under `shiny::testServer()`. Its review
milestone includes the first server page. Headless runs the corresponding
stages through review. Both finish after harmonization, Excel and ToxVal
Parquet export and any database disconnects. Timers include opening the
project and lookup store. They exclude R process startup, fixture generation,
writer compilation and loading, independent output checks, user think time,
network latency and browser painting. The process measurement also includes
setup and parity hashing. It ends before the independent Python checks.
The parallel writer uses up to four threads and level-six compression.
Compare CPU seconds alongside elapsed time because the standard and
parallel writers use different CPU budgets.

Measure 100,000 and 1,000,000 rows, two interfaces, five variants and
three phases. Rotate the variant order across three trials for 180 runs.
The primary comparison uses medians of whole sessions. First-review time
sums measured stages through review. Take the maximum observed resource
peak across trials. Disk includes open unlinked scratch files. The sampler
stops a child above 8,704 MiB RSS, below 2 GiB of available host memory or
below 4 GiB of free disk. A stopped child cannot contribute a passing run.

For the recorded series the outer loop ran in nine consecutive batches,
one for both 100k workflows and one per 1M workflow in each trial. All
batches shared the same build, writer compilation cache and trial order.
Every triple completed in sequence. The command above runs all nine
batches together.

For a single diagnostic triple, select the library for that variant and
use a fresh parent directory. Change the last argument for another trial.

```bash
mkdir "$work/diagnostic"
R_LIBS="$work/candidate:$deps" python3 -B scripts/session-benchmark/combined.py \
  "$work/diagnostic" shiny 100000 project 1
```

The [runner](../../../scripts/session-benchmark/combined.py) retains the
stage records, resource samples and verification receipts. Temporary
inputs and exports are discarded after checking each series. Verification
checks the following before accepting a phase.

- Row counts, leading-zero source keys, conflicts, group counts, page
  length and exact lookup counts of 3,950, 0 and 395 in phase order.
- [Pinned release digests](../session-175/checks.csv) for identities,
  cleaning audit, ToxVal data and exported Parquet bytes.
- Every decompressed workbook part against [release hashes](workbook-parts.csv).
  ZIP container metadata and clock fields in two XML parts are excluded.
  The comparison covers 24 parts in Shiny and 26 in headless mode.
- [Headless search checkpoints](checkpoint-hashes.csv) against the release
  bytes. The ordinary review and project variants have the same search data.
- Project revisions 1, 1 and 2 in phase order, the source digest and the
  expected database layout. The three parallel variants must use the
  streaming writer. The ordinary candidate must use its default writer.

The driver writes aggregate CSV files to `$work/combined/report`.
To rebuild just the report from all receipts, use a fresh directory.

```bash
R_LIBS="$work/candidate:$deps" Rscript --vanilla scripts/session-benchmark/summary.R \
  "$work/combined/series" "$work/rebuilt" --combined
```

Compute speedup as the matched release median divided by the candidate
median. The fivefold budget is 20% of the release median. Compare
`ordinary` with the release to measure the default processing changes.
Compare `control` with `ordinary` to isolate parallel export. The storage
comparison subtracts the optimized control median in seconds. Positive
values mean extra time. It includes the cost of opening a fresh RSQLite
connection and checking a project. A difference of medians over three
trials is descriptive and can include run-to-run variation.

## Review in Chromium

Use the [Playwright setup](../../../scripts/session-benchmark/README.md#browser-and-transport)
and the **release** headless checkpoints from the
[original series](../../../scripts/session-benchmark/README.md).
The combined driver discards those large temporary files after verification.
Use the same checkpoint for all three comparisons.

```bash
mkdir "$work/browser-results"
for rows in 100000 1000000; do
  checkpoints="$work/series/headless-$rows-release-1/checkpoints"
  for variant in release control project; do
    lib="$work/candidate"
    backend=ordinary
    if [[ $variant == release ]]; then lib="$work/control"; fi
    if [[ $variant == project ]]; then backend=project; fi
    R_LIBS="$lib:$deps" node scripts/session-benchmark/browser.cjs \
      "$checkpoints" "$rows" "$work/browser-results/$rows-$variant.json" "$backend"
  done
done
```

Each build loads the automated baseline in memory before starting its local
server. The project variant also opens a fresh SQLite project before listening.
On each connection the review module attaches its revision watcher, verifies
the source, records or reuses the first checkpoint and checks the displayed
state against the original. The server times include this work. Three fresh
browser contexts share the server. Navigation through the first frame
includes delivery of the widget and its first 25 visible groups. Each visit
also measures five page changes. The first displayed group has to change
and every page must have exactly 25 rows. These measurements overlap the
server work in the full comparison. Do not add them to the pipeline totals.

## Project backups, single edits and recovery

Run the [retention driver](../../../scripts/session-benchmark/project-retention.R)
separately. This uses `curate_iterate()` with its actual run lock.
Each trial restores the same initial SQLite revision into a private
directory. Keep sufficient scratch space for both copies, especially for
the million-row case.

```bash
export R_LIBS="$work/candidate:$deps"
mkdir "$work/storage"
for rows in 100000 1000000; do
  for step in prepare 1 2 3 edit-1 edit-2 edit-3; do
    Rscript --vanilla scripts/session-benchmark/project-retention.R \
      "$work/storage/$rows" "$rows" "$step"
  done
done
```

The numbered trials publish an immutable snapshot, measure ordinary and
compressed backups of that project, restore the compressed copy and check
exact table contents, duplicate multiplicities, derived views, decisions
and current pointers. Both sizes have outstanding review work. Their
snapshots remain in reconciliation. The smaller test fixture also covers
a naturally completed review. Backup sizes include SQLite and the manifests.
Source inputs, RDS checkpoints, user downloads and lookup caches are separate.

Edit trials record one unresolved choice on row 20 of the same input.
They time validation and preparation, durable commit, reading the new revision
from another connection and replay. They check a retry produces exactly one
record, leaves the repeated name on row 1,020 alone and preserves the original
decision history. These timings exclude loading the input checkpoint and
opening the connections.

Combine all browser visits and project trials into a fresh directory.
The collector verifies the variant, page sequence, row count, trial number,
edit target and publication status before emitting the three CSV files.

```bash
Rscript --vanilla scripts/session-benchmark/project-report.R \
  "$work/browser-results" "$work/storage" "$work/project-results"
```

## Simultaneous edits and a live backup

Run the [conflict experiment](../../../scripts/session-benchmark/project-race.R)
on the same local filesystem. Each repetition uses a fresh project.

```bash
for trial in 1 2 3; do
  R_LIBS="$work/candidate:$deps" Rscript --vanilla scripts/session-benchmark/project-race.R \
    "$work/race-$trial"
done
```

Two independent R processes prepare different row decisions from the same
revision for 100 rounds. A separate read transaction sees the original
checkpoint throughout. Each successful writer immediately resubmits the
same prepared request. Only a stale revision counts as an expected refusal.
The timed interval covers the first commit attempt, including lock acquisition
and durability. It excludes preparing the decision and verifying the retry.
The two workers pause at the halfway point while another connection backs
up the live project. Compare the restored history with the exact prefix of
the final history and replay both against the original rows. A successful
trial requires exactly one winner per round, unchanged chemical identities
and a clean SQLite integrity check. The crash tests separately terminate a
worker before and after commit.

## Other checks and private controls

Run the package tests and the installed workflow checks separately.
The post-run tests rebuild the medians from [published sessions](runs.csv)
and compare every time and CPU total with the [stage records](stages.csv).
The [race table](concurrency.csv) stacks the three `results.csv` files
with the trial number as the first column.

```bash
export R_LIBS="$work/candidate:$deps"
python3 -B scripts/tests/test_session_profile.py
for test in scripts/tests/test_{local_project,project_*,parallel_workbook,combined_report}.R; do
  Rscript --vanilla "$test"
done
```

[Review replay](replay.csv), [24 timing records](review-runs.csv) and
[backup comparisons](backup-replay.csv) contain aggregate checks from
two trusted local reviews. The original inputs, user
decisions, cache contents and reviewed records remain private. With access
to an equivalent private fixture, use
[`replay_session(..., project = TRUE)`](../../../scripts/session-benchmark/replay.R)
on a fresh copy with pinned reference versions and blocked network requests.
The check requires identical original fields except for the location of the
parent cache. It verifies the added project view separately. The existing
source flags are replayed and checked against the reviewed scope before import.
For backup verification, call `benchmark_project_backup()` with that
pre-publication project, its saved iteration, lock, recipe and stable source key.

Run each dataset three times for `release`, `control`, `project` and
`indexed` in fresh processes, rotating the order. Here `control` is the
candidate without an attached project. Neither review reached workbook
export, so writer selection does not affect this comparison. Both candidate
project variants attach the same reviewed state. Only `indexed` imports
the disposable response cache to SQLite. Mark any live request as a failure.

The `first` clock stops when the first review tables have been written.
The `elapsed` clock stops when `curate_iterate()` returns. The `persisted`
and CPU measurements add writing the gzip checkpoint. All three elapsed
times start immediately before the iteration, after opening connections,
loading the seed and importing existing flags. Seed import has its own
column. Times are in seconds, peak resident memory in MiB and file sizes
in bytes. No original paths or decisions are in the published table.

One Stratum process stopped after writing the R checkpoint, before saving a
timing record. On a separate copy, the SQLite database and write-ahead log
passed the integrity check. Its revision matched the checkpoint and the
original review fields matched the control. The table uses a complete
replacement measurement in a new directory.
