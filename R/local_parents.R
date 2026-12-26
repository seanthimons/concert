# Match a standardized form to the parent's ORIGINAL structure. Matching
# standardized forms on both sides would also return sibling salts.
cichem_parent_hits <- function(targets) {
  path <- cichem_path()
  if (is.null(path)) {
    return(NULL)
  }
  con <- DBI::dbConnect(duckdb::duckdb(), dbdir = path, read_only = TRUE)
  on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbGetQuery(
    con,
    "
    WITH candidates AS (
      SELECT chemical_id, smiles, primary_name
      FROM cichem_views.mv_chemical_compounds
      SEMI JOIN unnest($1::VARCHAR[]) AS t(target) ON smiles = t.target
    )
    SELECT c.smiles, c.primary_name AS parent_name,
      CASE WHEN count(DISTINCT i.value) FILTER (WHERE type_name = 'dtxsid') = 1
        THEN min(i.value) FILTER (WHERE type_name = 'dtxsid') END AS parent_dtxsid,
      CASE WHEN count(DISTINCT i.value) FILTER (WHERE type_name = 'cas_rn') = 1
        THEN min(i.value) FILTER (WHERE type_name = 'cas_rn') END AS parent_casrn
    FROM candidates c LEFT JOIN cichem_views.mv_chemical_identifiers i
      ON c.chemical_id = i.chemical_id AND i.active AND i.type_name IN ('dtxsid','cas_rn')
    GROUP BY c.smiles, c.chemical_id, c.primary_name",
    params = list(list(unname(targets)))
  )
}

# Use the properties table when present. Long-form builds can also store
# standardized structures. Accept only a unique value for each workflow.
dsstox_source_forms <- function(con, ids) {
  if (!DBI::dbExistsTable(con, "dsstox_properties")) {
    return(DBI::dbGetQuery(
      con,
      "
      WITH forms AS (
        SELECT DTXSID, parent_col, min(d.values) AS form
        FROM dsstox d SEMI JOIN unnest($1::VARCHAR[]) AS t(id) ON d.DTXSID = t.id
        WHERE parent_col IN ('SMILES', 'QSAR_READY_SMILES', 'MS_READY_SMILES')
        GROUP BY DTXSID, parent_col HAVING count(DISTINCT d.values) = 1
      )
      SELECT DTXSID AS dtxsid,
        max(form) FILTER (WHERE parent_col = 'SMILES') AS smiles,
        max(form) FILTER (WHERE parent_col = 'QSAR_READY_SMILES') AS qsarReadySmiles,
        max(form) FILTER (WHERE parent_col = 'MS_READY_SMILES') AS msReadySmiles
      FROM forms GROUP BY DTXSID
      HAVING smiles IS NOT NULL AND (qsarReadySmiles IS NOT NULL OR msReadySmiles IS NOT NULL)",
      params = list(list(unname(ids)))
    ))
  }
  DBI::dbGetQuery(
    con,
    "
    WITH properties AS (
      SELECT * FROM dsstox_properties p
      SEMI JOIN unnest($1::VARCHAR[]) AS t(id) ON t.id = p.DTXSID
      UNION ALL BY NAME
      SELECT NULL::VARCHAR AS QSAR_READY_SMILES, NULL::VARCHAR AS MS_READY_SMILES WHERE false
    )
    SELECT p.DTXSID AS dtxsid, min(d.values) AS smiles,
      CASE WHEN count(DISTINCT p.QSAR_READY_SMILES) = 1
        THEN min(p.QSAR_READY_SMILES) END AS qsarReadySmiles,
      CASE WHEN count(DISTINCT p.MS_READY_SMILES) = 1
        THEN min(p.MS_READY_SMILES) END AS msReadySmiles
    FROM properties p JOIN dsstox d ON d.DTXSID = p.DTXSID AND d.parent_col = 'SMILES'
    GROUP BY p.DTXSID
    HAVING count(DISTINCT d.values) = 1 AND (qsarReadySmiles IS NOT NULL OR msReadySmiles IS NOT NULL)",
    params = list(list(unname(ids)))
  )
}

dsstox_parent_hits <- function(con, targets) {
  DBI::dbGetQuery(
    con,
    "
    WITH candidates AS (
      SELECT DTXSID, d.values AS smiles FROM dsstox d
      SEMI JOIN unnest($1::VARCHAR[]) AS t(target) ON d.values = t.target
      WHERE parent_col = 'SMILES'
    )
    SELECT c.smiles, c.DTXSID AS parent_dtxsid,
      CASE WHEN count(DISTINCT d.values) FILTER (WHERE parent_col = 'PREFERRED_NAME') = 1
        THEN min(d.values) FILTER (WHERE parent_col = 'PREFERRED_NAME') END AS parent_name,
      CASE WHEN count(DISTINCT d.values) FILTER (WHERE parent_col = 'CASRN') = 1
        THEN min(d.values) FILTER (WHERE parent_col = 'CASRN') END AS parent_casrn
    FROM candidates c LEFT JOIN dsstox d ON c.DTXSID = d.DTXSID AND parent_col IN ('PREFERRED_NAME','CASRN')
    GROUP BY c.smiles, c.DTXSID",
    params = list(list(unname(targets)))
  )
}

