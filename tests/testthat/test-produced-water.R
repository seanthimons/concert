# The 19 manual exclusions in scripts/reference/epa/PW_ChemicalCuration.R:670-688.
# Registry labels are paired with their local primary CAS, not inferred corrections
# to the source records. Exercise the same CAS-only condition with no name hits.
test_that("the produced-water exclusions remain reviewable without deleting the CAS candidates", {
  cases <- tibble::tribble(
    ~chemical                                                                                                           , ~preferred                                                                                     , ~id               , ~registry     , ~formula       ,
    "n-olefins"                                                                                                         , "Sulfonic acids, C12-14-2-alkene"                                                              , "DTXSID001064786" , "68910-46-3"  , NA_character_  ,
    "1, 3-dixolane-4-methanol, 2, 2-dimethyl-"                                                                          , "2-Methylquinazoline"                                                                          , "DTXSID001315600" , "700-79-8"    , "C9H8N2"       ,
    "n-olefins"                                                                                                         , "(2a,3-Dihydrobenz[cd]indol-1(2H)-yl)phenylmethanone"                                          , "DTXSID001337377" , "124465-55-0" , "C18H15NO"     ,
    "phenol  formaldehyde resin"                                                                                        , "Ammonium chloride"                                                                            , "DTXSID0020078"   , "12125-02-9"  , "ClH4N"        ,
    "silica substrate"                                                                                                  , "17beta-Estradiol"                                                                             , "DTXSID0020573"   , "50-28-2"     , "C18H24O2"     ,
    "phenol formaldehyde resin"                                                                                         , "Diethylenetriaminepenta(methylenephosphonic acid)"                                            , "DTXSID0027775"   , "15827-60-8"  , "C9H28N3O15P5" ,
    "vinylidene c hloridemethylacrylate copolymer"                                                                      , "Pyrrolo[2,3-b]pyrrole"                                                                        , "DTXSID00603515"  , "250-72-6"    , "C6H4N2"       ,
    "tetrakis (hydroxymethyl) phosphonium sulphate (2:1) "                                                              , "DNA (mouse strain C57BL/6J clone K330328H03 EST (expressed sequence tag))"                    , "DTXSID101026448" , "555566-30-8" , NA_character_  ,
    "benzene, c-10-16 alkyl derivatives"                                                                                , "Titanium alloy, base -"                                                                       , "DTXSID101340006" , "68848-87-3"  , NA_character_  ,
    "oganophilic clay"                                                                                                  , "2-(BROMOMETHYL)-1,3-DINITROBENZENE"                                                           , "DTXSID10445807"  , "93213-74-2"  , "C7H5BrN2O4"   ,
    "organophilic clay"                                                                                                 , "2-(BROMOMETHYL)-1,3-DINITROBENZENE"                                                           , "DTXSID10445807"  , "93213-74-2"  , "C7H5BrN2O4"   ,
    "phenol-formaldehyde resin"                                                                                         , "4-Methyl-3,4-dihydro-2H-pyrrole-5-carbonitrile"                                               , "DTXSID10528720"  , "90036-35-4"  , "C6H8N2"       ,
    "quaternary ammonium compounds, benzyl-c12-c18-alkyldimethyl, chlorides"                                            , "Naltrexone methobromide"                                                                      , "DTXSID30868236"  , "73232-52-7"  , "C21H26BrNO4"  ,
    "solvent naptha (petroleum), heavy arom."                                                                           , "2-Acetyl-3-[(difluoroboranyl)oxy]-5alpha-androst-2-en-17beta-yl acetate"                      , "DTXSID401339856" , "6742-94-5"   , "C23H33BF2O4"  ,
    "polyoxyethelenedimethylliminioethylenedimethylliminioethylenedichloride"                                           , "O-[4-Hydroxy-3-(2-methylpropyl)phenyl]-3,5-diiodotyrosine"                                    , "DTXSID501195655" , "10468-95-8"  , "C19H21I2NO4"  ,
    "d-glucuronic acid, polymer with 6-deoxy-l-mannose and d-glucose, acetate, calcium magnesium potassium sodium salt" , "Diutan gum"                                                                                   , "DTXSID5049578"   , "125005-87-0" , NA_character_  ,
    "petroleum, oxidized"                                                                                               , "methyl 4-{[(1,3,7-trimethyl-2,6-dioxo-2,3,6,7-tetrahydro-1h-purin-8-yl)methyl]amino}benzoate" , "DTXSID60290243"  , "6743-01-7"   , "C17H19N5O4"   ,
    "solvent naptha"                                                                                                    , "Carboxymethyl cellulose"                                                                      , "DTXSID7040441"   , "9000-11-7"   , NA_character_  ,
    "petroleum crude oil"                                                                                               , "Ammonium ligninsulfonate"                                                                     , "DTXSID9024514"   , "8061-53-8"   , NA_character_
  )
  dir <- withr::local_tempdir()
  db <- file.path(dir, "registry.duckdb")
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = db)
  DBI::dbWriteTable(
    con,
    "dsstox",
    data.frame(
      DTXSID = rep(cases$id, 2),
      parent_col = rep(c("CASRN", "MOLECULAR_FORMULA"), each = nrow(cases)),
      values = c(cases$registry, cases$formula)
    )
  )
  DBI::dbDisconnect(con, shutdown = TRUE)
  withr::local_options(concert.chemical_cache = FALSE, concert.cichem_path = FALSE, ComptoxR.dsstox_path = db)
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      i <- match(query, cases$registry)
      tibble::tibble(searchValue = query, dtxsid = cases$id[i], preferredName = cases$preferred[i], rank = 9L)
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    dss_connect = function(...) stop("no local data"),
    .package = "ComptoxR"
  )
  path <- file.path(dir, "reported.csv")
  readr::write_csv(cases[c("chemical", "registry")], path)
  script <- file.path(dir, "decisions.R")
  writeLines(
    c(
      sprintf("input_path <- %s", deparse(path)),
      'tag_map <- list(chemical="Name",registry="CASRN")',
      'header_row <- 1L'
    ),
    script
  )
  result <- curate_iterate(script, verbose = FALSE)
  expect_identical(result$state$resolution_state$dtxsid_registry, cases$id)
  expect_identical(result$state$resolution_state$registry, cases$registry)
  expect_setequal(result$pending$row_index, seq_len(19))
  expect_false(any(result$state$accepted_identity_state$identity_eligible))
})
