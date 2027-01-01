# Run one iteration of the agent curation loop

Sources `decisions.R`, runs the staged headless pipeline with a curation
cache, and writes `status.md`, `pending.csv`, and `replay.R` next to it.
`replay.R` is one self-contained file: its decision tables are CSV text
blocks, one decision per line, with multi-analyte resolutions recorded
by name and CASRN. When no rows are pending it also writes the curated
workbook (and ToxVal files when `harmonize` is set). Re-run after
editing `decisions.R` until `status.md` reports `done: TRUE`.

## Usage

``` r
curate_iterate(
  decisions_path,
  out_dir = dirname(decisions_path),
  verbose = TRUE,
  output_path = NULL,
  check_lock = FALSE,
  defer_pubchem = FALSE,
  defer_parents = FALSE,
  group_review = FALSE,
  offline = FALSE,
  strict = FALSE
)
```

## Arguments

- decisions_path:

  Path to a decisions file. Create one with
  [`curate_decisions_template()`](https://seanthimons.github.io/concert/reference/curate_decisions_template.md).

- out_dir:

  Output directory. Defaults to the decisions file directory. Reuse it
  with the same inputs after an interruption to recover confirmed lookup
  batches. Concurrent runs need separate destinations. When using a
  local project, rerun with the same output paths and format to recover
  interrupted file publication. Check `current` and `done` with
  `check_lock` before consuming an iteration.

- verbose:

  Logical. Print pipeline messages.

- output_path:

  Workbook path for this run. Overrides `output_path` in `decisions.R`,
  so a trial run in another `out_dir` needs no edited copy of the
  decisions file. For a local project, supply the same override when
  checking the lock. The lock identifies the export destinations.

- check_lock:

  Logical. When `TRUE`, run nothing: compare the files and versions the
  last run in `out_dir` recorded in `run_lock.json` with the current
  ones and return what changed.

- defer_pubchem:

  Logical. If `TRUE` and the decisions file enables PubChem, write
  preliminary review CSVs to `out_dir/early-review/` before looking up
  PubChem evidence. Both reviews share one primary search. Failed
  searches remain flagged for retry on the next run. Only the final pass
  writes the run lock, replay script, mapping and exports. Ignored when
  checking the lock.

- defer_parents:

  Logical. If `TRUE` and the decisions file enables `desalt`, write
  preliminary review CSVs before structure-parent lookups. The
  preliminary review retains salt-name candidates. Ignored when checking
  the lock.

- group_review:

  If TRUE, also write expandable `review_groups.html` and
  `review_groups.csv`, plus accepted low-similarity matches in
  `similarity_groups.csv`. Copy the final `review_group` key into a
  review pick or row flag to limit it to rows with the same source and
  evidence.

- offline:

  Use only cached and local chemical evidence. Unanswered searches
  remain retryable.

- strict:

  Block export and completion on failed or unverified searches. The
  resulting `concert_verification_error` carries a `recovery` table.
  Outstanding lookups are also written to `recovery.csv` in `out_dir`.

## Value

Invisibly, a list with `done`, `pending`, `recovery`, `identity_drift`
and `state`. `identity_drift` lists identity decisions that were skipped
because their recorded evidence fingerprint no longer matches the row;
each is also an `identity_drift` row in `pending.csv`. It is `NULL` when
there are no identity decisions. With `check_lock = TRUE`, a list with
`current` (nothing changed since the lock), `done` (that run was done)
and `changed` (what differs).

## Early review

By default, only the final review is written. Enable either deferral
independently or both together for one preliminary review in
`out_dir/early-review/`. Only deferred evidence is omitted. Use the main
output directory for final evidence and completion. With both deferrals
and `callr` installed, large Chemi standardization batches can run
alongside PubChem. With both deferrals, `out_dir/pubchem-review/`
contains the review with PubChem evidence before parent results are
attached. Parent results follow the final reviewed IDs.

## Shadow mode

Set `options(concert.local_name_ties = "shadow")` before running to
compare the local shortcut with individual CompTox checks. Each review
writes `tie_shadow.csv` with query text and chemical identifiers. The
final `status.md` summarizes the comparison. Other modes leave previous
comparison files untouched. See
[`run_curation_pipeline()`](https://seanthimons.github.io/concert/reference/run_curation_pipeline.md)
for the columns in `state$tie_shadow`.

Set `options(concert.cas_evidence = "shadow")` to compare automated
assignments with independent CAS evidence. Each review writes
`cas_evidence.csv` and `cas_shadow.csv` from the corresponding state
tables. Join them by `position` within a review. Split rows can share
`row_index`. These files contain private source text and identifiers.
Explicit CAS numbers and repairs in CAS fields count once per number and
identity. Ambiguous codes and digits joined across unrelated tokens do
not support a shadow assignment. Flags and manual decisions are
preserved. The comparison reuses mapped evidence without repeating
searches or scoring. It leaves live results, review keys and the
completion lock unchanged.

## Run lock

A finished run records the concert, ComptoxR and local DSSTox versions
in `run_lock.json` in `out_dir`. If a local CICHEM snapshot is enabled,
it records the scytale version and snapshot identity too. The lock
includes a SHA-256 of `decisions.R`, the input file, the identity ledger
and every existing file `decisions.R` names as a string. A failed run
leaves no lock. The lock does not cover files whose paths `decisions.R`
builds at run time, files read by a file it sources, or web lookups
cached in `out_dir/cache`.

## Mapping

When the run is done it writes `mapping.csv`: one line per curated row
with the source columns, then `dtxsid`, `wqx_name`, `preferred_name`,
`identity_status`, `decided_by` (`automatic`, `pick`,
`accepted_suggestion`, `identity_decision` or `flag`), `row_flag` and
`identity_blockers`.
