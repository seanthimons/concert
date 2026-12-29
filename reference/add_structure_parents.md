# Add structure-based parent DTXSIDs for resolved rows

Matches simple salts to original structures in CICHEM and DSSTox, using
Chemi for ambiguous, complex or unmatched structures. Writes
`parent_dtxsid_<workflow>`, `parent_name_<workflow>`,
`parent_casrn_<workflow>`, and `parent_status_<workflow>` columns per
workflow. `consensus_dtxsid` is never changed. Results are cached per
DTXSID and workflow. The run's saved parents take precedence over shared
results for the same Chemi endpoint. Omitted IDs and failed lookups are
retried on the next call. Explicit no-structure responses stay cached.

## Usage

``` r
add_structure_parents(
  df,
  cache = NULL,
  workflows = DESALT_WORKFLOWS,
  lookup_fn = desalt_lookup_structures,
  stdize_fn = desalt_standardize,
  refresh_cache = FALSE,
  enrichment_cache = NULL,
  batch_fn = chemi_standardizations
)
```

## Arguments

- df:

  Resolution state with `consensus_dtxsid`.

- cache:

  Parent cache from a previous call, or NULL.

- workflows:

  One or both of "qsar-ready" and "ms-ready".

- lookup_fn, stdize_fn:

  Injectable DTXSID structure lookup and standardizer calls.

- refresh_cache:

  Bypass shared parent results for this search.

- enrichment_cache:

  Optional candidate details with original and standardized SMILES.

- batch_fn:

  Standardizer for large batches of distinct structure and workflow
  pairs.

## Value

List with `data` and `cache`.
