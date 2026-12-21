# Never read a developer's real chemical queries or persist mocked API responses.
withr::local_options(concert.chemical_cache = FALSE, .local_envir = testthat::teardown_env())
