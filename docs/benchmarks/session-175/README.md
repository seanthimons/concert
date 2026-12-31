# CONCERT session benchmark

This is the original storage spike. See the [follow-up comparison](../session-119/README.md)
for the installed local project, updated processing and parallel Excel export.

**Keep the Shiny review changes.** With a million input rows and the existing
RDS cache, they saved 40–55 seconds to first review and 55–95 seconds through
export. Switching only the lookup cache to SQLite produced no consistent
gain. Export still took the most time and space.

[Reproduce the experiments](../../../scripts/session-benchmark/README.md) ·
[Matched medians and ranges](medians.csv) · [108 runs](runs.csv) ·
[900 stage measurements](stages.csv) · [Output checks](checks.csv) ·
[Review, storage and import probes](probes.md) · [Concurrency and recovery](recovery.md) ·
[Snapshot publication and restoration](storage.md)

To check the published tables from the repository root, run
`Rscript --vanilla scripts/tests/test_session_report.R` with testthat and
dplyr installed. It recomputes session times and savings from the CSVs
and checks the reported hashes, replay counts, restores and writer races.
Rechecking the underlying exports requires the full experiment.

## Decisions for milestone 11

| Component | Recommendation | What changes the decision |
| --- | --- | --- |
| Live sessions | **Pilot on one local host after approval.** Test the same SQLite recorder and replay path in Shiny and headless R. | Independent processes preserved committed choices through restart, cache eviction and worker crashes. Require verified backups, replay and rollback before switching any project. Keep hosted writes off until deployment tests pass. |
| Chemical lookups | **Keep RDS by default.** Trial a separate SQLite cache only for large, frequently updated key sets. | At 100k distinct keys, replacing 100 answers fell from 222 to 7 ms and the checkpointed store shrank 33%. Full reads took 507 vs 163 ms. The smaller session cache grew. |
| Analytical tables | **Allow explicit, read-only DuckDB snapshots.** Keep nested checkpoints in RDS. | A disk-backed comparison took 0.199 s at 1M rows. [Verified Parquet archives](storage.md) used 61–78% less space than DuckDB. Run the writer separately and retain the originals and decision history. |
| Upload limit | **Keep 50 MiB.** | The 43 MB CSV passed, yet one export needed nearly 8 GiB of working disk. Narrow inputs can exceed Excel's row count under the current byte limit. Several faster imports changed cells. |

