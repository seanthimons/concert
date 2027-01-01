# List the worksheets of an Excel workbook

List the worksheets of an Excel workbook

## Usage

``` r
excel_sheet_info(filepath)
```

## Arguments

- filepath:

  Path to an `.xlsx` or `.xls` file.

## Value

Tibble with `name`, `hidden` and `part` (the worksheet's path inside an
`.xlsx`). `.xls` files do not report hidden sheets, so `hidden` is
`FALSE` and `part` is `NA` for them. Chart sheets are left out.