# A dot can mark a mixture. Only use simple, unlabelled salts with one
# remaining fragment after removal of common counterions. Chemi handles
# stereo, isotopes, variable attachments and multi-component outputs.
simple_salt <- function(smiles) {
  parts <- strsplit(smiles, ".", fixed = TRUE)
  ions <- c("[Na+]", "[K+]", "[NH4+]", "[Cl-]", "[Br-]", "[Ca++]", "[Mg++]", "Cl", "Br")
  core <- vapply(
    parts,
    function(x) {
      retained <- x[!x %in% ions]
      if (length(retained) == 1L) retained else NA_character_
    },
    character(1)
  )
  # Coordination complexes can lose a bound metal during standardization.
  # Restrict bracketed atoms in the retained component to common organic ions.
  lengths(parts) > 1L &
    !is.na(core) &
    nzchar(core) &
    !grepl("[*@/\\\\|]|\\[(?!(?:[ONPSonps]H?[0-3]?[+-])\\])", core, perl = TRUE)
}

local_structure_parents <- function(
  todo,
  details,
  con = tryCatch(suppressMessages(ComptoxR::dss_connect()), error = function(e) NULL)
) {
  # CompTox enrichment normally provides all three structures. Run caches
  # from before this change and workflows without enrichment can lack them.
  i <- match(todo$dtxsid, details$dtxsid)
  field <- function(col) as.character(details[[col]])[i]
  source <- field("smiles")
  qsar <- todo$workflow == "qsar-ready"
  target <- ifelse(qsar, field("qsarReadySmiles"), field("msReadySmiles"))
  missing <- is.na(source) | is.na(target)
  if (any(missing) && !is.null(con)) {
    forms <- tryCatch(dsstox_source_forms(con, unique(todo$dtxsid[missing])), error = function(e) {
      message("[desalt] DSSTox properties unavailable: ", conditionMessage(e))
      NULL
    })
    if (NROW(forms)) {
      j <- match(todo$dtxsid, forms$dtxsid)
      # Never mix source and transformed structures from different releases.
      use <- which(
        missing &
          !is.na(j) &
          (is.na(source) | source == forms$smiles[j])
      )
      source[use] <- forms$smiles[j[use]]
      target[use] <- ifelse(qsar[use], forms$qsarReadySmiles[j[use]], forms$msReadySmiles[j[use]])
    }
  }
  eligible <- simple_salt(source) &
    !(as.logical(details[["isMarkush"]])[i] %in% TRUE) &
    !is.na(target) &
    nzchar(target) &
    !grepl("[.*|]", target)
  targets <- unique(target[eligible])
  if (!length(targets)) {
    return(NULL)
  }
  hits <- tryCatch(cichem_parent_hits(targets), error = function(e) {
    message("[desalt] CICHEM structure lookup failed: ", conditionMessage(e))
    NULL
  })
  # A tie in CICHEM must reach Chemi, even if DSSTox has just one of the IDs.
  gaps <- setdiff(targets, hits$smiles)
  if (length(gaps) && !is.null(con)) {
    extra <- tryCatch(dsstox_parent_hits(con, gaps), error = function(e) {
      message("[desalt] DSSTox structure lookup failed: ", conditionMessage(e))
      NULL
    })
    hits <- dplyr::bind_rows(hits, extra)
  }
  if (!NROW(hits)) {
    return(NULL)
  }
  # An absent or ambiguous CAS can hide a registered CAS or a NOCAS label.
  # Let Chemi return the complete review record in that case.
  ambiguous <- duplicated(hits$smiles) |
    duplicated(hits$smiles, fromLast = TRUE) |
    is.na(hits$parent_casrn) |
    is.na(hits$parent_name)
  j <- match(target, hits$smiles)
  keep <- which(
    eligible & !ambiguous[j] & grepl("^DTXSID[0-9]+$", hits$parent_dtxsid[j]) & hits$parent_dtxsid[j] != todo$dtxsid
  )
  if (!length(keep)) {
    return(NULL)
  }
  tibble::tibble(
    dtxsid = todo$dtxsid[keep],
    workflow = todo$workflow[keep],
    parent_dtxsid = hits$parent_dtxsid[j[keep]],
    parent_name = hits$parent_name[j[keep]],
    parent_casrn = hits$parent_casrn[j[keep]],
    parent_status = "parent"
  )
}
