# Guess merged cells by filling down the first column

For files that do not record merged cells (CSV, `.xls`): fills the first
column down when more than 30% of it is blank. `.xlsx` files record
their merged ranges, which
[`extract_clean_data()`](https://seanthimons.github.io/concert/reference/extract_clean_data.md)
uses instead.

## Usage

``` r
handle_merged_cells(df)
```

## Arguments

- df:

  Data frame to process

## Value

Data frame with filled merged cells
