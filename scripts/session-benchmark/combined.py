"""Run one installed session configuration and check every completed export."""
import argparse
import csv
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import time
import zipfile

HERE = Path(__file__).resolve().parent
REFERENCE = HERE.parents[1] / "docs/benchmarks"
spec = importlib.util.spec_from_file_location("session_profile", HERE / "profile.py")
profiler = importlib.util.module_from_spec(spec)
spec.loader.exec_module(profiler)
PHASES = ("cold", "warm", "append")
VARIANTS = ("ordinary", "control", "project", "indexed", "release")


def reference_rows(file, **match):
    with (REFERENCE / file).open() as stream:
        return [r for r in csv.DictReader(stream) if all(r[k] == str(v) for k, v in match.items())]


def workbook_parts(path):
    """Hash the XML itself, except the two clock fields. Do not compare ZIP metadata."""
    stamps = {
        "docProps/core.xml": rb"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ",
        "xl/worksheets/sheet9.xml": rb"\d{4}-\d\d-\d\d \d\d:\d\d:\d\d UTC",
    }
    result = {}
    with zipfile.ZipFile(path) as book:
        for part in book.infolist():
            if part.filename in result:
                raise ValueError("Duplicate workbook entry")
            digest = hashlib.sha256()
            with book.open(part) as stream:
                if part.filename in stamps:
                    # These two small parts can be read in full to avoid splitting a stamp.
                    if part.file_size > 2**20:
                        raise ValueError("Unexpected metadata size")
                    digest.update(re.sub(stamps[part.filename], b"TS", stream.read()))
                else:
                    while block := stream.read(2**20):
                        digest.update(block)
            result[part.filename] = digest.hexdigest()
    return result


def verify(work, mode, rows, phase, variant):
    key = dict(mode=mode, rows=rows, phase=phase)
    ref, = reference_rows("session-175/checks.csv", **key)
    data = json.loads((work / f"{phase}.json").read_text())
    output = json.loads((work / f"{phase}.verified.json").read_text())
    n = rows + (100 if phase == "append" else 0)
    expected = {k: ref[k] for k in ("identity", "audit", "toxval")}
    expected.update(rows=n, first_key="00000001", conflicts=n // 20,
                    lookups=dict(cold=3950, warm=0, append=395)[phase])
    if mode == "shiny":
        expected.update(page=25, groups=1000 + n - rows)
    if variant != "release":
        expected.update(streamed=variant != "ordinary")
    if variant in ("project", "indexed"):
        expected.update(revision=2 if phase == "append" else 1)
    bad = [k for k, v in expected.items() if data.get(k) != v]
    if output["parquet_sha256"] != ref["exported"]:
        bad.append("Parquet")
    if bad:
        raise ValueError(f"Session mismatch in {bad}")
    if mode == "headless":
        checkpoints = (work / "checkpoints").rglob("curation_*.rds")
        actual = sorted(hashlib.sha256(item.read_bytes()).hexdigest() for item in checkpoints)
        hashes = reference_rows("session-119/checkpoint-hashes.csv", rows=rows)
        required = sorted(r["sha256"] for r in hashes if phase == "append" or r["phase"] == "cold")
        if actual != required:
            raise ValueError("Search checkpoint bytes changed")
    hashes = reference_rows("session-119/workbook-parts.csv", **key)
    expected = {r["component"]: r["sha256"] for r in hashes}
    actual = workbook_parts(work / "session.xlsx")
    if expected != actual:
        changed = [k for k in set(expected) | set(actual) if expected.get(k) != actual.get(k)]
        raise ValueError(f"Workbook mismatch in {sorted(changed)}")
    return len(actual)


def run_series(dest, mode, rows, variant, trial, cold_only=False):
    """Create an exclusive workspace. Preserve receipts, never large disposable inputs."""
    dest = dest.resolve() / f"{mode}-{rows}-{variant}-{trial}"
    dest.mkdir(mode=0o700)
    with tempfile.TemporaryDirectory(dir=dest, prefix="fixture-") as directory:
        work = Path(directory)
        for phase in PHASES[:1] if cold_only else PHASES:
            print(dest.name, phase, flush=True)
            start = time.monotonic()
            try:
                profiler.profile(work, mode, rows, phase, 8704,
                                 variant=None if variant == "release" else variant)
                elapsed = time.monotonic() - start
                parts = verify(work, mode, rows, phase, variant)
                with (work / f"{phase}.csv").open() as stream:
                    stages = list(csv.DictReader(stream))
                total = round(sum(float(s["elapsed"]) for s in stages), 3)
                project = work / "project/state.sqlite"
                lookup = work / "chemical_cache.sqlite"
                if project.exists() != (variant in ("project", "indexed")) or lookup.exists() != (variant == "indexed"):
                    raise ValueError("Unexpected database layout")
                if lookup.exists() and (work / "lookup").exists():
                    raise ValueError("Two lookup stores")
                stats = dict(seconds=total, parts=parts, process_and_zip_check_s=round(elapsed, 3),
                             project_bytes=project.stat().st_size if project.exists() else 0,
                             lookup_bytes=lookup.stat().st_size if lookup.exists() else
                             sum(p.stat().st_size for p in (work / "lookup").rglob("*.rds")))
                with (dest / f"{phase}.checked.json").open("x") as stream:
                    json.dump(stats, stream)
                print(stats, flush=True)
            finally:
                for item in work.glob(phase + ".*"):
                    if item.is_file():
                        shutil.copyfile(item, dest / item.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dest", type=Path)
    parser.add_argument("mode", choices=("shiny", "headless"))
    parser.add_argument("rows", type=int, choices=(100000, 1000000))
    parser.add_argument("variant", choices=VARIANTS)
    parser.add_argument("trial", type=int)
    parser.add_argument("--cold-only", action="store_true")
    args = parser.parse_args()
    os.umask(0o077)
    run_series(args.dest, args.mode, args.rows, args.variant, args.trial, args.cold_only)
