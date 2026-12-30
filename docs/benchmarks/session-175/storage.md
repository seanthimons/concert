# Publishing and restoring a review snapshot

**Use DuckDB for questions about a run and Parquet for a verified archive
copy.** At one million rows, a 97.53 MB snapshot compressed to 34.15 MB.
Publishing from a loaded iteration took 93 seconds and the process peaked
at 7.0 GiB of resident memory. Run this work in a separate process with
its own memory and disk budget. Keep it out of the Shiny restore path.

[Run the experiment](../../../scripts/session-benchmark/README.md#run-individual-probes) ·
[All 12 trials](snapshots.csv) · [Synthetic process measurements](storage-resources.csv) ·
[Publication races and recovery](recovery.md#run-publication-and-rollback)

## What the files contain

Each trial started with a trusted iteration, its source files and run
lock. The [writer](../../../inst/scripts/curation_snapshots.R) checked
those inputs and projected the existing decisions and evidence without
making new chemical lookups. The two private runs were copies from the
[pinned replay](README.md#pinned-review-datasets). Counts are resolution
rows, so the 12,143 Janitor input rows become 12,138 after cleaning.

| Input | Rows | Accepted | Pending | Candidates | Evidence values | Parquet files |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Chemical Janitor | 12,138 | 9,584 | 2,554 | 19,143 | 356,177 | 26 |
| Stratum 000001 | 29,720 | 16,548 | 13,168 | 28,286 | 794,164 | 27 |
| Synthetic 100k | 100,000 | 95,000 | 5,000 | 200,000 | 2,700,000 | 20 |
| Synthetic 1M | 1,000,000 | 950,000 | 50,000 | 2,000,000 | 27,000,000 | 20 |

The snapshot stores typed columns once. SQL views expose candidates and
non-null evidence values in long form. Repeated rows count separately.
All trials had zero drift and recovery rows. The original and restored
snapshots agreed on every physical table, view definition and view result.
Comparing by source key found no added, removed or changed rows.

## Sizes and operation times

Three trials per input, with medians in decimal MB and seconds. The archive
includes all Zstandard Parquet parts plus the JSON manifest. Savings use
the ratio of median archive and DuckDB sizes. Each file has its own purpose.
The gzip RDS contains nested R state needed to resume an iteration. The
archive restores the analytical projection. Neither the database nor the
archive replaces the original decision history.

| Input | Iteration RDS (MB) | DuckDB (MB) | Archive (MB) | Space saved | Restored DuckDB (MB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Chemical Janitor | 5.54 | 12.60 | 2.74 | 78.2% | 13.12 |
| Stratum 000001 | 31.08 | 43.27 | 16.78 | 61.2% | 43.79 |
| Synthetic 100k | 15.75 | 12.86 | 3.27 | 74.6% | 12.86 |
| Synthetic 1M | 150.70 | 97.53 | 34.15 | 65.0% | 97.27 |

| Input | Publish (s) | Pack (s) | Restore (s) | Check both copies (s) | Peak publish / restore (MiB) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Chemical Janitor | 7.74 | 2.33 | 2.63 | 3.13 | 407 / 305 |
| Stratum 000001 | 31.25 | 5.50 | 5.93 | 8.41 | 674 / 570 |
| Synthetic 100k | 12.13 | 6.43 | 7.07 | 11.37 | 936 / 483 |
| Synthetic 1M | 92.92 | 54.23 | 62.82 | 102.46 | 7,161 / 1,120 |

* **Publish** starts after loading the RDS and collecting garbage. It
  includes checking the inputs, building privately, checkpointing, closing,
  sealing, reopening for verification and linking the finished database.
* **Pack** verifies the source and writes each table, its schema, row count
  and SHA-256, then publishes the manifest. Save its digest separately.
* **Restore** checks the expected digest, files, schema and counts, rebuilds
  the views and publishes a verified database at a new path. Its bytes can
  differ from the original because the physical layout can change.
* **Check** reopens both sealed databases and checks all columns and both
  derived views, including duplicate counts and NULLs. A final source-key
  comparison runs outside this timer. All 12 trials passed. The source
  database hashes and all 279 Parquet part hashes were rechecked afterwards.

## Resource budget

The Linux process times include startup, reading the iteration where
applicable, extra SQL queries and cleanup. Each row gives median wall and
CPU time and the largest memory and disk measurements over three runs.
The restore process performs packing, restoration, verification and the
source-key comparison. These times already include the operations above.

| Rows | Process | Wall (s) | CPU (s) | RSS (MiB) | Additional disk (MiB) | WAL (MiB) |
| ---: | --- | ---: | ---: | ---: | ---: | ---: |
| 100k | Publish | 20.08 | 19.85 | 936 | 16.96 | 7.19 |
| 100k | Archive and restore | 25.37 | 24.82 | 483 | 19.89 | 7.19 |
| 1M | Publish | 169.97 | 167.91 | 7,161 | 93.02 | 0.19 |
| 1M | Archive and restore | 220.31 | 217.21 | 1,120 | 125.66 | 0.19 |

The disk column counts additional allocated blocks in the private workspace,
including temporary files, open unlinked files and journals. It excludes
the starting fixture and prior trials. Sampling every 100 ms can miss short
peaks. No additional spill was observed in the private temporary directory
during these 12 synthetic processes. The 1 GB DuckDB setting only controls
part of memory use. R also holds the iteration and projected columns.

These runs measure the writer at `b0f4ddb`. Synthetic trial numbers start
at 4 for 100k and 2 for 1M to keep earlier development runs separate. The
first large pilot used a different evidence view. When the source key was
itself evidence, unpivoting could rename the join column. The reported
runs use a separate alias for that key and verify the published column names.

The release treats an untagged `source_dtxsid` as supporting metadata.
An additional [regression case](../../../scripts/tests/test_session_snapshot.R)
found that the snapshot omitted this metadata when the field had no tag.
The writer now keeps both kinds of source IDs without changing the selected
identity. Neither pinned dataset contained the untagged field. The full set of
stored candidate details for each matched the corrected projection.

## Checking a million-row restore

The [paired experiment](verification.csv) used the same three sealed
original and restored database pairs with both methods. The order was
reversed on the second pair. Each check ran in a fresh R process with the
same DuckDB settings. The SHA-256 of each file stayed unchanged across
its check. All six comparisons passed.

| Method | Median wall (s) | Median CPU (s) | Peak RSS (MiB) | Peak scratch (MiB) |
| --- | ---: | ---: | ---: | ---: |
| Whole views | 262.81 | 259.85 | 1,476 | 5,276 |
| Batched evidence | 95.75 | 94.64 | 907 | 0 |

Batching reduced the median verification time by **63.6%** and peak
resident memory by **38.6%**. The full comparison spilled up to
5.15 GiB across the private scratch directory. No spill was observed
with batching at the 100 ms sampling interval.

Both methods verify the typed tables and view definitions. The earlier
method (`8ac8972`) compared each full view twice using `EXCEPT ALL`. The
revised method (`b0f4ddb`) counts rows from one side as +1 and the other
as −1, then looks for any group whose sum differs from zero. This preserves
duplicates and NULLs. It checks the candidate view as a whole and expands
evidence in groups of 32,768 source rows.

The [standalone timer](../../../scripts/session-benchmark/README.md#compare-verification-methods)
covers verification only. The process peaks include startup and file
hashes. The earlier table times a separate check immediately after
restoring the database. The two checks measure the same work in different
processes. Do not add them together.

## Retention decision

All four inputs still have pending reviews. This tested compression on
copies only. **Keep all originals.** The optional
[explicit-path workflow](../../../inst/skills/concert-curate/SKILL.md#optional-read-only-duckdb-snapshots)
does not register a run or delete an older one. Before any future retirement,
exclude active readers, current and pinned snapshots, unfinished work and
runs with recovery items. Preserve the decision history, original evidence
and separately trusted digests. Require a successful restore and comparison
before treating an archive as usable.
