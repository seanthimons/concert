# CONCERT

Chemical Ontology & Nomenclature Crosswalk for Entity Registration &
Translation.

CONCERT is an R package and Shiny application for cleaning, harmonizing,
and registering chemical regulatory and benchmark datasets. It helps
users import messy CSV/XLSX files, detect frontmatter, tag chemical and
measurement columns, curate identifiers, harmonize units and media,
resolve WQX parameter matches, and export reviewable ToxVal-compatible
outputs.

## Installation

Source installs need a C compiler for WQX matching. On Windows, install
Rtools for your R version.

``` r

# install.packages("pak")
pak::pak("seanthimons/concert")
```

`pak` installs the required scytale, ComptoxR and reactable packages
from GitHub. `DESCRIPTION` and `renv.lock` pin scytale and reactable to
specific commits and ComptoxR to `v4.0.9` (minimum `4.0.8`).

When installing from a development checkout, run
`R CMD INSTALL --preclean .` from the project root to rebuild the WQX
helper with the installer’s compiler flags. Otherwise R can reuse an
unoptimized development build.

### Local CICHEM search

Download the CICHEM database once per OS user to search names, synonyms
and validated CAS numbers locally before contacting CompTox. Allow about
5.7 GB for the archive and extraction. The extracted database takes
about 4.4 GB.

``` r

scytale::cipher_download(
  "platform/cichem_views",
  dest_dir = file.path(tools::R_user_dir("concert", "cache"), "cichem")
)
```

Repeat the download command to check for a newer release. CONCERT uses
the highest downloaded article version in this directory. To select an
existing file, set
`options(concert.cichem_path = "/path/to/cichem.duckdb")`. Set
`options(concert.cichem_path = FALSE)` to skip local search.

A local hit requires one chemical with one active DTXSID. CONCERT checks
these hits against CompTox even on a first run. Conflicts enter tie
review. If the database is absent or a query is ambiguous or unmatched,
CONCERT uses its CompTox search. Enrichment and other fallback services
can still require network access.

CONCERT sends large exact-name searches to CompTox in batches of up to
200 names, with two requests in flight by default. It backs off when the
service is busy and retries unanswered names once. This also applies
when a single batch gets HTTP 503. If CompTox omits a name or requests a
wait longer than five seconds, outstanding queries remain retryable on
the next run.

By default, CONCERT checks eligible CICHEM hits for equally ranked
alternatives using individual CompTox results. Set
`options(concert.local_name_ties = TRUE)` to skip an uncached synonym or
systematic-name check when CICHEM, bulk CompTox and local DSSTox all
return the same single DTXSID. CONCERT still uses cached individual
results and checks CompTox if DSSTox is unavailable or ambiguous.

This example tests the shortcut while keeping the usual individual
checks.

``` r

options(concert.local_name_ties = "shadow")
review <- concert::curate_iterate("output/loop/decisions.R")
subset(review$state$tie_shadow, missed_conflict %in% TRUE)
options(concert.local_name_ties = FALSE) # Restore the default
```

See `status.md` for totals and `tie_shadow.csv` for each name.
`eligible` marks names that qualify on a cold run and `would_skip`
excludes cached GETs. `extra_dtxsids` includes lower-ranked GET results.
Only a top-ranked alternative can flag `missed_conflict`. A blank means
the name was ineligible or lacked a ranked GET result. The report
contains query text and IDs.

By default, CAS lookup accepts a single block of digits with or without
hyphens and never joins separate numbers in a chemical name.

Consensus counts each CAS number and DTXSID pair once per row, even when
the same number appears in several fields. All lookups remain available
for review. An independent name match still counts, and conflicting
DTXSIDs still go to review.

CAS shadow mode shows what would happen if ambiguous codes also stopped
counting as evidence. The comparison leaves live decisions and exports
unchanged.

``` r

previous <- options(concert.cas_evidence = "shadow")
review <- concert::curate_iterate("output/loop/decisions.R")
options(previous)
subset(review$state$cas_shadow, would_hold | would_accept | would_reassign)
```

