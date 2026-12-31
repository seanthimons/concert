# Reproduce the session benchmark

Run from the repository root. [Issue 175](https://github.com/seanthimons/concert/issues/175)
compares installed builds. Its original SQLite bindings were experimental.
[Issue 119](https://github.com/seanthimons/concert/issues/119) measures the
[combined local project](../../docs/benchmarks/session-119/README.md)
using the installed Shiny and headless integrations. After installing both
builds, follow the [five-way comparison](../../docs/benchmarks/session-119/methods.md)
to include the optional project and parallel writer. These benchmark commands
operate only on disposable fixtures.
See the [session results and recommendations](../../docs/benchmarks/session-175/README.md),
[review, cache, query and import measurements](../../docs/benchmarks/session-175/probes.md)
and [snapshot costs and restoration checks](../../docs/benchmarks/session-175/storage.md).

Use Linux with `/proc`, a local filesystem supporting locks and hard links,
Python 3.11 or newer and a dependency library restored from `renv.lock`.
The experiment uses R 4.6.1 with Zstandard support and an extra scratch
installation of RSQLite 3.54.1. The script checks the linked SQLite version
on open. A distribution with older SQLite or R without Zstandard cannot
run that arm as written. No API key is needed.

Allow at least 16 GiB RAM and 32 GiB free local disk to retain the matrix
below. Run large workloads one at a time. The profiler stops a child above
8,704 MiB RSS, below 2 GiB available host RAM or below 4 GiB free disk.
These are experiment guards. Set `TMPDIR` on the same local volume as the
outputs. Never reuse a real cache or an interrupted output directory.

## Install the two builds

In Bash, set `CONCERT_DEPS` to the absolute directory of the restored library.
Make RSQLite available there or install it in the separate `extra` library
below. This keeps the application's lockfile unchanged.

```bash
set -euo pipefail
umask 077
unset ctx_api_key CTX_API_KEY
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1
export R_ENVIRON_USER=/dev/null R_PROFILE_USER=/dev/null RENV_CONFIG_AUTOLOADER_ENABLED=false
mkdir -p output
export work="$(mktemp -d "$PWD/output/session.XXXXXXXX")"
mkdir "$work"/{tmp,extra,control,candidate,src-control,src-candidate,series}
export TMPDIR="$work/tmp" R_LIBS="$work/extra:${CONCERT_DEPS:?Set the restored library path}"
# If RSQLite is absent, install it into $work/extra from CRAN before proceeding.
Rscript --vanilla -e 'stopifnot(requireNamespace("RSQLite", quietly=TRUE))'
test "$(git rev-parse 'v0.7.6^{commit}')" = 2f2bdb8e9e44d7d3eadb59e639a5a9bd2e218234
git archive v0.7.6 | tar -x -C "$work/src-control"
git archive HEAD | tar -x -C "$work/src-candidate"
R CMD INSTALL --library="$work/control" "$work/src-control"
R CMD INSTALL --library="$work/candidate" "$work/src-candidate"
export deps="$R_LIBS"
export R_LIBS="$work/control:$deps"
python3 -B scripts/tests/test_session_profile.py
for file in scripts/tests/test_session_*.R; do Rscript --vanilla "$file"; done
R_LIBS="$work/candidate:$deps" Rscript --vanilla scripts/tests/test_session_evidence.R
```

Both packages have the release version string. Confirm the library path
with `find.package("concert")`. Keep the control first for all isolated
comparisons that source `R/mod_review_results.R` into a separate environment.
The published matrix used the review code at `9b224a0` and the timing
scripts at `06b2f62`. Keep the scripts fixed for the entire measurement.
If reproducing the historical SQLite implementation, use only new,
isolated directories. The current version also checks for orphan journals.
For SQLite with CICHEM local tie checks, put the candidate library first.
The test above runs once with v0.7.6 to check rejection of this combination,
then with the candidate to check the resulting review rows against RDS.
The synthetic matrix disables CICHEM and exercises both builds.

## Run the matrix

`profile.py` writes a fresh measurement directory per triple. It starts a new
R process for each phase and keeps only that triple's cache and checkpoints.
The same five-column CSV cycles over 1,000 names. A name appears 100 or
1,000 times at the two sizes. Every twentieth name has its predecessor's
CAS number, giving 950 distinct CAS numbers, two lookup candidates per row
and 5% conflicting identities. Keys are sequential eight-digit strings.
The append adds 100 new names and 95 new CAS numbers. Fixed service responses
give 3,950 requested keys when cold, zero when warm and 395 on append.
These counts include detail and synonym queries. They are independent of HTTP batching.

```bash
for n in 100000 1000000; do
  for rep in 1 2 3; do
    case "$rep" in
      1) order=(headless-release headless-sqlite shiny-release shiny-sqlite shiny-vectorized shiny-both) ;;
      2) order=(shiny-both shiny-vectorized shiny-sqlite shiny-release headless-sqlite headless-release) ;;
      3) order=(shiny-release shiny-sqlite shiny-vectorized shiny-both headless-release headless-sqlite) ;;
    esac
    for entry in "${order[@]}"; do
      mode=${entry%%-*}
      variant=${entry#*-}
      lib=control
      cache=rds
      case "$variant" in vectorized|both) lib=candidate ;; esac
      case "$variant" in sqlite|both) cache=sqlite ;; esac
      root="$work/series/$mode-$n-$variant-$rep"
      test ! -e "$root"
      R_LIBS="$work/$lib:$deps" python3 -B scripts/session-benchmark/profile.py \
        "$root" "$mode" "$n" --cache "$cache"
    done
  done
done
Rscript --vanilla scripts/session-benchmark/summary.R "$work/series" "$work/results"
```

The `vectorized` arm includes both review optimizations. The `both` arm adds
SQLite lookup storage. The project catalog and analytical writer are measured
separately. The main workflow writes its usual checkpoints and actual XLSX
and Parquet exports. Keep the same input filename because it affects ToxVal
provenance. Nothing in the experiment resolves a conflict to force completion.

Each phase has a stage log, resource samples, result hashes and a
`.verified.json` receipt after a clean exit, ZIP CRC and worksheet-length
checks and Parquet hashing. Only the latest workbook and Parquet file remain
per triple. A full report requires every receipt and checks cold versus warm
replay, identity and cleaning audit across modes, and ToxVal and Parquet
within each mode. It also verifies both workflows' appended source hashes
and compares all other exported fields in batches. After interruption, move
the **incomplete synthetic triple** aside and rerun just that combination
in a fresh directory. Leave verified triples and real project data untouched.

The report contains one row per phase in `runs.csv`, individual stage
measurements in `stages.csv` and the verified digests in `checks.csv`.
`medians.csv` compares each arm with v0.7.6 for the same workflow, size
and phase. Time saved is 100 × (1 − trial median / release median).
Negative values mean the trial took longer. Memory, disk and WAL figures
are maxima across all repeats. `through_review_mib` and `through_export_mib`
cover the measured application stages up to and including that step.
`peak_rss_mib` also covers the final parity hashes and process cleanup.
Keep wall and CPU results together on a shared host.

## Run individual probes

Use a fresh R process per large call. Keep the control first on `R_LIBS`.
The examples below use `work` from the shell setup. Change `n` for each
size and `trial` for each independent repeat. The examples write only to
new synthetic directories. Run the two review builds in the same order as
the installed package comparison.

```r
work <- Sys.getenv("work")
n <- 1000000L
trial <- 1L
target <- function(name) file.path(work, paste(name, n, trial, sep = "-"))
checkpoints <- file.path(work, "series", paste0("headless-", n, "-release-1"), "checkpoints")
source("scripts/session-benchmark/analytics.R")
source("scripts/session-benchmark/responsiveness.R")
source("scripts/session-benchmark/retention.R")
```

| Question | Call after setup |
| --- | --- |
| Same page, counts, conflicts and run comparison | `benchmark_queries(checkpoints, n, target("query"), 7L)` |
| Frame assignment, invalidation, grouping and rendered page | `benchmark_responsiveness(checkpoints, n, target("module"), sql_first = trial == 2L)` |
| Deduplicated CAS repair and audit | `benchmark_cas(session_frame(checkpoints, n))` |
| Named source and fallback display order | `compare_review_fields(session_frame(checkpoints, n))` |
| Actual headless iteration with pending work | `snapshot_fixture_run(target("fixture"), n)` |

For the nested checkpoint, the append run has a different row count.

```r
paths <- list.files(checkpoints, "^curation_.*[.]rds$", recursive = TRUE, full.names = TRUE)
path <- paths[vapply(paths, function(p) nrow(readRDS(p)$results) == n, logical(1))]
stopifnot(length(path) == 1L)
benchmark_checkpoints(path, target("nested"))
```

For publication, prepare one fixture per size and reuse the same input
for three builds with unique IDs. The writer requires a trusted iteration,
the actual final run lock and the original decisions and input files.
Use only synthetic pending runs for the archive stress test. Keep the
original file throughout.

```r
root <- file.path(work, paste0("fixture-", n, "-1"))
id <- paste0("trial-", trial)
path <- file.path(root, paste0(id, ".duckdb"))
benchmark_publication(root, file.path(root, "decisions.R"), "source_key", id, path)
# Run the next call in a fresh process with the same setup and paths.
benchmark_restore(path, target("archive"), paste0(target("restored"), ".duckdb"))
```

To measure process memory, disk, scratch and journals with the same
operations, use the command below in a fresh directory. The fixture is
prepared once at each size. Each publication and restoration gets its own
process. The storage guard stops a child above 9,100 MiB RSS and uses the
same host memory and disk limits as the session profiler.

```bash
for n in 100000 1000000; do
  root="$work/storage-$n"
  test ! -e "$root"
  python3 -B scripts/session-benchmark/profile.py "$root" prepare "$n"
  for trial in 1 2 3; do
    for stage in publish restore; do
      R_LIBS="$work/candidate:$deps" python3 -B scripts/session-benchmark/profile.py \
        "$root" "$stage" "$n" --trial "$trial"
    done
  done
done
```

The `publish-*.csv` and `restore-*.csv` files record timed operations.
Use `resources-*.csv` for the entire process, including checkpoint load,
SQL checks and cleanup. Require exit zero and successful parity for every
pair. Each stage requires a successful receipt for the preceding stage
at the same row count. A failed or partial run stays in place. Start a new
fixture if preparation failed. Otherwise use a fresh trial number for
another pair without modifying the original fixture.

Run the following probes once per repeat, independently of measurement
row count. The SQLite and cache directories must be private and disposable.
The tests use separate R processes, including intentional worker termination.
Routine calls make no external requests.

```r
source("scripts/session-benchmark/cache.R")
source("scripts/session-benchmark/publication.R")
benchmark_lookup(target("lookup"))
stopifnot(dir.create(target("concurrency")), dir.create(target("restart")))
concurrency_trial(target("concurrency"))
review_restart_trial(target("restart"))
publication_trial(work)
benchmark_outage(target("outage"))
```

For the [lookup mode comparison](../../docs/benchmarks/session-175/lookup-modes.csv),
start a fresh R session for each engine and trial. Use the same setup as
above, alternate the order of the engines, and change `engine` to `"sqlite"`
for the second arm. The timer covers the search and any explicit refresh.
SQLite opens before the timer. Cold results include first-use package
costs. Check that all runs produce the same answer hash.

```r
source("scripts/session-benchmark/cache.R")
engine <- "rds"
result <- benchmark_search_modes(target(engine), engine)
stopifnot(identical(result$mode, c("cold", "warm", "disabled", "reuse", "refresh")))
stopifnot(all(result$queries == c(1000L, 0L, 1000L, 0L, 1000L)))
print(result)
```

For imports, obtain the [signed Excel extension](https://duckdb.org/docs/1.5/core_extensions/excel)
matching the installed DuckDB and platform and supply its unpacked local path.
The probes time the release reader, rio, explicit text readers, automatic
DuckDB parsing, explicit text parsing and a table handle. The handle timer
stops at table creation. A separate readback checks every value and header.

```r
source("scripts/session-benchmark/ingest.R")
benchmark_readers(target("readers"), Sys.getenv("EXCEL_EXTENSION"), n, 3L)
```

### Compare verification methods

Reuse the three original and restored 1M database pairs above. The two
revisions below expose the same evidence fields. The earlier version checks
whole views in both directions with `EXCEPT ALL`. Its scratch use can exceed
4 GiB. Run one process at a time with at least 10 GiB free on the scratch
volume. The clock inside R covers `check_restoration()`. Peak memory and
sampled scratch also include startup and the before/after file hashes.

```bash
checks="$(mktemp -d "$work/verification.XXXXXXXX")"
git show 8ac8972:inst/scripts/curation_snapshots.R > "$checks/full.R"
git show b0f4ddb:inst/scripts/curation_snapshots.R > "$checks/batched.R"
cat > "$checks/time.R" <<'RS'
args <- commandArgs(TRUE)
store <- new.env()
sys.source(args[1], envir = store)
paths <- args[2:3]
hashes <- function() vapply(paths, store$file_sha256, character(1))
before <- hashes()
start <- proc.time()
ok <- store$check_restoration(paths[1], paths[2])
elapsed <- proc.time() - start
stopifnot(isTRUE(ok), identical(hashes(), before))
print(elapsed)
RS
for trial in 1 2 3; do
  order=(full batched)
  if [[ "$trial" == 2 ]]; then order=(batched full); fi
  for method in "${order[@]}"; do
    R_LIBS="$work/candidate:$deps" python3 -B - "$checks" "$work/storage-1000000" "$method" "$trial" <<'PY'
import resource, runpy, sys, tempfile
from pathlib import Path
observe = runpy.run_path("scripts/session-benchmark/profile.py")["observe"]
checks, root, method, trial = sys.argv[1:]
cmd = ["Rscript", "--vanilla", f"{checks}/time.R", f"{checks}/{method}.R",
       f"{root}/test-{trial}.duckdb", f"{root}/restored-{trial}.duckdb"]
with tempfile.TemporaryDirectory(dir=checks) as tmp:
    code, samples, reason, scratch = observe(cmd, Path(checks), Path(tmp), 9100)
if code or reason:
    raise SystemExit(f"Verification failed ({code}) {reason}")
peak = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss / 1024
print(method, trial, "peak MiB", peak, "scratch MiB", scratch)
PY
  done
done
```

## Browser and transport

Use a local Playwright installation with Chromium. The browser driver starts
a loopback-only R server with the actual review module and a preloaded
checkpoint. It opens three fresh browser contexts per build and records five
page switches per visit. A changed first row and 25 DOM rows are required.
The final timestamp is the next animation frame. Browser navigation, server
delivery and DOM rendering are measured separately from the full pipeline.

```bash
npm install --prefix "$work/browser" playwright@1.66.1
export PLAYWRIGHT_BROWSERS_PATH="$work/browser/browsers" NODE_PATH="$work/browser/node_modules"
"$work/browser/node_modules/.bin/playwright" install chromium
for n in 100000 1000000; do
  checkpoints="$work/series/headless-$n-release-1/checkpoints"
  for lib in control candidate; do
    R_LIBS="$work/$lib:$deps" node scripts/session-benchmark/browser.cjs \
      "$checkpoints" "$n" "$work/browser-$n-$lib.json"
  done
done
```

To check the file transport alone, run `Rscript --vanilla scripts/session-benchmark/review.R "$checkpoints" "$n"`.
Open the printed local URL. In separate visits, run `sessionBenchmark.probe(52428800)`
and `sessionBenchmark.probe(52428801)` in the browser console. Check the
reported file size and rejection message. Stop the local server. These
zero-filled files exercise Shiny transport and `validate_file()` only.

## Private regression controls

`replay.R` requires an authorized, read-only baseline containing the original
iteration and captured source responses. Supply the trusted decisions script,
seed directory and a new private output directory to `replay_session()`.
Preserve the original formulation and CAS context objects when applicable.
Use a separate process and output path per engine and repeat. The driver
checks the original checkpoint hash, the complete iteration and all state
fields except the relocated parent cache path. Never commit the inputs,
run locks, individual decisions, service diagnostics or database files.
