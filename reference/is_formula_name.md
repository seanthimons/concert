# Identify names consisting entirely of a molecular formula

Checks case-sensitive element symbols, counts, simple groups, hydrates
and charge suffixes. Both CO and Co qualify. Single letters are
excluded. Matching syntax does not establish chemical identity.

## Usage

``` r
is_formula_name(x)
```

## Arguments

- x:

  Character vector of names.

## Value

A logical vector preserving missing values.
