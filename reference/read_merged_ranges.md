# Merged ranges of an xlsx sheet, in the row and column numbers of `df`

readxl drops leading blank rows and columns, so sheet coordinates are
shifted by comparing `df` with a read anchored at A1.

## Usage

``` r
read_merged_ranges(filepath, sheet, part, df)
```

## Value

Tibble with `r1`, `r2`, `c1`, `c2`; no rows when nothing is merged;
`NULL` when the ranges cannot be known (`.xls`).
