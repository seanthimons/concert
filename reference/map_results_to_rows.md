# Map lookup results back to all original rows

Map lookup results back to all original rows

## Usage

``` r
map_results_to_rows(df, dedup_key_map, lookup_results, pre_resolved = NULL)
```

## Arguments

- df:

  Original data frame

- dedup_key_map:

  Dedup key map from deduplicate_tagged_columns

- lookup_results:

  Lookup results from run_tiered_search

- pre_resolved:

  Optional tibble with row_idx, column_name, dtxsid, preferredName and
  source_tier for pre-resolved name cells. Only the matching name cell
  receives this evidence.

## Value

Original df with lookup columns joined back