In `cas_shadow.csv`, `would_hold` flags accepted identities for review,
`would_accept` marks proposed new acceptances and `would_reassign` marks
proposed DTXSID changes. Join on `position` within the same review to
trace each lookup in `cas_evidence.csv`. Keep both files private because
they contain source text or identifiers.

Scope shadow mode checks hydrate counts, salt components and ratios,
Colour Index pigment suffixes, and generic names. It uses original
structures from local DSSTox when available and leaves live decisions
and exports unchanged.

``` r

previous <- options(concert.identity_scope = "shadow")
review <- concert::curate_iterate("output/loop/decisions.R")
options(previous)
subset(review$state$scope_shadow, action == "review_candidate" | would_hold)
```

In the final review directory, `scope_shadow.csv` gives the `evidence`
for each proposed `action`. Check `review_candidate` holds first and
inspect `would_hold` for accepted rows with broad names. `retry_lookup`
marks failed checks and `manual_review` leaves scope unresolved. Keep
the report private because it contains source names and identifiers.

CONCERT keeps composition and refining descriptors in the name and tries
the qualified name before stripping them. It can move a refining process
outside the petroleum parentheses without losing words. A stripped alias
needs matching CAS evidence. A qualified match that contradicts a CAS
goes to review, as does an unsupported class-to-substance match such as
`Ammonium salt` to `Ammonium cation`.

When CompTox interprets a name as an InChIKey skeleton, CONCERT rejects
that hit and retries just that name in lowercase. It keeps the source
spelling and records both answers in `name_lookup_audit` (with a column
suffix for multiple fields). Failed checks remain retryable.

Name ambiguity shadow mode adds a private comparison without changing
those live decisions.

``` r

previous <- options(concert.name_ambiguity = "shadow")
review <- concert::curate_iterate("output/loop/decisions.R")
options(previous)
subset(review$state$name_ambiguity, !is.na(name_lookup_audit) |
  !is.na(original_query) | action == "review_alias")
```

In `name_ambiguity.csv`, compare `local_ids` for the stripped spelling
with `shadow_query` and `shadow_ids` for the local search. Check
`match_type` and `evidence` for alias strength and lowercase retries.
`retain_class` supports only a class-level match. `review_alias` and
`would_hold` are additional diagnostics. Read `pending.csv` for live
holds.

