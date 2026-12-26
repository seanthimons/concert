generic_description <- function(x) {
  x <- tolower(trimws(x))
  x %in%
    c("fragrance", "perfume", "parfum", "surfactant", "pigment", "proprietary", "flavor", "colourant", "colorant") |
    grepl("^(pigment (red|green|blue|yellow|orange|violet|white|black|brown)|trade secret fragrance)$", x)
}

# Keep automated evidence intact so a reviewer can still pick the proposed substance.
assess_identity_quality <- function(df, tags) {
  n <- nrow(df)
  selected <- df$consensus_dtxsid
  risk <- rep(NA_character_, n)
  corroborated <- rep(FALSE, n)
  for (col in names(tags)[unlist(tags) == "CASRN"]) {
    id <- identity_col(df, paste0("dtxsid_", col))
    corroborated <- corroborated | (!is.na(selected) & !is.na(id) & selected == id)
  }
  # Require a whole preferred label and an independent CAS field. A
  # conjunction alone cannot distinguish a registered mixture from a list.
  name_cols <- names(tags)[unlist(tags) == "Name"]
  df$split_suppression_reason <- rep(NA_character_, n)
  multi <- is_multi_analyte_review_row(df)
  for (col in name_cols) {
    value <- trimws(as.character(df[[col]]))
    preferred <- identity_col(df, paste0("preferredName_", col))
    id <- identity_col(df, paste0("dtxsid_", col))
    if (any(multi) && length(name_cols) == 1L) {
      registered <- grepl(
        "^(terpenes and terpenoids,|siloxanes and silicones,|ceramic materials and wares,)|, (polymer with |reaction products with |branched,? (cyclic )?and linear$)",
        value,
        ignore.case = TRUE
      )
      keep <- multi &
        registered &
        corroborated &
        df$consensus_status %in% "agree" &
        !is.na(id) &
        id == selected &
        !is.na(preferred) &
        tolower(value) == tolower(trimws(preferred)) &
        !identity_col(df, "multi_cas", FALSE) %in% TRUE
      df$split_suppression_reason[which(keep)] <- "registered_name_and_cas"
    }
    hit <- !corroborated & !is.na(selected) & !is.na(id) & selected == id
    short <- grepl("^[A-Z]{2,5}$", value) & (is.na(preferred) | tolower(value) != tolower(preferred))
    risk[hit & short & is.na(risk)] <- "ambiguous_abbreviation"
    risk[hit & generic_description(value)] <- "generic_description"
  }
  df$verification_reason <- risk
  df$verification_status <- ifelse(!is.na(risk), "insufficient_evidence", NA_character_)
  df
}

quality_review_rows <- function(df) {
  held <- identity_col(df, "verification_status") %in% "insufficient_evidence"
  held & !identity_col(df, "consensus_status") %in% "manual" & !identity_decision_current_rows(df)
}
