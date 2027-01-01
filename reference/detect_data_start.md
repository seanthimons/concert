# Main ensemble detection function combining all methods

Main ensemble detection function combining all methods

## Usage

``` r
detect_data_start(
  df,
  mode = "auto",
  manual_row = NULL,
  min_filled_ratio = 0.7,
  min_cols = 3,
  scan_rows = 50
)
```

## Arguments

- df:

  Data frame to analyze

- mode:

  Detection mode: "auto" or "manual"

- manual_row:

  Manual header row number (used if mode = "manual"). A run of rows such
  as `1:2` reads a header that spans several rows.

- min_filled_ratio, min_cols:

  Passed to
  [`detect_data_start_heuristic()`](https://seanthimons.github.io/concert/reference/detect_data_start_heuristic.md)

- scan_rows:

  Passed to
  [`detect_by_type_consistency()`](https://seanthimons.github.io/concert/reference/detect_by_type_consistency.md)

## Value

List with detection results including all_results for debugging.
`header_rows` holds every header row, `header_row` the last of them, and
`sheet` the worksheet name (NULL for CSV). Rows count from the first
non-blank row of the sheet, as in `df`, so they can differ from Excel's.

## Details

When `df` carries merged ranges (see
[`safely_read_file()`](https://seanthimons.github.io/concert/reference/safely_read_file.md)),
automatic detection also takes in the group labels above, and the
sub-labels below, the detected header row. A manual row is used exactly
as given.

The method with the highest confidence wins. Ties go to the earlier
method in the order heuristic, pattern, type_consistency.
