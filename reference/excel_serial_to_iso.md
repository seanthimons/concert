# Date serials that readxl cannot convert, as ISO dates

LibreOffice also stores dates before 1900, as negative serials, and
counts those before 15 October 1582 in the Julian calendar.

## Usage

``` r
excel_serial_to_iso(serial)
```

## Arguments

- serial:

  Days since 1899-12-30.
