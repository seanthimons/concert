# Safely read a file with multiple fallback strategies

Safely read a file with multiple fallback strategies

## Usage

``` r
safely_read_file(filepath, file_ext, sheet = NULL)
```

## Arguments

- filepath:

  Character. Path to the file to read

- file_ext:

  Character. File extension (csv, xlsx, xls)

- sheet:

  Character or NULL. Excel worksheet to read. NULL reads the first
  visible sheet. Ignored for CSV files.

## Value

A tibble with the raw file contents (no header parsing). Excel reads
carry the sheet name in `attr(x, "sheet")` and, for `.xlsx`, the merged
cell ranges in `attr(x, "merges")`. Merged cells are not filled here;
[`extract_clean_data()`](https://seanthimons.github.io/concert/reference/extract_clean_data.md)
does that.
