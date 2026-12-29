# Coerces and validates a string to a standard CASRN format

This function attempts to convert a string into a valid Chemical
Abstracts Service Registry Number (CASRN). It handles common data
quality issues such as extra non-digit characters, missing hyphens, and
leading zeros. The digits must belong to one uninterrupted block,
optionally hyphenated. Surrounding text is allowed. Separate numbers in
the same string are never joined. Use
[`extract_cas()`](https://seanthimons.github.io/concert/reference/extract_cas.md)
to search text for multiple CASRNs. The function trims leading zeros,
formats the number as "xx-yy-z" and validates it using the
[`is_cas()`](https://seanthimons.github.io/concert/reference/is_cas.md)
check-digit algorithm. Labelled model and product codes, EC-formatted
identifiers, EC/EINECS/ELINCS labels and E-prefixed numeric identifiers
such as SRS codes are rejected before stripping non-digits.

## Usage

``` r
as_cas(x)
```

## Arguments

- x:

  A character vector of potential CASRN strings.

## Value

A character vector of the same length as `x`. Returns the correctly
formatted, canonical CASRN string if valid, otherwise returns
`NA_character_`.

## See also

[`is_cas()`](https://seanthimons.github.io/concert/reference/is_cas.md)
for the underlying validation logic.

## Examples

``` r
# Handles standard and padded formats
as_cas("50-00-0")
#> [1] "50-00-0"
as_cas("0050-00-0") # Padded with leading zeros
#> [1] "50-00-0"
as_cas("000575-38-2") # Another padded example
#> [1] "575-38-2"

# Handles extra characters and missing hyphens
as_cas("CAS: 7732-18-5")
#> [1] "7732-18-5"
as_cas("50000")
#> [1] "50-00-0"

# Returns NA for invalid CASRNs
as_cas("50-00-1") # Invalid check digit
#> [1] NA
as_cas("not-a-casrn")
#> [1] NA
```