This is the [#175 decision point](https://github.com/seanthimons/concert/issues/175).
All database trials used private copies or synthetic inputs. The branch
includes the [review changes](../../../R/mod_review_results.R) and an
[optional explicit-path workflow](../../../inst/skills/concert-curate/SKILL.md#optional-read-only-duckdb-snapshots).
Existing projects, caches, JSONL ledgers and chemical rules keep their current behavior.

## Time to review and to finish

Each cell gives **first review / total elapsed seconds**, the medians of
three independent runs. Total includes the normal persistence work and
writing both the XLSX workbook and ToxVal Parquet. Cold starts with an
empty lookup cache, warm replays the same input and append reruns the
whole workflow with 100 new rows. Each phase starts a new R process.
The cache and any checkpoints carry over within that one sequence.

### Shiny

| Rows | Phase | v0.7.6 | Review changes | SQLite lookup | Both |
| ---: | --- | ---: | ---: | ---: | ---: |
| 100k | cold | 31.7 / 79.4 | 26.0 / 85.5 | 32.1 / 93.0 | 36.6 / 85.4 |
| 100k | warm | 29.9 / 83.8 | 33.8 / 89.9 | 35.0 / 86.0 | 30.1 / 84.8 |
| 100k | append | 33.3 / 86.7 | 32.1 / 87.5 | 37.8 / 90.8 | 29.8 / 84.8 |
| 1M | cold | 232.7 / 681.6 | 192.3 / 589.3 | 236.3 / 672.4 | 187.3 / 568.1 |
| 1M | warm | 235.7 / 664.6 | 188.8 / 609.4 | 237.6 / 690.8 | 177.3 / 562.8 |
| 1M | append | 242.4 / 685.7 | 187.7 / 591.1 | 232.5 / 690.2 | 191.6 / 577.9 |

The review changes align evidence by column and reuse column visibility
until the data changes. At 1M they reduced time to first review by 17–23%
and total time by 8–14%. Combining them with SQLite reduced total time by
15–17% relative to v0.7.6. The ranges for these two faster builds overlap.
On its own, SQLite saved 1.3% on cold start and cost 3.9% on warm replay.

At 100k, the review changes reduced CPU use across all three phases, but
the median elapsed totals rose by 1–8%. The cold elapsed range was 65–104 s
versus 78–85 s for v0.7.6. This shared host and three trials per case do
not establish a speedup at that size.

| Rows | Phase | v0.7.6 CPU (s) | Review changes | SQLite lookup | Both |
| ---: | --- | ---: | ---: | ---: | ---: |
| 100k | cold | 75.6 | 64.9 | 79.2 | 66.1 |
| 100k | warm | 72.6 | 63.1 | 72.7 | 66.5 |
| 100k | append | 79.7 | 72.7 | 74.6 | 69.0 |
| 1M | cold | 666.4 | 579.4 | 662.6 | 558.9 |
| 1M | warm | 654.1 | 596.1 | 679.0 | 550.8 |
| 1M | append | 666.1 | 576.3 | 678.4 | 569.2 |

The Shiny measurements run the installed app's server through
`shiny::testServer()`. First review ends when the server returns 25 rows
for the expected representative groups. Reactive rendering occurs while
the curation and harmonization inputs flush. At 1M cold, those stages fell
from 151.6 to 108.4 s and 182.1 to 133.9 s. The short `review` stage reads
the prepared output. Stage medians need not sum to a run median.

A [separate browser test](probes.md#the-first-review-page) began with
the review state loaded. At 1M rows, the time from navigation to 25 displayed
rows fell from **69.59 to 4.25 s**. The first page change fell from 8.64 to
0.10 s. Neither figure includes upload or chemical processing.

### Headless R

| Rows | Phase | v0.7.6 | SQLite lookup | Total time saved |
| ---: | --- | ---: | ---: | ---: |
| 100k | cold | 11.8 / 46.1 | 12.1 / 51.3 | −11.4% |
| 100k | warm | 6.0 / 40.9 | 6.7 / 41.0 | −0.2% |
| 100k | append | 10.4 / 50.9 | 10.0 / 43.7 | 14.2% |
| 1M | cold | 76.4 / 397.6 | 77.3 / 396.9 | 0.2% |
| 1M | warm | 48.4 / 377.3 | 46.0 / 371.4 | 1.6% |
| 1M | append | 73.8 / 387.9 | 77.0 / 402.6 | −3.8% |

The installed `stage_ingest()` through `stage_export()` workflow reaches
first review when `stage_review()` returns. Positive percentages mean less
time. The 100k append improvement reversed at 1M. The small number of
distinct lookups and the cost of harmonization and export limit the value
of a faster cache.

## Memory and disk

Maxima in **MiB** across all phases and repeats. The review and export
columns give peak resident memory from the start through each step.
The full process also computes parity hashes after export. The workspace
includes prior files in the sequence, temporary files, open unlinked
workbook data and database journals. Linux sampling at about 100 ms can
miss shorter peaks.

| Rows | Build | Through review | Through export | Full process | Workspace |
| ---: | --- | ---: | ---: | ---: | ---: |
| 100k | Shiny, v0.7.6 | 593 | 1,125 | 1,257 | 776 |
| 100k | Shiny, Review changes | 588 | 1,162 | 1,281 | 789 |
| 100k | Shiny, SQLite lookup | 663 | 1,123 | 1,211 | 781 |
| 100k | Shiny, Both | 662 | 1,209 | 1,288 | 790 |
| 100k | Headless, v0.7.6 | 482 | 725 | 862 | 788 |
| 100k | Headless, SQLite lookup | 454 | 795 | 902 | 795 |
| 1M | Shiny, v0.7.6 | 2,278 | 6,183 | 7,240 | 8,103 |
| 1M | Shiny, Review changes | 2,273 | 6,693 | 7,795 | 8,097 |
| 1M | Shiny, SQLite lookup | 2,237 | 6,221 | 7,276 | 8,103 |
| 1M | Shiny, Both | 2,297 | 6,252 | 7,288 | 8,104 |
| 1M | Headless, v0.7.6 | 2,125 | 5,087 | 6,147 | 8,111 |
| 1M | Headless, SQLite lookup | 2,154 | 5,073 | 6,196 | 8,107 |

The faster review used roughly the same peak memory through first review.
Its largest Shiny export used **6.54 GiB**, above the release peak of
6.04 GiB. Do not budget more concurrent sessions on the strength of the
timing improvement. Cold export at 1M took 264.1 s on release Shiny and
202.2 s headlessly. The final workbook was 568–569 MB and ToxVal Parquet
was 1.06 MB on this highly repetitive input. They contain different tables.
The lookup WAL peaked at 655,112 bytes cold and 168,952 on append.

The [optional snapshot](storage.md) was measured separately. At 1M rows,
publishing the loaded iteration took 92.92 s and the process peaked at
7.0 GiB. Archiving reduced the 97.53 MB database to 34.15 MB. Restoring
the archive took 62.82 s and independently checking both copies took
102.46 s. All 12 restores matched, including the two private datasets.
In a [separate comparison](storage.md#checking-a-million-row-restore),
batching the evidence check cut median verification time by 63.6% and
the sampler detected no temporary spill with batching.

## Chemical and export checks

* Five input columns, eight-digit source keys, 1,000 distinct names, 950
  distinct CAS numbers and two lookup candidates per row. Every twentieth
  name deliberately disagrees with its CAS match. The 1M runs preserved
  all 50,000 conflicts. Appending adds 100 names, 95 CAS numbers and five
  conflicts. The fixture tests repetition and does not model a million
  distinct chemicals.
* Fixed responses covered 3,950 cold keys, zero warm keys and 395 new keys
  on append, including details and synonyms. A [separate search test](lookup-modes.csv)
  produced one result digest across all 30 observations. Disabling the
  cache requested all 1,000 terms, re-enabling it reused every answer, and
  refresh requested all 1,000 again. [Network and outage probes](probes.md#chemical-lookup-storage)
  are separate.
* All 108 phases matched the release for source keys, lookup IDs,
  consensus, status and cleaning audit. Within each workflow, ToxVal and
  Parquet hashes matched, including cold versus warm. Across workflows,
  the release uses `input` headlessly and `input.csv` in Shiny. The
  [comparator](../../../scripts/session-benchmark/summary.R) recomputed
  both source hashes and compared every other exported field for all
  100,100 and 1,000,100 appended rows. Each workbook passed ZIP integrity
  and raw worksheet length checks. This does not establish byte identity
  of XLSX files.

### Pinned review datasets

All [12 warm replays](replay.csv) matched their original checkpoints.
Chemical Janitor had 12,143 input rows and 12,138 resolution rows.
It retained **9,584 accepted identities, 2,554 pending items and 861 groups**.
Stratum batch 000001 had 29,720 inputs and retained **16,548 accepted
identities, 13,168 pending items and 13,168 groups**. Neither dataset
required recovery. No request reached a live service.

| Dataset | Lookup | First review (s) | Iteration (s) | With persistence (s) | CPU (s) | Peak MiB | Seed import (s) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Chemical Janitor | RDS | 11.55 | 17.75 | 19.97 | 35.81 | 1,092 | — |
| Chemical Janitor | SQLite | 10.69 | 17.38 | 19.81 | 34.01 | 1,115 | 4.45 |
| Stratum | RDS | 28.08 | 48.99 | 56.52 | 75.29 | 1,311 | — |
| Stratum | SQLite | 27.88 | 47.99 | 55.35 | 71.37 | 1,377 | 4.12 |

Each row summarizes three fresh processes with a copied response seed.
The first measurement ends when review tables have been written. The
iteration includes harmonization, grouped review, both deferrals and shadow
reports. Persistence adds the gzip RDS checkpoint. CPU covers this full
interval and can exceed elapsed time. Peak is the largest process high-water
mark through persistence. The one-time SQLite seed import is separate.
The RDS runs used v0.7.6. The SQLite runs used the corrected evidence
checks at `e2a6709`. Median time through persistence fell by 0.16 s on
Janitor and 1.17 s on Stratum. The ranges overlapped for both datasets.

The [replay check](../../../scripts/session-benchmark/replay.R) compared
every returned value, including every state field except the relocated
parent cache path. That covers source keys, candidate and decision evidence,
accepted IDs, pending rows and groups, drift, recovery, cleaning audits,
harmonization, ToxVal state and shadow reports. The original checkpoint and
report checksums still matched after replay. Both controls have pending work.
Only the synthetic sessions exercise final export at scale.

## Measurement conditions

* Debian 13 on KVM, four AMD EPYC 9354P virtual CPUs, 15 GiB RAM, local
  ext4. R 4.6.1, ComptoxR 4.0.9, DuckDB 1.5.5, SQLite 3.54.1.
  [Installed and locked versions](packages.csv). BLAS, OpenMP and the
  snapshot writer used one thread. Runs were serial, with the build order
  varied across repeats. Operating system file caches remained warm.
* Control [v0.7.6](https://github.com/seanthimons/concert/releases/tag/v0.7.6)
  at `2f2bdb8`, also the upstream main commit at measurement. Review build
  `9b224a0`, fixed timing driver `06b2f62` and snapshot build `b0f4ddb`.
  The current trial adapter adds a journal guard, an opt-in cache bypass
  and a fix for [stale local search results](probes.md#when-later-evidence-changes-an-earlier-match)
  discovered with changing evidence. Timing runs fail on cache errors.
* The packaged reference cache was Git tree `37755fe5acff`. DSSTox was
  `2026-09-21`. Private control runs also used CICHEM `2026q4_r1`.
  The synthetic matrix disabled CICHEM and PubChem lookups.
* Time sums the instrumented stages in each run, including SQLite open and
  close where applicable. `process_s` separately includes startup, fixture
  creation and in-process verification. External workbook checks ran after
  exit. Failed pilot scripts and interrupted runs were excluded. Only whole
  cold, warm and append sequences with three verified receipts counted.

## Suggested migration order

1. Start [#119](https://github.com/seanthimons/concert/issues/119) with
   shared recording and replay, expected run and revision, unique request
   IDs, evidence drift checks and an explicit migration and rollback drill.
   Preserve list inputs and JSONL import and export. Require the
   [recovery tests](recovery.md) before enabling writes. Local median commit
   latency was 3 ms. A held writer produced a visible failure after about
   0.4 s. Posit Connect and shinyapps.io remain unverified.
2. Use those same boundaries for [#177](https://github.com/seanthimons/concert/issues/177)
   and for resume and checkpoints in [#28](https://github.com/seanthimons/concert/issues/28)
   and [#30](https://github.com/seanthimons/concert/issues/30). Register only
   verified immutable runs. Reconcile late workers and retain prior readers.
3. Test raw and clean table handles and streaming ingestion first. Keep
   release parsing available for [incompatible inputs](probes.md#ingestion-and-limits).
   Move selected deduplicated steps only where output and audit match.
   Keep `resolution_state` in R and evaluate paging last. The current
   in-memory group page took 0.20 ms versus 4.38 ms for a SQL query.
4. Keep output parity, replay after restart, stale edits, crash points,
   corrupt copies, archive restoration and workbook boundaries in regression
   tests. Track first review, browser latency, export RSS and temporary disk
   on a stable host. Use repeated timings to investigate changes, with
   correctness failures blocking rollout.

Allow **7–10 engineering days** for a comparable spike including recovery
and concurrency, up from the original 3–5 days for profiling. That estimate
excludes live conversion and deployment tests, which require access to the
target hosts.
