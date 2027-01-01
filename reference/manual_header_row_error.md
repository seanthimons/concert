# Validate a manual header row against the raw data

Validate a manual header row against the raw data

## Usage

``` r
manual_header_row_error(row, n_rows)
```

## Arguments

- row:

  Requested header row, or a run of consecutive rows for a header that
  spans several rows

- n_rows:

  Number of rows in the raw data

## Value

NULL when valid, otherwise a user-facing error message
