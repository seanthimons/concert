# Stage 3: run the CompTox curation search and optional candidate postprocessing

Stage 3: run the CompTox curation search and optional candidate
postprocessing

## Usage

``` r
stage_curate(
  state,
  wqx_threshold = 0.85,
  starts_with = FALSE,
  postprocess_candidates = FALSE,
  cache_dir = NULL,
  pubchem = FALSE,
  desalt = FALSE,
  desalt_workflows = c("qsar-ready", "ms-ready"),
  refresh_cache = FALSE
)
```

## Arguments

- state:

  State list from
  [`stage_clean()`](https://seanthimons.github.io/concert/reference/stage_clean.md).

- wqx_threshold:

  Numeric WQX fuzzy matching threshold.

- starts_with:

  Logical. If TRUE, enables CompTox starts-with fallback search for
  names unresolved by exact, CAS, and WQX matching.

- postprocess_candidates:

  Logical. If TRUE, runs the same enrichment, similarity scoring, and
  auto-resolve pass used by the Shiny app after curation. Default FALSE
  for backward compatibility.

- cache_dir:

  Optional directory for one dataset's search snapshots, candidate
  enrichment, structure parents and confirmed lookup batches. Rerun with
  the same inputs to recover after an interruption. Set
  `options(concert.checkpoint_rows = 50L)` to reduce the number of
  queries per checkpoint from the default maximum of 200. Use separate
  directories for concurrent runs. Reading and cleaning always run. An
  unchanged primary search can be reused when review inputs change or
  PubChem is enabled later. With NULL (default), no standalone dataset
  snapshot is saved. An opt-in local project retains verified lookup
  batches independently. Chemical queries and answers are still shared
  across projects and package upgrades under
  `file.path(tools::R_user_dir("concert", "cache"), "chemicals-v1")`.
  Set `options(concert.chemical_cache = FALSE)` to disable sharing or
  set that option to a private cache root. Shared entries can contain
  sensitive query text. Source rows and review decisions stay in the
  dataset.

- pubchem:

  Logical. If TRUE, searches unresolved names in PubChem and exports
  candidates without assigning DTXSIDs.

- desalt:

  Logical. If TRUE, suggests salt parent candidates without assigning
  parent DTXSIDs, and adds structure-based `parent_dtxsid_`,
  `parent_name_`, `parent_casrn_`, and `parent_status_<workflow>`
  columns for resolved rows via local structure matching and Chemi
  fallback. Independent of `pubchem`.

- desalt_workflows:

  Standardizer workflows used when `desalt = TRUE`: "qsar-ready",
  "ms-ready", or both (default).

- refresh_cache:

  Logical. If TRUE, discard active run caches under `cache_dir` and
  bypass shared answers for this search. Successful responses update the
  user cache without clearing unrelated entries.

## Value

The state with `resolution_state`, `consensus_summary`,
`enrichment_cache`, `enrichment_failed`, and `script_baseline_state`
added. Shadow mode also adds `tie_shadow` as described in
[`run_curation_pipeline()`](https://seanthimons.github.io/concert/reference/run_curation_pipeline.md).
With `options(concert.cas_evidence = "shadow")`, `cas_evidence` records
the source, extraction confidence and lookup result of each mapped
field.