Strong contradictions between a supplied CAS-only candidate and the name
now go to pending review as `cas_family_conflict`. The reported CAS and
candidate remain available. Checks use original DSSTox formulas and
structure evidence when available, plus specific incompatible family
labels. After an exact miss, a terminal substrate, carrier or coating
can prompt a shorter comparison query. The lookup audit preserves the
original name and the fallback. See the [EPA list
comparison](https://seanthimons.github.io/concert/docs/produced-water-curation.md)
for the disclosure phrases that skip name searches and the 19 regression
cases.

Enable a private `cas_only_shadow.csv` for more detail. This option
leaves the live safeguards unchanged.

``` r

previous <- options(concert.cas_only = "shadow")
review <- concert::curate_iterate("output/loop/decisions.R")
options(previous)
subset(review$state$cas_only_shadow, action == "would_hold")
```

The report retains the `would_hold` label for comparisons. Check
`pending.csv` for actual holds and retry failures. A `peer_conflict`
flags a contradiction where another record with the same normalized name
supports the reported family. Multiple IDs alone prompt
`review_variants`, and `review_composition` flags possible mixtures.
Trade name or purpose can raise grouped review priority without changing
identity. Supply optional `trade_name` and `purpose` columns in the
input or via `options(concert.cas_context = products)` with one row per
`source_pair_id`. Keep product metadata private.

With local DSSTox evidence, CONCERT can hold a single match for review
when the reported name does not support an isotope label, describes a
family such as inorganic phosphorus but matches the element, or
specifies a salt but matches a free acid. These checks run even with
shadow mode off. Missing registry evidence adds no hold.

Candidate evidence shadow mode compares competing IDs and checks isotope
labels in both directions, including otherwise agreed matches. It reads
the local DSSTox database without downloading data or changing
decisions.

``` r

previous <- options(concert.candidate_evidence = "shadow")
review <- concert::curate_iterate("output/loop/decisions.R")
options(previous)
subset(review$state$candidate_evidence,
  isotope_review | propose_reuse | element_review |
    !is.na(cas_form_review) | !is.na(joined_name))
```

In the private `candidate_evidence.csv` (or
[`curate_headless()`](https://seanthimons.github.io/concert/reference/curate_headless.md)
result’s `candidate_evidence`), compare `name_score` and `cas_score`.
Each gives two points for a verified supplied CAS, two for name or alias
support (counted once), and one each for formula and original structure.
`review_first` prioritizes inspection only. Check `relationship` and
`isotope_review` before judging forms. Missing structures leave
comparisons uncertain. `propose_reuse` estimates where one manual
decision could cover repeated evidence within a run. `comparison_group`
is diagnostic only.

To check whether C-11 through C-14 refer to chain lengths, supply a
private table with one row per source pair per formulation. Match
`source_pair_id` to unique IDs in your input and give each formulation a
distinct ID, such as disclosure plus purpose. Include all memberships.
The example assumes input IDs 1 through 4 in carbon-number order.
Optional `trade_name` and `purpose` columns help detect conflicting
context.

``` r

memberships <- data.frame(
  source_pair_id = 1:4,
  formulation_id = "disclosure1:purpose2",
  ingredient_common_name = c("C11-14 n-alkanes, mixed", NA, NA, NA)
)
previous <- options(
  concert.candidate_evidence = "shadow",
  concert.formulation_context = memberships
)
review <- concert::curate_iterate("output/loop/decisions.R")
options(previous)
subset(review$state$candidate_evidence, !is.na(chain_candidate))
```

The shadow report checks original names for repeated or joined
ingredients without splitting them. `name_missing_elements` and
`cas_missing_elements` compare explicit alkyl, amino or triamine terms
with both a discrete formula and structure. `cas_form_review` flags salt
or acid-family conflicts. A `cas_parent_candidate` suggests a parent for
inspection only. It cannot identify an exact salt or its counterion.

FracFocus common names appear as `cas_linked` with zero independent
votes. Compare `series_count` with `formulation_count` in
`candidate_evidence.csv`. Each formulation must contain the full named
range with matching CAS numbers, formulas and straight-chain structures.
A `chain_candidate` is a suggested DTXSID for review only. Disabling
shadow mode leaves any previous CSV in place.

### CompTox API key

Curation queries the EPA CompTox APIs and needs a free key. Register at
[CompTox
APIs](https://www.epa.gov/comptox-tools/computational-toxicology-and-exposure-apis),
then set `ctx_api_key` in `.Renviron` (see `.Renviron.example`) and
restart R:

    ctx_api_key=your-key-here

Without a key the app still loads, but **Run Curation** stays disabled.

## Launch the App

``` r

concert::run_app()
```

For a fixed local port:

``` r

concert::run_app(port = 3838, launch.browser = FALSE)
```

For a visual guide to source DTXSID evidence, mixture correspondence,
scoped acceptance, and session restore, read [Reviewing a source
chemical
identity](https://seanthimons.github.io/concert/vignettes/articles/source-identity-review.Rmd).
It includes the complete long Override dialog as overlapping
screenshots.

## Headless Curation

### Using CONCERT with targets

Use **`mapping.csv` for identity joins** and **`*_toxval.parquet` for
harmonized measurements**. The Excel workbook is for human review and
Shiny session restore. Keep it out of downstream data imports.

1.  Create `decisions.R` once with
    [`concert::curate_decisions_template()`](https://seanthimons.github.io/concert/reference/curate_decisions_template.md).
    Review the tags and run
    `concert::curate_iterate("output/loop/decisions.R")` until
    `pending.csv` is clear.
2.  On each build, call
    [`curate_iterate()`](https://seanthimons.github.io/concert/reference/curate_iterate.md)
    with `check_lock = TRUE`. Require both `current` and `done` and
    check that the desired file exists.
3.  Track the file with `format = "file"`. Use the mapping’s `dtxsid`
    for accepted identities and preserve flags and missing IDs.

`mapping.csv` gives the current result for each curated row. To
investigate why an ID was accepted or left blank, start with
`identity_review.csv`. The optional JSON Lines ledger records individual
review decisions over time. One row can have several ledger entries, and
automatic matches may have none.

To query a run or compare two runs in SQL, save an [optional read-only
DuckDB
snapshot](https://seanthimons.github.io/concert/inst/skills/concert-curate/SKILL.html#optional-read-only-duckdb-snapshots)
at an explicit path. The decision ledger stays unchanged.

To share review decisions between Shiny and headless runs, use an
[optional local SQLite
project](https://seanthimons.github.io/concert/inst/skills/concert-curate/SKILL.html#optional-local-review-projects).
The guide covers migration from JSONL, verified backups with compressed
Parquet archives and the optional parallel Excel writer. Existing
workflows keep their current storage unless you opt in.

See the [working example for
`_targets.R`](https://seanthimons.github.io/concert/vignettes/headless-curation.Rmd#using-concert-with-targets)
and the [guide to review
evidence](https://seanthimons.github.io/concert/vignettes/headless-curation.Rmd#review-evidence-and-accepted-identities).

### Stop and resume curation

Shiny runs chemical searches and selected-row retries in a separate R
process. **Stop curation** or a browser disconnect stops that work. You
can resume in the same session. To resume after closing the browser,
first [open a local
project](https://seanthimons.github.io/concert/inst/skills/concert-curate/SKILL.html#review-in-shiny).
It keeps a private copy of the upload, typed session data and confirmed
lookup batches. Verified project backups include them. Protect the
project and its backups like the original data. The upload limit remains
50 MiB.

Reopen the same project as the same reviewer, choose your saved session,
then choose **Resume curation** or **Resume selected rows**. The count
shows rows with saved evidence. A row may still need another lookup or a
decision. For headless recovery, rerun with the same `cache_dir` or
iteration directory.

### One-off workbook export

``` r

concert::curate_headless(
  input_path = "path/to/input.xlsx",
  output_path = "path/to/output.xlsx",
  tag_map = list(
    chemical_name = "Name",
    casrn = "CASRN"
  ),
  harmonize = TRUE
)
```

Cleaning preserves carbon chain lengths and distributions such as
`C-12-16` and `C12 fatty alcohol`, including truncated ranges before
chain descriptors. Standalone isotope codes such as `C14` and explicit
labels such as `C14-labelled` expand to `Carbon-14` and
`Carbon-14-labelled`. An isotope match from cleaning applies only to the
matching name cell. CONCERT looks up the reported CAS number
independently. If the two identify different substances, the row stays
in review.

Cleaning also keeps chemical fragments in parentheses and brackets,
including `POLY (TETRAFLUOROETHYLENE)` and
`NITRILOTRIS (METHYLENE PHOSPHONIC ACID)`. It removes purity labels such
as `Purified` in `Purified Water` while retaining
`Chemical oxygen demand` and `Example (technical grade)`. Searches keep
ranges, ratios, hydrates, salts and family descriptions. If a lookup
returns a parent for a salt or a single substance for a class such as
`Tungsten (insoluble compounds)`, the candidate needs an explicit scope
decision before acceptance.

Names like `NA`, `Listed Below` and `No Hazardous Ingredients` stay in
review but do not trigger name searches. A CAS number on the same row is
still searched. The symbol `Na` remains searchable and uses exact case
in the local DSSTox fallback.

For `Part A: Heptane`, CONCERT tries the full name first. If the exact
search misses, it tries `Heptane` while retaining the component label
for review. The same rule covers `NFIDB:` names. A `qualifier_fallback`
hit requires a matching CAS hit or a reviewer’s choice. Labelled model
numbers such as `NFIDB:Model 2-2822` do not supply CAS evidence.

Pass the full measurement column to
[`parse_numeric_results()`](https://seanthimons.github.io/concert/reference/parse_numeric_results.md)
so it can interpret separators consistently. Both `0,05` and `0.05` mean
0.05. An isolated `1,234` could mean 1.234 or 1234. When the column
cannot resolve the ambiguity, the harmonization audit marks it
`unparseable` and the numeric value stays missing in ToxVal.

Names that CompTox leaves unresolved are looked up in the chemi
resolver. Its hits are review candidates and are checked against a local
copy of the public DSSTox database. CONCERT marks hits as `unverified`
if the local copy is missing. Membership checks run locally and check
for newer releases only when automatic updates are enabled. This option
lets CONCERT install the database (about 800 MB) and keep it current.

``` r

options(concert.dsstox_install = TRUE)  # or run ComptoxR::dss_install() yourself
```

For agent-driven curation, the package ships a runner script and a
skill:

``` r

system.file("scripts/curate_loop.R", package = "concert")
system.file("skills/concert-curate/SKILL.md", package = "concert")
```

### Chemical lookup cache

CONCERT saves chemical queries and service responses for the current OS
user in
`file.path(tools::R_user_dir("concert", "cache"), "chemicals-v1")`.
Projects and package upgrades can reuse these answers. Source rows and
review decisions stay with the run. Query text can be sensitive,
especially when several people use one Shiny service account.

CONCERT reuses CICHEM matches, ambiguous results and misses for the same
local database snapshot. It retries failed queries and checks for
conflicts with current CompTox evidence on each search.

WQX reuses fuzzy scores and ties for the same normalized name while the
canonical dictionary keys and their order stay the same. Each search
still checks the current threshold, chemical identity and CAS evidence.

CONCERT splits rejected Chemi requests to isolate failed queries and
retries unanswered batches on later runs. It caches `CONVERTED`
responses without assigning an identity and keeps earlier DSSTox and CTX
candidates alongside new Chemi results for review. Chemi results are
scoped to the endpoint. After a failed refresh, CONCERT retries the
requested names, parents and structure transformations on the next run.

CONCERT reuses isotope names from batch and shared enrichment caches and
retries missing names on the next run.

With `desalt = TRUE`, CONCERT batches parent names and reuses exact
searches. For simple salts, it takes QSAR-ready and MS-ready SMILES from
enrichment or a local DSSTox build that includes them, then matches each
form against original structures in CICHEM and DSSTox. Complex or
unresolved cases use individual Chemi standardization requests because a
batch can lose the link between two salts and their shared parent.
CONCERT caches confirmed Chemi results by DTXSID and workflow. Large
batches start with two connections, increase to four after successful
requests, and slow down on errors. Each completed window saves valid
transformations by endpoint, workflow and original SMILES. Rerun with
the same cache to resume after interruption. The salt keeps its original
identity.

Local DSSTox matching requires original SMILES and a unique
`QSAR_READY_SMILES` or `MS_READY_SMILES` for the requested workflow.
CONCERT checks each independently in `dsstox_properties` or the
long-form lookup table. Missing or ambiguous matches fall back to Chemi.

Set `options(concert.chemical_cache = FALSE)` to disable sharing or set
it to a private directory to change the cache root. Use
`curate_headless(refresh_cache = TRUE)` to recompute WQX scores and
fetch fresh answers for the current input.

### Local PubChem search

Run
[`concert::install_pubchem_synonyms()`](https://seanthimons.github.io/concert/reference/install_pubchem_synonyms.md)
once to download and verify [PubChem’s filtered
synonyms](https://ftp.ncbi.nlm.nih.gov/pubchem/Compound/Extras/). Allow
about 1.1 GB for the temporary download and 3 GB for the database at
`file.path(tools::R_user_dir("concert", "cache"), "pubchem.duckdb")`.
Use `refresh = TRUE` to rebuild alongside the current file before
replacing it. Set `options(concert.pubchem_path = FALSE)` to skip local
PubChem or supply a different database path.

With `pubchem = TRUE`, CONCERT checks uncached names and CID–DTXSID
links locally first. It sends large groups of unresolved names to
PubChem Identifier Exchange and checks ambiguous, omitted and
punctuation variants individually using form POST. Without the database,
bulk misses also get individual checks. Remaining CIDs are fetched in
batches. PubChem supplies review evidence only. A new snapshot starts a
separate evidence cache. Failed requests are retried on the next run.

### Early review

By default,
[`curate_iterate()`](https://seanthimons.github.io/concert/reference/curate_iterate.md)
writes only the final review. With `desalt <- TRUE` in the decisions
file, set `defer_parents = TRUE` to start reviewing
`early-review/pending.csv` while structure lookups run. Salt-name
candidates are already available.

The `Pending CSV available` message means the complete preliminary CSV
is ready to open, even while CONCERT builds grouped reports. Wait for
`Review available` before opening those reports.

``` r

concert::curate_iterate("output/loop/decisions.R", defer_parents = TRUE)
```

With `pubchem <- TRUE`, you can also set `defer_pubchem = TRUE` to
[defer PubChem
evidence](https://seanthimons.github.io/concert/vignettes/headless-curation.Rmd#re-running-after-review-edits).
Use either flag alone or both together for one preliminary review. With
both deferrals enabled and `callr` installed, CONCERT can run large
Chemi structure standardization batches alongside PubChem lookups. If
the background worker is unavailable, the lookups run sequentially. With
both deferrals enabled, `pubchem-review/pending.csv` adds PubChem
evidence as soon as that review is ready. The final directory includes
structure parents and remains the only location for exports and the run
lock.

Within a run, CONCERT rebuilds the queue after PubChem and reuses the
last pre-parent queue and grouped summaries only when their inputs are
unchanged. The final identity report always includes the latest parent
results.

The preliminary and final reviews share one primary search. If any
lookups still fail after automatic retries, CONCERT lists them in
`status.md`. Rerun
[`curate_iterate()`](https://seanthimons.github.io/concert/reference/curate_iterate.md)
after the service recovers to retry them. The main output directory
contains the final evidence and run lock.

### Grouped review and search verification

``` r

run <- concert::curate_iterate(
  "output/loop/decisions.R",
  group_review = TRUE, defer_parents = TRUE, defer_pubchem = TRUE
)
```

Open `review_groups.html` to expand repeated cases and see their source
row numbers. `review_groups.csv` lists counts and decision keys. The
usual `pending.csv` and `identity_review.csv` retain individual records.
To apply a pick or flag to one group, include its final `review_group`
key alongside `name` and, when applicable, `casrn` in `review_picks` or
`row_flags`. Supply a key on every row of a table that uses this column.
Keys depend on the source context and automated evidence. Harmonization
preserves group keys. Deferred evidence can change preliminary keys. An
unmatched grouped pick or flag blocks completion and export until you
reconcile it.

`name_advisories.csv` flags formula-like names, explicit mixture
wording, generic descriptions and parenthetical hazard warnings in the
original Name columns. CONCERT checks generic labels and short aliases
(2–5 letters that differ from the preferred name regardless of case) in
Name, Synonym and Other columns. It checks the matched synonym and
rechecks automatic picks. Candidates stay visible and require matching
CAS evidence or explicit review for acceptance.

For registered names such as “Terpenes and Terpenoids, sweet
Orange-oil”, an exact preferred name and matching CAS can suppress the
proposed split. The cleaning warning and `split_suppression_reason`
remain in `identity_review.csv`.

`verification_status` describes primary searches. A `lookup_failed`
result can be retried. A `verified_no_match` means the primary search
completed without an identity. Check `insufficient_evidence` and
`conflicting_identity` alongside `verification_reason`. Failed CAS
searches and conflicting assignments for one CAS hold automatic picks.
An unavailable name check can still leave an accepted identity. Use
`strict = TRUE` to require all lookups to complete.

For a tied exact name, a CAS lookup can select a member of the tie. A
CAS outside that set requires manual review, even when its synonyms
match the input. Scoring compares distinct DTXSIDs, including tied
candidates. An automatic win needs a scored runner-up and a complete
comparison. Unresolved conflicts stay in review through bulk acceptance
and replay of saved picks.

Grouped review ranks pending cases by risk. The HTML also lists accepted
low-similarity warnings from `similarity_groups.csv`. A preferred name
in an apparent alias list lowers review priority without changing the
match. For direct checks use
[`is_formula_name()`](https://seanthimons.github.io/concert/reference/is_formula_name.md),
[`extract_hazard_warnings()`](https://seanthimons.github.io/concert/reference/extract_hazard_warnings.md)
and `extract_mixture(x, include_keywords = TRUE)`. The default mixture
check still looks for ratios only.

Both
[`curate_iterate()`](https://seanthimons.github.io/concert/reference/curate_iterate.md)
and
[`curate_headless()`](https://seanthimons.github.io/concert/reference/curate_headless.md)
support two independent controls.

- `offline = TRUE` uses installed snapshots and cached results. Prepare
  any required reference downloads before disconnecting. Unanswered
  requests stay eligible for retry.
- `strict = TRUE` blocks final export on unresolved lookup failures,
  including cached failures. The iteration keeps review diagnostics and
  writes no mapping or completion lock. The `concert_verification_error`
  condition carries the recovery table even with `write_files = FALSE`.
  Verification checks search availability. Identity review still
  applies.

Repeated transient failures can pause a route for the rest of a run.
Other routes and cached results remain available. Inspect `run$recovery`
or `recovery.csv` (headless writes `<output_path>.recovery.csv`). A
blank query means only a failure summary was available. Treat this file
as private. Rerun online with the same cache after service returns. Use
the same verification and grouping options when checking a run lock.

### Replay scripts

A curation run leaves one self-contained `replay.R` that reproduces it;
the app’s **Download R script** gives the same file. Review decisions
sit inside the script as CSV blocks, one decision per line, keyed by
chemical name and CASRN, not by row position, so they still apply after
rows are added to or removed from the input:

``` r

multi_analyte_resolutions <- read_decision_table(text = r"---(
name,casrn,action,value,note
Lead + Zinc,,split,Lead; Zinc,confirmed against the SDS
"1,2-Dichloroethane and water",,keep,,
)---")
```

Edit a decision by editing its line. A value that contains a comma goes
in double quotes; a line with the wrong number of fields, or a CASRN
that a spreadsheet rewrote as a date, stops the replay instead of being
applied.

## Export Re-Import

CONCERT exports include a `Pipeline Config` sheet with a
`concert_export` marker. Legacy export markers from the former package
name are no longer accepted.

Upload an exported workbook through the ordinary file-upload control and
choose **Resume Session** to restore its review decisions, source
evidence and applied cleaning choices. **Treat as Raw Data** starts a
new workflow. Sidebar **Import Configuration** restores selected
configuration rather than the full session.

## Security

CONCERT is built for local or internal use. It has no authentication:
anyone who can reach the app can upload files and download curated
results. Do not deploy it to a public URL as-is; put it behind your
organization’s SSO or an auth layer such as
[shinymanager](https://datastorm-open.github.io/shinymanager/).

## Development

From a checkout, start R (4.6.1) in the repository root; renv bootstraps
on first launch. Restore the locked environment, which includes test
dependencies:

``` r

renv::restore()
devtools::load_all()
```

After deliberately changing dependencies, run `renv::snapshot()` and
commit `renv.lock`. `renv::status()` checks for drift.

Pull requests run `air format --check .` and `jarl check .`. To
reproduce these checks locally, use the versions pinned in the
[pre-commit
configuration](https://seanthimons.github.io/concert/.pre-commit-config.yaml).
Run `air format` on the files you edited before committing.

Routine CI runs the locked review and module-rendering tests on Windows
with R 4.6.1 and the dependencies in `renv.lock`, plus commit and secret
checks. The Linux, Windows, and macOS package-check matrix runs only
when **R-CMD-check** is started manually in GitHub Actions. The release
workflow independently runs `R CMD check` on Linux and rejects errors or
warnings before publishing. Run
[`devtools::test()`](https://devtools.r-lib.org/reference/test.html)
locally for the full regression suite; package archives currently
exclude `tests/`, so package checks do not run those tests.

### Curation benchmarks

The [100k and 1M row
comparison](https://seanthimons.github.io/concert/docs/benchmarks/session-119/README.md)
covers Shiny rendering, headless processing, SQLite review projects,
parallel Excel export, backup sizes and recovery. See the [original
storage
spike](https://seanthimons.github.io/concert/docs/benchmarks/session-175/README.md)
for the cache and upload decisions. You can [reproduce the
comparison](https://seanthimons.github.io/concert/docs/benchmarks/session-119/methods.md)
with synthetic data.

Use a fresh R session with the build under test installed. Pass a
Chemical Janitor or Stratum decisions file and a new directory for each
measurement. The benchmark writes private review files, measured stage
times, first and final review times, and Linux process peak RSS when
available. Stages overlap and the parent process measurement excludes
separate workers.

``` r

source("scripts/benchmark_curation.R")
decisions <- "output/loop/decisions.R"
benchmark_curation(decisions, "output/cold", "cold")
benchmark_curation(decisions, "output/warm", "warm",
  seed = "output/cold/shared", baseline = "output/cold/iteration.rds")
benchmark_curation(decisions, "output/offline", "offline",
  seed = "output/warm/shared", baseline = "output/warm/iteration.rds")
benchmark_outage("output/simulated")
benchmark_cleaning(100000L)
benchmark_cleaning(1000000L)
```

Cold runs start with empty response caches and keep installed databases.
Iterations use gzip-compressed RDS. Warm and seeded offline runs work on
a private copy. After a successful run, identical seed files are stored
once by SHA-256 in `.benchmark-references` alongside the run
directories. Keep that directory with the runs. Subsequent benchmarks
can still use `seed = "output/warm/shared"`. Comparisons check cleaning,
gained, lost or reassigned identities, and evidence fields that changed
or became empty. Inspect differences in the saved iterations. The
simulated outage uses mocked HTTP 503 failures and checks recovery. The
synthetic scale test exercises repeated-name cleaning and formula
detection in 50,000-row blocks.

For private benchmark storage, preview the retention plan with Python
3.9+ before applying it. Keep the two newest verified measurements per
decisions file unpacked. Mark additional runs or whole studies with a
`.pin` file. Runs without a completion marker, with outstanding
recovery, or marked `.running` are skipped. Keep active work outside the
archive operation.

``` sh
python3 scripts/benchmark_archive.py output
python3 scripts/benchmark_archive.py output --apply
python3 scripts/benchmark_archive.py output --restore cold output/restored-cold
```

Only older iteration objects and private chemistry cache files are
archived. The command verifies each gzip object against the original
SHA-256 before removing the source file. Keep `.benchmark-archive` with
each run’s `benchmark-archive.json`. Restore uses a new directory and
verifies every payload. Reports, inputs and seed indexes remain in
place.

To benchmark the review table on the 8,216-row case:

``` r

source("scripts/benchmark_review_results.R")
benchmark_review_results()
run_review_benchmark_app()
```

Source identifiers can be configured explicitly in headless workflows
with `tag_map = list(chemical_name = "Name", source_dtxsid = "DTXSID")`.
The `DTXSID` role validates IDs through EPA CompTox chemical details and
retains raw values, normalized candidates, validation status, authority,
and timestamp as review evidence. Registry membership does not establish
correspondence to the source name or chemical scope and does not
automatically assign consensus. Unavailable validation remains distinct
from a definitive missing record.

Retained identifier columns without this role produce unused-column
diagnostics. Use `ignored_identifier_cols = "dtxsid_metadata"` to
deliberately keep an identifier column as metadata. This configuration
is preserved in generated replay scripts and workbook Pipeline Config.
Raw columns named `dtxsid` or `dtxsid_*` remain input data and cannot
become lookup votes through their names. `Other` retains its generic
name-search behavior; it does not provide source ID validation.
