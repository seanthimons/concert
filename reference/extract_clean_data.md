# Extract clean data based on detection results

Merged ranges recorded by
[`safely_read_file()`](https://seanthimons.github.io/concert/reference/safely_read_file.md)
are resolved here: a label merged across columns names each of them,
labels stacked over a column are joined, and a value merged down a
column is repeated on each row it covers.

## Usage

``` r
extract_clean_data(raw_df, detection)
```

## Arguments

- raw_df:

  Raw data frame

- detection:

  Detection results from detect_data_start()

## Value

Cleaned data frame with proper headers
