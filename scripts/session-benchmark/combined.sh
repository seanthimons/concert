#!/usr/bin/env bash
# Run the full comparison from the repository root, one R process at a time.
set -euo pipefail
umask 077
if [[ $# != 3 ]]; then
  echo "Usage: bash scripts/session-benchmark/combined.sh RELEASE_LIB CANDIDATE_LIB NEW_DIRECTORY" >&2
  exit 2
fi
release=$(realpath -e "$1")
candidate=$(realpath -e "$2")
test "$release" != "$candidate"
test -f "$release/concert/DESCRIPTION"
test ! -e "$release/concert/scripts/curation_project.R"
for helper in curation_project.R curation_snapshots.R parallel_workbook.R parallel_workbook.cpp; do
  cmp "inst/scripts/$helper" "$candidate/concert/scripts/$helper"
done
mkdir -m 700 "$3"
dest=$(realpath -e "$3")
mkdir -m 700 "$dest"/{home,cache,tmp,series}
export HOME="$dest/home" R_USER_CACHE_DIR="$dest/cache" R_USER_DATA_DIR="$dest/home/data"
export XDG_CACHE_HOME="$dest/cache" XDG_CONFIG_HOME="$dest/home/config" TMPDIR="$dest/tmp"
export OPENBLAS_NUM_THREADS=1 OMP_NUM_THREADS=1 MKL_NUM_THREADS=1 LC_ALL=C.UTF-8 TZ=UTC
export R_PROFILE_USER=/dev/null R_ENVIRON_USER=/dev/null RENV_CONFIG_AUTOLOADER_ENABLED=false
unset ctx_api_key CTX_API_KEY R_GC_MEM_GROW R_VSIZE R_NSIZE PYTHONOPTIMIZE
deps="${R_LIBS:-}"
for lib in "$release" "$candidate"; do
  R_LIBS="$lib${deps:+:$deps}" Rscript --vanilla -e '
    stopifnot(identical(normalizePath(find.package("concert")), file.path(commandArgs(TRUE)[1], "concert")),
      utils::packageVersion("concert") == "0.7.6")
  ' "$lib"
done

for trial in 1 2 3; do
  case $trial in
    1) order=(project control indexed release ordinary) ;;
    2) order=(release ordinary project control indexed) ;;
    3) order=(indexed release ordinary project control) ;;
  esac
  for size in 100000 1000000; do
    for mode in shiny headless; do
      for variant in "${order[@]}"; do
        lib="$candidate"
        if [[ $variant == release ]]; then lib="$release"; fi
        echo "$(date -u +%FT%TZ) $mode $size $variant $trial"
        R_LIBS="$lib${deps:+:$deps}" python3 -B scripts/session-benchmark/combined.py "$dest/series" "$mode" "$size" "$variant" "$trial"
      done
    done
  done
done
R_LIBS="$candidate${deps:+:$deps}" Rscript --vanilla scripts/session-benchmark/summary.R "$dest/series" "$dest/report" --combined
