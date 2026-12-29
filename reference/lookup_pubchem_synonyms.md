# Check names against the local PubChem filtered synonym database

Check names against the local PubChem filtered synonym database

## Usage

``` r
lookup_pubchem_synonyms(query, path = pubchem_path())
```

## Arguments

- query:

  Chemical names.

- path:

  Database file. Defaults to the current user's CONCERT cache.

## Value

A data frame of query, cid and exact. Inexact rows indicate a possible
punctuation variant for online verification and have no CID. Absent
names have no rows.
