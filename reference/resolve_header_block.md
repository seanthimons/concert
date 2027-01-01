# Find every row of a header that uses merged cells

Starts from the detected row and adds rows only where the merged ranges
show that they belong to the same header:

- below: the next row holds only labels (no numbers or CASRNs), and
  either a label is merged down into it or it splits a label merged
  across columns

- above: a label is merged down from the row above, or that row holds
  group labels merged across part of the table

## Usage

``` r
resolve_header_block(raw_df, header_row)
```

## Value

Integer vector of consecutive rows.
