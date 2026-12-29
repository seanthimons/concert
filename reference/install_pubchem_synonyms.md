# Build the local PubChem filtered synonym database

Downloads PubChem's filtered synonym file and verifies its published MD5
before building a DuckDB snapshot. An existing file is reused unless
refresh is requested. A failed build leaves the old snapshot in place.

## Usage

``` r
install_pubchem_synonyms(
  path = pubchem_path(),
  refresh = FALSE,
  source = NULL,
  md5 = NULL
)
```

## Arguments

- path:

  Database file. Defaults to the current user's CONCERT cache.

- refresh:

  Replace an existing snapshot after a successful build.

- source:

  Optional path to an already downloaded filtered gzip file.

- md5:

  Expected checksum, required with a local source.

## Value

The database path, invisibly.
