ambiguity_example <- function(dir, names, remote, local, iterate = FALSE, enabled = TRUE) {
  input <- file.path(dir, "input.csv")
  readr::write_csv(tibble::tibble(chemical = names, row = seq_along(names)), input)
  withr::local_options(
    concert.name_ambiguity = if (enabled) "shadow" else FALSE,
    concert.chemical_cache = FALSE,
    concert.cichem_path = if (is.null(local)) FALSE else input
  )
  local_mocked_bindings(
    cipher_lookup = function(query, path) {
      data <- local[local$query %in% query, ]
      tibble::tibble(
        query = data$query,
        cichem_id = if (nrow(data)) paste0("CICHEM", data$id) else character(),
        matched_by = "synonym",
        preferred_name = data$label,
        dtxsids = as.list(data$id)
      )
    }
  )
  local_mocked_bindings(
    ct_chemical_search_equal_bulk = function(query) {
      i <- match(query, remote$query)
      tibble::tibble(
        searchValue = query,
        dtxsid = remote$id[i],
        preferredName = remote$label[i],
        searchName = remote$type[i],
        rank = 9L
      )
    },
    chemi_resolver_lookup_bulk = function(ids, ...) lapply(ids, function(id) list(query = id, result = "NOT_RESOLVED")),
    ct_chemical_detail_search_by_dtxsid_bulk = function(...) tibble::tibble(),
    .package = "ComptoxR"
  )
  if (!iterate) {
    return(curate_headless(
      input,
      tag_map = list(chemical = "Name"),
      header_row = 1L,
      write_files = FALSE,
      verbose = FALSE
    ))
  }
  decisions <- file.path(dir, "decisions.R")
  writeLines(
    c(sprintf("input_path <- %s", deparse(input)), 'tag_map <- list(chemical = "Name")', "header_row <- 1L"),
    decisions
  )
  curate_iterate(decisions, verbose = FALSE)
}

test_that("an exact fallback preserves every distinct local candidate only in the opted-in audit", {
  dir <- withr::local_tempdir()
  local <- tibble::tibble(query = "Distillates", id = c("DTXSID1", "DTXSID2"), label = c("Resin", "Oil"))
  run <- function(enabled) {
    ambiguity_example(
      dir,
      rep("Distillates", 2),
      dplyr::mutate(local[1, ], type = "Synonym"),
      local,
      iterate = TRUE,
      enabled = enabled
    )
  }
  live <- run(FALSE)
  expect_null(live$state$name_ambiguity)
  expect_false(file.exists(file.path(dir, "name_ambiguity.csv")))
  shadow <- run(TRUE)
  expect_identical(shadow$state$resolution_state, live$state$resolution_state)
  expect_identical(shadow$pending, live$pending)
  audit <- shadow$state$name_ambiguity
  expect_identical(audit$local_ids, rep("DTXSID1; DTXSID2", 2))
  expect_identical(audit$local_labels, rep("Resin; Oil", 2))
  expect_true(all(is.na(audit$accepted_dtxsid)))
  expect_equal(nrow(shadow$pending), 2)
  expect_true(file.exists(file.path(dir, "name_ambiguity.csv")))
})

test_that("approved matches, synonym strengths, missing local candidates and identifier hits remain distinct", {
  remote <- tibble::tibble(
    query = c("Sodium chloride", "Acid Violet", "Toluol", "Ammonium salt", "CINNAMALDEHYDE"),
    id = c("DTXSID1", "DTXSID1", "DTXSID1", "DTXSID3", "DTXSID3"),
    label = c("Sodium chloride", "Dye", "Toluene", "Ammonium cation", "Derivative"),
    type = c("Approved Name", "Expert Validated Synonym", "Synonym", "Synonym", "InChIKey Skeleton")
  )
  local <- dplyr::bind_rows(dplyr::mutate(remote, id = "DTXSID1"), dplyr::mutate(remote, id = "DTXSID2"))
  out <- ambiguity_example(withr::local_tempdir(), remote$query, remote, local)$name_ambiguity
  expect_identical(
    out$evidence,
    c("approved_name", "validated_alias", "alias", "outside_local_set", "identifier_mismatch")
  )
  expect_identical(out$action, c("retain", "review_alias", "review_alias", "pending", "would_hold"))
  expect_identical(out$in_local, c(TRUE, TRUE, TRUE, FALSE, FALSE))
})

test_that("an original qualified name precedes a different stripped hit and a miss permits fallback", {
  source <- c("Distillates (petroleum, hydrotreated light)", "Distillates (petroleum)", "Distillates (impurity)")
  remote <- tibble::tibble(query = "Distillates", id = "DTXSID1", label = "Resin", type = "Synonym")
  local <- tibble::tibble(
    query = c(source[1], "Distillates"),
    id = c("DTXSID2", "DTXSID1"),
    label = c("Light distillates", "Resin")
  )
  run <- function(local) ambiguity_example(withr::local_tempdir(), source, remote, local)$name_ambiguity
  out <- run(local)
  expect_true(is.na(out$original_query[3]))
  out <- out[1:2, ]
  expect_identical(out$original_query, source[1:2])
  expect_identical(out$original_status, c("hit", "miss"))
  expect_identical(out$shadow_query, c(source[1], "Distillates"))
  expect_identical(out$shadow_ids, c("DTXSID2", "DTXSID1"))
  expect_true(all(is.na(out$accepted_dtxsid)))
  missing <- run(NULL)
  expect_identical(missing$original_status[1:2], rep("unavailable", 2))
  expect_true(all(is.na(missing$shadow_query)))
})

test_that("broad aliases cannot silently narrow a class or overrule a qualified query", {
  names <- c(
    "Distillates (petroleum, hydrotreated light)",
    "Sulfonates",
    "Polyacrylates",
    "Ethoxylated alcohols",
    "Ammonium salt"
  )
  remote <- tibble::tibble(
    query = c("Distillates", names[-1]),
    id = paste0("DTXSID", 1:5),
    label = c(
      "Petroleum resin",
      "Linear alkylbenzenesulfonate",
      "Acrylic polymers",
      "Alcohols, ethoxylated",
      "Ammonium cation"
    ),
    type = "Synonym"
  )
  local <- dplyr::bind_rows(
    remote,
    tibble::tibble(query = "Distillates (petroleum), hydrotreated light", id = "DTXSID6", label = "Light oil")
  )
  audit <- ambiguity_example(withr::local_tempdir(), names, remote, local)$name_ambiguity
  expect_identical(audit$shadow_ids[1], "DTXSID6")
  expect_identical(audit$scope, c("narrower", "narrower", "class_match", "class_match", "narrower"))
  expect_identical(audit$action, c("pending", "pending", "retain_class", "retain_class", "pending"))
})

test_that("an unavailable local check differs from a confirmed absence and a non-ambiguous query", {
  remote <- tibble::tibble(
    query = c("Toluol", "Water"),
    id = c("DTXSID1", "DTXSID2"),
    label = c("Toluene", "Water"),
    type = c("Synonym", "Approved Name")
  )
  run <- function(local) ambiguity_example(withr::local_tempdir(), remote$query, remote, local)$name_ambiguity
  disabled <- run(NULL)
  expect_identical(disabled$local_status, c("unavailable", "unavailable"))
  expect_identical(disabled$action, rep("check_local", 2))
  expect_equal(nrow(run(remote)), 0)
})
