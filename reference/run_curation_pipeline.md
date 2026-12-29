# Orchestrate the full curation pipeline: dedup -\> search -\> map -\> consensus -\> resolution

When a local CICHEM database is available, scytale looks up names and
validated CAS numbers first. Only a single matching chemical with one
active DTXSID can supply a local hit. Ambiguous and missing matches go
to CompTox. CONCERT cross-checks local hits against CompTox and retains
conflicting identities as tied candidates, even on the first search. Set
`options(concert.cichem_path = FALSE)` to disable local search, or set
it to an extracted CICHEM DuckDB file to select a specific snapshot.

## Usage

``` r
run_curation_pipeline(
  clean_data,
  column_tags,
  progress_callback = NULL,
  dedup_only = FALSE,
  wqx_threshold = 0.85,
  starts_with = FALSE,
  pubchem = FALSE,
  original_data = NULL,
  desalt = FALSE,
  ignored_identifier_cols = character(),
  source_lookup_fn = source_identifier_lookup,
  wqx_cas_lookup_fn = validate_and_lookup_cas
)
```

## Arguments

- clean_data:

  The cleaned data frame (data_store\$clean)

- column_tags:

  Named list (col_name -\> "Name"\|"CASRN"\|"Other"\|"Synonym"). A
  "Synonym" column holds `;`-separated extra names for the row's own
  chemical (see
  [`format_synonyms()`](https://seanthimons.github.io/concert/reference/format_synonyms.md)).
  Each part is looked up and the column contributes one evidence source
  for its row; it never adds rows. Like any other tagged column it
  counts as a consensus source, so rows whose synonym cell is empty or
  unresolved reach at most `agree_caveat`.

- progress_callback:

  Optional function(stage, message) for reporting progress to Shiny

- dedup_only:

  If TRUE, return after dedup stage with just counts (for preview)

- wqx_threshold:

  Numeric WQX fuzzy matching threshold.

- starts_with:

  Logical. If TRUE, enables CompTox starts-with fallback search for
  names unresolved by exact, CAS, and WQX matching.

- pubchem:

  Logical. If TRUE, add exact-name PubChem candidates for unresolved
  rows without assigning DTXSIDs.

- original_data:

  Optional input rows used for the original name lookup.

- desalt:

  Logical. If TRUE, suggest parent names and DTXSIDs for unresolved salt
  names without assigning them. Independent of `pubchem`.

- ignored_identifier_cols:

  Deliberately unused identifier metadata columns.

- source_lookup_fn:

  Injectable authoritative DTXSID details lookup, used for source DTXSID
  columns and for the names of isotope rows resolved during cleaning.

- wqx_cas_lookup_fn:

  Injectable CAS lookup for canonical WQX dictionary evidence. Receives
  deduplicated valid CAS values and returns original_cas (or
  validated_cas), dtxsid, preferredName, and optional lookup_status. All
  hits remain review candidates; no candidate is selected or accepted.
  Statuses distinguish candidate, not_found, unavailable, missing,
  invalid, and ambiguous dictionary evidence. Independent of `pubchem`.
  Mapped `wqx_match_distance` is lossless 17-digit decimal text for
  portable evidence fingerprints; the matcher's `match_distance` remains
  numeric.

## Value

List with results, dedup_summary, search_summary, consensus_summary,
synonym_diagnostics (columns that look comma-delimited), and
search_failures (lookups whose API call failed; see
[`search_failure_summary()`](https://seanthimons.github.io/concert/reference/search_failure_summary.md)).
In shadow mode a full run also returns `tie_shadow`, one row per
distinct CICHEM name selected for an individual CompTox tie check.

## Details

A conflict between an exact Name hit and a CAS hit requires manual
review. Whole-field disclosures such as `Listed Below` stay in the
review data without generating a name query. Independent CAS and DTXSID
evidence remains available.

A missed Name with a source prefix (`NFIDB:` or a component label such
as `Part A:`) gets a second exact lookup without the prefix. Otherwise,
a trailing isomer or technical qualifier can be omitted for that lookup.
The original name stays intact and the fallback query is recorded in the
source's `searchName` field. A `qualifier_fallback` hit needs a matching
CAS hit or an explicit reviewer pick.

Exact queries, resolver responses and PubChem evidence are shared across
projects for the current OS user. See
[`curate_headless()`](https://seanthimons.github.io/concert/reference/curate_headless.md)
for cache controls. Set `options(concert.chemical_cache = FALSE)` to opt
out.

**Shadow mode** Set `options(concert.local_name_ties = "shadow")` to
evaluate the local DSSTox shortcut while keeping normal individual
CompTox checks and cache reuse. The default (`FALSE`) runs those checks
without the comparison. `TRUE` enables the shortcut. These settings do
not add a consensus vote.

In `tie_shadow`, `eligible` predicts which names qualify on a cold run.
`would_skip` excludes names with a cached GET answer. Counts refer to
result rows for each name. `extra_dtxsids` lists IDs returned only by
GET, including lower-ranked hits. `missed_conflict` flags an eligible
name with a best-ranked GET alternative, even when replaying saved
evidence. It is `NA` for ineligible names or when no ranked GET result
was available (`get_verified = FALSE`). A matching result measures
agreement with the full search and does not establish the correct
chemical identity.

Each normalized CAS number and DTXSID pair counts once per row in
consensus and QC, even when supplied, extracted or found through a name.
A class or form that disagrees with the lookup evidence requires a
scoped identity decision before a candidate can become an accepted
identity. All mapped lookup fields remain available for audit. A
separate name match still corroborates a CAS hit and conflicting DTXSIDs
still disagree.
