# Where the time and space went

[Reproduction instructions](../../../scripts/session-benchmark/README.md) ·
[Median, minimum, maximum and sample count](probes.csv) · [Reader checks](readers.csv) ·
[Package versions](packages.csv)

These experiments isolate parts of [the session benchmark](https://github.com/seanthimons/concert/issues/175).
Adding their times would double count work. Elapsed times below are medians.
On the shared host, CPU time and the range across repeats help distinguish
computation from scheduling delays.

## The first review page

Chromium 161.0.8219.4, 1280 × 800, three fresh contexts per build and size.
A local Shiny server started with the review state already loaded. The clock
ran from navigation until the animation frame after 25 rows appeared. The
first switch and four subsequent switches per visit also required 25 rows
and a changed first row. These times exclude ingestion and curation.

| Rows | Installed review build | First view (s) | First switch (ms) | Later switches (ms) |
| ---: | --- | ---: | ---: | ---: |
| 100k | v0.7.6 | 9.764 | 1,368 | 137 |
| 100k | Aligned fields by column | 2.842 | 877 | 115 |
| 100k | Also reuse column visibility | 2.662 | 138 | 102 |
| 1M | v0.7.6 | 69.587 | 8,639 | 110 |
| 1M | Aligned fields by column | 7.453 | 7,906 | 95 |
| 1M | Also reuse column visibility | 4.253 | 101 | 89 |

At 1M rows, delivery fell from 69.26 to 4.04 seconds. The browser's own
delivery-to-frame time fell from 327 to 281 ms. Most of the wait was in R.
The initial implementation looked up each row's preferred evidence field in
a loop. The first change (`39d49bc`) selects by column, preserving explicit
source preference, the registered order of matching identifiers, empty
strings and the legacy fallback. The first interaction still scanned every
column twice to decide what to display. The second change (`9b224a0`)
shares that calculation until the data changes and checks the first value
before scanning a whole column. Neither change uses SQLite or DuckDB.

Three independent `shiny::testServer()` runs also checked the representative
row map, complete display frame, visible columns and serialized first page
for equality. Each run changed a non-chemical note, then flushed the app.
At 1M rows, alternating frame assignments cost 6.59 ms and allocated 8.0 MB
in R. Copying and editing one column cost 13.88 ms and 8.0 MB. Assigning a
run/revision handle cost 0.036 ms with no allocation detected by `bench`.
Invalidating the display cost much more than the assignment.

| 1M review module | First wall / CPU (s) | Edit to refreshed view, wall / CPU (s) | Column toggle CPU (s) |
| --- | ---: | ---: | ---: |
| Release | 80.89 / 57.50 | 79.44 / 55.59 | 8.03 |
| Release with SQL grouping | 74.98 / 59.79 | 98.37 / 60.72 | 8.68 |
| Optimized R | 4.19 / 3.34 | 5.23 / 2.82 | 0.010 |
| Optimized R with SQL grouping | 2.73 / 2.43 | 2.48 / 1.90 | 0.037 |

The SQL grouping experiment reduced grouping time on optimized R from
1.70 to 0.34 seconds. Once 1,000 representative rows were in memory,
slicing a 25-row page took 0.20 ms versus 4.38 ms querying DuckDB.
Keep the current grouped page path. Test high-cardinality review sets and
filter changes before adopting SQL grouping. The analogous CAS experiment
was slower in SQL, 0.229 versus 0.154 seconds at 1M. It preserved the
10,000 deliberately induced repairs and their row-level audit records.

## Chemical lookup storage

The key-count experiment varies the number of **different** lookups
independently of input row count. Every twentieth key is a confirmed miss.
The prototype indexes source/context and query in a separate SQLite file.
Each row points to a checksummed, Zstandard-compressed block of up to 256
answers. Measurements include decoding matching blocks. The same typed
answer may have multiple candidates. New storage is never shared with the
project decision log.

| Distinct keys | Operation | Release RDS (ms) | Trial SQLite (ms) |
| ---: | --- | ---: | ---: |
| 1k | Populate / read all | 8 / 2 | 52 / 9 |
| 1k | Append / refresh 100 | 5 / 16 | 9 / 16 |
| 25k | Adjacent / scattered 100 | 29 / 30 | 4 / 64 |
| 25k | Append / refresh 100 | 71 / 140 | 8 / 22 |
| 100k | Populate / read all | 98 / 163 | 1,422 / 507 |
| 100k | Adjacent / scattered 100 | 140 / 113 | 5 / 58 |
| 100k | Append / replace 100 | 196 / 222 | 11 / 7 |
| 100k | Refresh 100 | 651 | 11 |

Across three fresh stores, population and append ran once per store.
Reads, replacements and refresh ran five times per store. After checkpoint,
the 100k-key store occupied 9.04 MB versus 13.43 MB for RDS, 33% less.
The SQLite WAL alone reached 9.10 MB during population. Allow for transient
space and checkpointing. The much smaller full-session cache occupied
598,016 bytes in SQLite versus 443,081 in RDS after append. Row count alone
does not predict the benefit.

No network latency is included. A separate three-run public-service check
after the ComptoxR diagnostic gave median 141 ms for one exact-name GET and
82 ms for a five-name bulk POST. These smoke checks do not predict bulk
throughput. Two simulated 503 responses left 52 requests in recovery on the
first iteration and zero on retry. Tests also cover unanswered versus
confirmed-missing keys, changed source context, invalidation, an interrupted
refresh and explicit opt-out.

### When later evidence changes an earlier match

An initial SQLite trial **reused a stale ID**. One batch had a local
agreement. A separate session then found a second equally ranked ID for
the same name. On reopening the first batch, v0.7.6 sent the row back to
review. The trial reused its saved search because the RDS file it watched
had not changed. Fixed-response runs with unchanged evidence missed this case.

The [regression test](../../../scripts/tests/test_session_evidence.R)
now runs the whole sequence with mocked services. The default RDS key
retains the same two file checksums. The trial checksums the verified
individual SQLite answers for the active service and keeps the per-batch
file checksum. The corrected trial and RDS returned identical complete
review rows, including the conflict, with one individual lookup each.
Changing the local snapshot forced a fresh check. A damaged answer block
stopped reuse. The older build refuses this experimental combination.

We measured the extra work of checking for later evidence before reusing
a search with local ties enabled. Each store held the same keys, including
5% confirmed misses. No per-batch file was present. These are warm checks
after population, with five checks per store in three fresh runs. The
[90 measurements](evidence-cost.csv) use millisecond resolution.

| Distinct answers | RDS median (range), ms | SQLite median (range), ms |
| ---: | ---: | ---: |
| 1k | <1 (0–1) | 7 (5–16) |
| 25k | 6 (5–6) | 102 (97–119) |
| 100k | 25 (24–26) | 411 (331–567) |

The trial decoded and verified all matching blocks before hashing the
answers. Its fast indexed updates do little for a check that reads the
entire source. Keep this cost in the adoption decision. The synthetic
session matrix disables local CICHEM ties, so these timings are separate.

## Large tables and nested checkpoints

Each engine queried the same 48-column resolution frame plus a second
source-key/status table. Queries returned 25 full rows near the middle,
status counts, the 50,000 conflicts with both IDs, or one added, one
removed and 1,000 changed keys. The driver verified values and types
against R, preserving page order and sorting unordered answers for comparison.
Times include fetching the answer into R. Disk connections were open and
file caches were not flushed. RDS includes loading the pair on each query.

| 1M rows, elapsed seconds | Page | Counts | Conflicts | Comparison | Build pair (s) | Pair (MB) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Resident R | 0.028 | 0.020 | 0.077 | 0.333 | — | — |
| DuckDB in memory | 0.003 | 0.057 | 0.059 | 0.199 | 4.38 | — |
| DuckDB on disk | 0.005 | 0.008 | 0.046 | 0.199 | 11.60 | 24.92 |
| Arrow over Zstandard Parquet | 1.343 | 0.240 | 0.266 | 0.541 | 4.77 | 5.41 |
| Reopen gzip RDS | 11.302 | 10.961 | 9.579 | 12.449 | 9.35 | 9.20 |

Queries ran seven times per engine, three for RDS. Each build was timed
once. At 100k rows the same comparison took 57 ms resident, 20 ms on disk,
17 ms in-memory DuckDB, 106 ms in Arrow and 770 ms reopening RDS. These
are two-table experiments. [Full immutable snapshots](storage.md) also include run
metadata, audit and evidence.

The actual nested 1M-row checkpoint round-tripped with `identical()` three
times per codec. Uncompressed it occupied 512.05 MB. Gzip used 6.81 MB
and took 13.33 seconds to write and 9.24 to read. Zstandard used 3.32 MB
and took 8.13 and 5.25 seconds. Keep typed RDS for nested state. R's
[Zstandard support](https://stat.ethz.ch/R-manual/R-devel/library/base/html/readRDS.html)
requires R 4.5 or later and OS support. CONCERT still supports R 4.4.
Retain a compatible codec and a reader test before changing any default.

## Ingestion and limits

Three reads per size and format. Numbers are seconds. The text columns
use `header = FALSE` or its equivalent so the release's header detector
still sees the first row. The DuckDB table timer ends before a separate
full readback. Every timed text path below reproduced every cell on the
simple synthetic files.

| Rows | Format | Release | rio / readxl text | DuckDB text to R | DuckDB table |
| ---: | --- | ---: | ---: | ---: | ---: |
| 100k | CSV | 0.258 | 0.057 | 0.110 | 0.117 |
| 100k | XLSX | 1.258 | 0.449 | 0.428 | 0.431 |
| 1M | CSV | 2.501 | 0.356 | 0.623 | 0.516 |
| 1M | XLSX | 11.941 | 5.180 | 4.539 | 5.524 |

The simple files hide compatibility failures. Automatic DuckDB and rio
each failed exact comparison on all 11 edge fixtures. DuckDB text and
table paths matched 7 of 11, including comma, semicolon, tab, pipe, BOM,
a short row and the ordinary preamble. Windows-1252 failed to parse.
A backslash-escaped quote after a title, padded whitespace and Excel dates
changed values. Correctly detecting a header does not guarantee identical
raw cells. Keep release parsing as the fallback and test for preservation
of leading zeroes, missing values, types and the raw header before rollout.
The isolated 1M importer comparison peaked at 4,391 MiB. The comparison
used the signed [DuckDB Excel extension](https://duckdb.org/docs/1.5/core_extensions/excel)
for 1.5.5 on Linux x86-64.

A local Shiny file input accepted 52,428,800 bytes and rejected 52,428,801.
That check used zero-filled uploads to isolate transport. The 43,000,038-byte
CSV went through the actual pipeline. File size cannot protect the workbook
path. With a header, the writer produced a CRC-valid sheet ending at
`A1048576` for 1,048,575 data rows. It refused 1,048,576 and 1,048,577
data rows without publishing a file, consistent with the
[worksheet limit](https://support.microsoft.com/en-us/excel/excel-specifications-and-limits).
A narrow CSV can cross that boundary below the existing byte cap.

Width matters too. One-row exports at 16,383 and 16,384 columns retained
their final values at `XFC2` and `XFD2`. The writer refused 16,385 columns
and left the previous workbook byte-identical. The v0.7.6 Shiny preflight
rejects an exact 16,384-column frame even though the writer can save it.
The spike preserves that existing user-visible limit. The
[width probe](../../../scripts/tests/test_session_ingest.R) also checks
the sheet name in the error using a fixture of about 2 MiB.
