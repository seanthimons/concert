# Identify isotope rows that are already pre-resolved to DTXSID

Isotope normalization can canonicalize WQX radiochemical names without a
CompTox DTXSID. An isotope ID can replace a search for the matching name
alone. CAS numbers and other tagged cells remain independent. Unresolved
isotope names remain eligible for WQX matching.

## Usage

``` r
get_pre_resolved_isotope_rows(clean_data)
```

## Arguments

- clean_data:

  Cleaned data frame containing cleaning_flag and isotope_dtxsid

## Value

Integer row indices for pre-resolved isotope rows
