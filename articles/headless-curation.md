# Headless curation

Headless curation runs from R scripts. The examples below are displayed
without running live CompTox searches during the package build.

## Using CONCERT with targets

For a recurring analysis, keep curation and review outside `tar_make()`.
Run the [agent loop](#agent-loop) from the project root. Generate
`decisions.R` once, check its tags and paths, and keep it with the
decision ledger and any referenced tables. Use project-relative paths
when sharing a project. Run
`concert::curate_iterate("output/loop/decisions.R")` after changes and
work through `pending.csv` until the queue is complete.

| Downstream task | File to use |
|----|----|
| Join reviewed identities to source rows | `output/loop/mapping.csv` from a completed [`curate_iterate()`](https://seanthimons.github.io/concert/reference/curate_iterate.md) run |
| Analyze harmonized results | `*_toxval.parquet` beside the workbook when `harmonize <- TRUE` and `format <- "parquet"` or `"both"` |
| Investigate a match or a missing ID | [Review reports and decision history](#review-evidence-and-accepted-identities) |
| Inspect the audit trail or resume a Shiny session | The curated Excel workbook |

### Check the run before reading the mapping

Put this in the analysis project’s `_targets.R`. Run
`targets::tar_make()` from the same directory you used for curation.

``` r

library(targets)

list(
  tar_target(
    mapping_file,
    {
      lock <- concert::curate_iterate("output/loop/decisions.R", check_lock = TRUE)
      path <- "output/loop/mapping.csv"
      if (!lock$current || !lock$done || !file.exists(path)) {
        stop("Rerun curate_iterate() and check output/loop/status.md and pending.csv.")
      }
      path
    },
    format = "file",
    cue = tar_cue(mode = "always")
  ),
  tar_target(
    mapping,
    readr::read_csv(mapping_file, col_types = readr::cols(.default = readr::col_character()), na = "")
  )
)
```

The [always
cue](https://docs.ropensci.org/targets/reference/tar_cue.html) checks
freshness on every build without running the searches. The [file
target](https://docs.ropensci.org/targets/reference/tar_target.html)
lets downstream work stay cached when the mapping is unchanged. If the
check fails, inspect `lock$changed` from a separate `check_lock = TRUE`
call. Regenerate missing files through the loop. An old workbook can
survive a pending run and cannot establish freshness.

The lock covers the input, decisions, ledger, files named literally in
`decisions.R`, and the CONCERT, ComptoxR and local DSSTox versions. It
doesn’t track cached web responses or discover arbitrary files read by
sourced scripts. Name extra inputs explicitly in `decisions.R` and rerun
curation when those dependencies change.

### Use the accepted identity

Read identifiers as text. Keep `original_row_id` and, for split rows,
`multi_analyte_part_index`. Check key uniqueness before joining. A name
or CAS can occur on several rows. The mapping’s `dtxsid` is the accepted
ID. Keep missing IDs missing and inspect `wqx_name`, `row_flag`,
`identity_status` and `identity_blockers` for the reason. A reviewed WQX
characteristic can stand alone. A completed queue can still include
`FOLLOW-UP` rows.

For measurement analysis, use the same check in a file target for the
Parquet output and read it with
[`arrow::read_parquet()`](https://arrow.apache.org/docs/r/reference/read_parquet.html).
For example, `inventory_curated.xlsx` produces
`inventory_curated_toxval.parquet`. Use a dedicated output directory per
dataset and regenerate the export when you change formats. The lock
checks inputs and versions, so an old Parquet file can remain after a
CSV-only run. Set `toxval_identity_mode <- "accepted"` in `decisions.R`
when you require accepted identities. The default is `"lookup"`.

## One call for a workbook or in-memory results

``` r

library(concert)

out <- curate_headless(
  input_path = "data/inventory.xlsx",
  output_path = "output/inventory_curated.xlsx",
  tag_map = list(
    chemical_name = "Name",
    cas_number = "CASRN",
    result = "Result",
    unit = "Unit"
  )
)
```

`tag_map` keys are column names after
[`janitor::clean_names()`](https://sfirke.github.io/janitor/reference/clean_names.html),
so `"CAS Number"` becomes `cas_number`. Run
[`suggest_column_tags()`](https://seanthimons.github.io/concert/reference/suggest_column_tags.md)
on the cleaned names if you are unsure (see
[`vignette("cleaning-pipeline")`](https://seanthimons.github.io/concert/articles/cleaning-pipeline.md)).

The output workbook has one sheet per pipeline stage: cleaned data,
resolution state, cleaning audit, consensus summary, and a
`Pipeline Config` sheet that lets the app or
[`parse_concert_export()`](https://seanthimons.github.io/concert/reference/parse_concert_export.md)
reload the run.

The return value mirrors the workbook:

``` r

out$data          # one row per input row, with dtxsid, preferred name, and status
out$audit_trail   # every cleaning change
```

Set `write_files = FALSE` to get the same list without touching disk.

## Useful options

| Argument | Use it when |
|----|----|
| `sheet` | The data are not on the first visible sheet of the workbook. |
| `header_row` | Frontmatter detection picked the wrong row. Use `1:2` for a header that spans two rows. |
| `value_corrections` | A prefix, suffix, or typo affects many rows. Applied before cleaning. |
| `cleaning_steps` | A cleaning step mangles this dataset. `list(chiral = FALSE)` and so on. |
| `postprocess_candidates` | You want the same enrichment, scoring, and auto-resolve pass as the app. |
| `accept_suggestions` | Accept every candidate scored `suggested` after postprocessing. |
| `review_picks` | You know the right DTXSID for specific names. Validated against CompTox. |
| `row_flags` | Mark rows `FOLLOW-UP`, `BAD`, or `VERIFIED` with a reason. |
| `multi_analyte_resolutions` | Split, keep, or rename cells like `"Lead + Zinc"`. |
| `harmonize`, `media`, `format` | Parse results, convert units, and write ToxVal parquet or CSV. |
| `starts_with` | Allow a CompTox starts-with fallback for names nothing else matched. |

Review inputs are content-keyed. A `review_picks` row matches on the
cleaned `name` (and `casrn` when given), never on row position, so
decisions survive re-runs after upstream corrections change the row
order.

``` r

out <- curate_headless(
  input_path = "data/inventory.xlsx",
  output_path = "output/inventory_curated.xlsx",
  tag_map = list(chemical_name = "Name", cas_number = "CASRN"),
  postprocess_candidates = TRUE,
  accept_suggestions = TRUE,
  review_picks = data.frame(
    name = "TKN",
    dtxsid = "DTXSID0020000"
  ),
  row_flags = data.frame(
    name = "Total PFAS",
    flag = "FOLLOW-UP",
    reason = "Group total, no single DTXSID"
  ),
  value_corrections = data.frame(
    column = "chemical_name",
    pattern = "^Dissolved ",
    replacement = ""
  )
)
```

## Re-running after review edits

The CompTox, PubChem, and desalt lookups dominate the run time. Pass
`cache_dir` to keep their results on disk; a later call that changes
only review inputs (`review_picks`, `row_flags`, `review_overrides`,
`accept_suggestions`, `review_decision_evidence`,
`candidate_validation`, `identity_decisions`) then skips the search and
redoes review, harmonization, and export.

``` r

curate_headless(
  input_path = "data/inventory.csv",
  output_path = "output/inventory_curated.xlsx",
  tag_map = list(chemical_name = "Name", cas_number = "CASRN"),
  postprocess_candidates = TRUE,
  review_picks = review_picks,
  cache_dir = "output/concert-cache"
)
```

Use one `cache_dir` per dataset and keep concurrent runs in separate
directories. CONCERT reads and cleans the file each time. It recomputes
the primary search when the cleaned or original input, tags, primary
search settings, WQX dictionary, or package versions change.

If the search stops partway through, rerun the same call. A dataset
cache retains confirmed lookup batches, including explicit misses. The
default batch size is at most 200 distinct queries. Use
`options(concert.checkpoint_rows = 50L)` for smaller checkpoints.
Repeated chemicals can share an answer, and a row can need several
answers. The pipeline reconstructs the full table before applying review
decisions. Local review projects store the batches in SQLite and include
them in [verified
backups](https://seanthimons.github.io/concert/inst/skills/concert-curate/SKILL.html#publish-and-back-up-a-project).

With `pubchem <- TRUE` in the decisions file, you can start reviewing
while PubChem checks unresolved names after the resolver.

``` r

concert::curate_iterate("output/loop/decisions.R", defer_pubchem = TRUE)
```

The first pass saves the review CSVs under `out_dir/early-review/`. The
second uses the same cleaned input and search cache to write the final
reports in `out_dir`. If interrupted, rerun the same call to resume from
the cache. The preliminary tables have no run lock and cannot confirm
completion. PubChem deferral has no effect when PubChem is disabled.

With `desalt <- TRUE`, use `defer_parents = TRUE` to publish the early
review before structure-parent lookups. Salt-name candidates remain in
the queue. You can defer either lookup independently or both in the same
call. Both flags default to `FALSE`. Each flag requires its
corresponding lookup to be enabled in the decisions file.

``` r

concert::curate_iterate("output/loop/decisions.R", defer_parents = TRUE, defer_pubchem = TRUE)
```

With
[`curate_headless()`](https://seanthimons.github.io/concert/reference/curate_headless.md),
run first with `pubchem = FALSE`, then rerun with `pubchem = TRUE` and
the same `cache_dir`. Its candidates remain review evidence. Review
changed evidence before accepting an identity.

### Sharing chemical responses across projects

By default, the app and headless runs share a cache under the current OS
account, including runs with `cache_dir = NULL`. The cache stores exact
CompTox queries and tie checks, candidate details and synonyms, Chemi
resolver responses, and PubChem evidence. It includes query text and
confirmed misses. It excludes source tables, consensus decisions, review
flags and row IDs. A shared Shiny service account shares this cache
across sessions.

The Chemi resolver skips names made entirely of zeros while keeping the
source rows and any valid CAS queries. If Chemi rejects a group of
queries with HTTP 400, 413, 422 or 500, CONCERT splits it in half. It
continues splitting a failed half only when the other half succeeds. A
completed `CONVERTED` response is reusable but supplies no identity on
its own.

When Chemi recovers, CONCERT keeps previously observed DSSTox and CTX
candidates alongside the new results. The `resolver_query_details` field
keeps the evidence from each source separate. These candidates are for
review and never set the consensus DTXSID.

WQX fuzzy matching also reuses the nearest dictionary entry, distance
and tie status for each normalized name, including names that failed the
threshold. The WQX cache uses a hash of the name. Changing the canonical
keys or their order starts a new set of scores. Each search still
evaluates the current threshold, original spelling, identity checks and
CAS evidence.

With `desalt = TRUE`, review looks up structure parents for the final
DTXSIDs. CONCERT checks the run’s saved parents first, then shares
completed results by Chemi endpoint, DTXSID and workflow. If Chemi omits
an ID from a bulk response, CONCERT reports `error` and retries the
missing lookup on the next run. A failed workflow can retry without
repeating a successful one. Explicit `no_structure` answers stay cached.
Older batch caches did not distinguish omissions from confirmed misses,
so CONCERT rechecks those `no_structure` entries once. Parent results
never change the selected DTXSID.

The cache format is independent of CONCERT and ComptoxR versions.
Responses remain available until refreshed or removed. Existing dataset
caches stay in place. CONCERT does not scan other projects for old cache
files.

``` r

# Locate the default shared cache.
file.path(tools::R_user_dir("concert", "cache"), "chemicals-v1")

# Choose a private cache root or disable cross-project reuse.
options(concert.chemical_cache = "~/private-cache")
options(concert.chemical_cache = FALSE)
```

A normal rerun retries failed resolver and PubChem requests. After two
consecutive resolver batches each fail twice, the remaining queries use
fallback sources and stay eligible for retry. PubChem saves successful
answers every 100 names and after the last group. Use
`curate_headless(refresh_cache = TRUE)` to bypass shared answers and
reset the current dataset’s active caches. Successful fresh lookups
replace the corresponding shared entries. Other projects retain their
own run snapshots.

## Stages

[`curate_headless()`](https://seanthimons.github.io/concert/reference/curate_headless.md)
is a composition of six stage functions. Call them yourself when you
want to stop partway, inspect state, or swap a step.

``` r

state <- stage_ingest(input_path = "data/inventory.xlsx", tag_map = tag_map)
state <- stage_clean(state)
state$cleaning_result$audit_trail

state <- stage_curate(state)
state$consensus_summary

state <- stage_review(state, accept_suggestions = TRUE)
state <- stage_harmonize(state, harmonize = TRUE)
stage_export(state, output_path = "output/inventory_curated.xlsx")
```

Each stage adds fields to the same state list. The header comment in
`R/curate_stages.R` lists them.

## Replay scripts

[`generate_concert_script()`](https://seanthimons.github.io/concert/reference/generate_concert_script.md)
writes a standalone script that reproduces a run with one
[`curate_headless()`](https://seanthimons.github.io/concert/reference/curate_headless.md)
call. It embeds every decision plus compact snapshots of the reference
lists, unit map, and media map, so the replay is pinned even after
package defaults change.

``` r

script <- generate_concert_script(
  input_path = "data/inventory.xlsx",
  output_path = "output/inventory_curated.xlsx",
  tag_map = tag_map,
  header_row = state$detection$header_rows,
  sheet = state$detection$sheet,
  reference_lists = state$reference_lists,
  accept_suggestions = TRUE,
  review_picks = data.frame(name = "TKN", dtxsid = "DTXSID0020000")
)
writeLines(script, "output/replay.R")
```

The app’s export does the same from the Review Results tab, and the
agent loop below writes one on every run. Commit `replay.R` with the
data. It is the reproducibility record.

## Agent loop

For unattended curation, the package ships a decide-run-inspect loop. An
agent (or you) updates `decisions.R` and any identity ledger, then
reruns curation until no row is pending.

``` r

curate_decisions_template("data/inventory.xlsx", out_dir = "output/loop")
```

This writes `output/loop/decisions.R` with the detected header row,
suggested tags, a pinned reference-list snapshot, and a commented schema
for every other decision object. Then:

``` r

curate_iterate("output/loop/decisions.R")
```

A completed queue produces `mapping.csv` for
[targets](#using-concert-with-targets). Check `run_lock.json` as shown
above before reading the mapping. Each iteration also writes the
following files.

- `status.md`: done or not, errors, unmatched decision keys, and a list
  of low-similarity matches that deserve a second look.
- `pending.csv`: one row per unresolved data row with a `pending_type`
  (`multi_analyte`, `verified_unresolved`, `candidate_validation`,
  `identity_scope`, `disagree`, `suggested`, `no_match`), the suggested
  DTXSID or split, and the candidate list.
- `replay.R`: the standalone reproduction script, one self-contained
  file. Its decision tables are CSV text blocks, one decision per line,
  keyed by name and CASRN so they still apply after rows move in the
  input. A `note` column in the multi-analyte or picks table is carried
  into the workbook.
- `cache/`: CompTox search results, so re-runs only re-query changed
  names.

Resolve pending rows by adding to the decision objects in `decisions.R`
(`review_picks`, `row_flags`, `multi_analyte_resolutions`,
`value_corrections`, `cleaning_steps`, reference-list overrides), then
re-run. Root-cause fixes that clear many rows beat per-row picks.

A command-line runner and an agent skill document the same loop:

``` r

system.file("scripts/curate_loop.R", package = "concert")
system.file("skills/concert-curate/SKILL.md", package = "concert")
```

``` bash
Rscript <runner> --template input.csv output/loop
Rscript <runner> output/loop/decisions.R   # exit 0 = done, exit 2 = rows pending
```

## Review evidence and accepted identities

Use `mapping.csv` for the current result, one record per curated row.
For example, if `dtxsid` is blank but a lookup found a candidate, find
the same row in `identity_review.csv` using `original_row_id` and the
part index for split rows. Compare `consensus_dtxsid` with
`accepted_dtxsid` and inspect `identity_blockers`. Keep the ID missing
in downstream data until review establishes an accepted identity. A
reviewed WQX name can stand alone.

Each iteration writes four reports for investigating the evidence.

| Question | Report |
|----|----|
| Which lookup results and blockers explain this row’s accepted identity? | `identity_review.csv` |
| Which candidates or validation outcomes changed since review? | `candidate_review.csv` |
| Does a prior decision need another look given the current evidence? | `review_reconciliation.csv` |
| Which input columns contain possible source IDs that were left unused? | `identifier_diagnostics.csv` |

For a history of explicit identity decisions, set
`identity_decisions <- "identity_decisions.jsonl"` in `decisions.R`. Use
[`record_identity_decision()`](https://seanthimons.github.io/concert/reference/record_identity_decision.md)
to append decisions or withdrawals and
[`reconfirm_identity_decisions()`](https://seanthimons.github.io/concert/reference/reconfirm_identity_decisions.md)
to confirm decisions after evidence changes. Rerun
[`curate_iterate()`](https://seanthimons.github.io/concert/reference/curate_iterate.md)
to apply them. The JSON Lines ledger can contain several revisions for
one source row and no entry for an automatic match. Always join against
the resulting `mapping.csv`, even when a ledger exists.

`done` and `queue_complete` mean the queue is clear. A retained
`FOLLOW-UP` can leave `reconciliation_complete`,
`identity_review_complete` or `review_complete` false. Changed evidence
can reopen candidate validation. Repeating a `VERIFIED` flag cannot
resolve a blank or tied identity.

Historical flags have no decision snapshot. They report
`baseline_missing`, regardless of the reason’s wording. To record
evidence actually inspected at an explicit decision, use the shared
portable object:

``` r

run <- curate_iterate("output/loop/decisions.R")
review_decision_evidence <- capture_review_state(
  run$state, name = "Reviewed analyte", disposition = "deferred",
  flag = "FOLLOW-UP", reason = "Specific source-scope question remains"
)
```

Save that object in `decisions.R`; generated replay and workbook Session
State preserve its immutable revisions.
[`acknowledge_review_evidence()`](https://seanthimons.github.io/concert/reference/acknowledge_review_evidence.md)
binds an explicit acknowledgment to the decision revision, exact
source/content scope and current evidence fingerprint. It resolves that
reconciliation event, without clearing FOLLOW-UP or accepting an
identity. A later evidence or scope change reopens work. Since 0.6.15 a
row’s fingerprint leaves out the empty extracted-CAS lookup columns that
only other rows used. A decision saved by 0.6.14 or earlier on such a
row is reported as changed once after the upgrade; acknowledge it again.
Use
[`validate_review_candidates()`](https://seanthimons.github.io/concert/reference/validate_review_candidates.md)
with an explicit configured validator to recheck saved candidates
independently of name discovery. It returns structured outcomes and a
versioned cache; outages are retryable, and no DSSTox download is
triggered. Candidate ordering, duplicates and audit timestamps are not
new evidence.

The `DTXSID` tag supplies attributed source evidence. Registry
membership is validated independently of source-identity correspondence;
successful source, resolver and PubChem agreement does not promote a
source ID. Untagged ID columns warn, while deliberate metadata can be
retained without queries:

``` r

curate_headless(
  input_path = "input.csv", output_path = "curated.xlsx",
  tag_map = list(chemical_name = "Name", source_dtxsid = "DTXSID")
)
# Alternatively omit source_dtxsid from tag_map and retain it only as metadata:
# ignored_identifier_cols = "source_dtxsid"
```

Ignored columns must have no chemical evidence role. Existing unignored
Other roles retain their generic-search behavior. Raw input columns
named `dtxsid` or `dtxsid_*` cannot bypass the generated-evidence
registry.

Lookup consensus remains in Curated Data.
[`identity_review_state()`](https://seanthimons.github.io/concert/reference/identity_review_state.md)
derives blockers and `accepted_dtxsid`;
[`accepted_identity_view()`](https://seanthimons.github.io/concert/reference/accepted_identity_view.md)
retains eligible rows with all source lineage. The Accepted Identities
sheet is additive. Registered mixtures can qualify through explicit
correspondence review; aggregates may be kept unresolved without
selecting a representative component. Split rows retain original
name/CAS and part lineage, with repeated component CAS blocked until
explicit mapping or correspondence review.

Structured acceptance is available through `identity_decisions` and
[`apply_identity_decisions()`](https://seanthimons.github.io/concert/reference/apply_identity_decisions.md).
In Review Results, open **Override** or **Compare Candidates** and use
**Source identity correspondence**. Select one source row when the table
groups several rows. Choose its scope and remaining conflict, enter a
selected ID, explicitly confirm correspondence, and supply a reason and
evidence reference. **Save source decision** checks membership
independently and records the scoped decision. **Keep unresolved**
retains candidate evidence without granting acceptance. FOLLOW-UP/BAD
flags stay in place; recording correspondence does not clear them.
Reopen the review if evidence changes while the dialog is open. Each
record requires a unique source/content selector plus original lineage,
resolved scope/conflict, reason, evidence reference, selected ID,
explicit `correspondence = TRUE`, and
[`identity_evidence_fingerprint()`](https://seanthimons.github.io/concert/reference/identity_evidence_fingerprint.md)
from the inspected row. Registry membership is checked separately.
Changed or ambiguous evidence fails closed. Name/CAS selectors may span
many rows for flags and ordinary picks; they cannot express
source-specific scope acceptance.

For safe ToxVal output, opt in to `toxval_identity_mode = "accepted"` in
headless or iteration decisions when `harmonize = TRUE`. Every
measurement row remains, with NA identifiers for blocked identities and
no raw-ID fallback. Existing lookup defaults are retained as an explicit
compatibility choice; this audit mode is not an accepted-identity
filter. The standalone mapper supports the equivalent
`identity_mode = "accepted"`. Workbook import, GUI refresh and generated
replay preserve the explicit mode; accepted-only refresh blanks IDs if
current alignment cannot be verified.

A small development demo uses the actual Review Results module with
synthetic rows and mocked registry responses. From the repository root:

``` r

source("inst/examples/identity-review-demo.R")
run_identity_review_demo()
```

Try a registered mixture, two grouped source rows, unavailable source
membership, and a retained FOLLOW-UP. Only synthetic IDs DTXSID123,
DTXSID456 and DTXSID789 pass the mocked membership service; source
validation and correspondence gates still apply. Discovery is disabled.
These fixtures do not validate real chemical identities or change pilot
assignments.
