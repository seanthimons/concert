"""Profile Linux sessions or snapshot operations with private scratch space."""
import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import time
import zipfile


MIB = 1024**2


def footprint(root, pid):
    """Count allocated blocks once, including libxlsxwriter's unlinked files."""
    sizes = {}
    wal_bytes = 0
    for base, _, files in os.walk(root):
        for name in files:
            try:
                stat = (Path(base) / name).stat()
                sizes[stat.st_dev, stat.st_ino] = stat.st_blocks * 512
                if name.endswith((".sqlite-wal", ".wal")):
                    wal_bytes += stat.st_size
            except (FileNotFoundError, PermissionError):
                continue
    try:
        for fd in Path(f"/proc/{pid}/fd").iterdir():
            try:
                if os.readlink(fd).endswith(" (deleted)"):
                    stat = fd.stat()
                    sizes[stat.st_dev, stat.st_ino] = stat.st_blocks * 512
            except (FileNotFoundError, PermissionError):
                continue
    except (FileNotFoundError, PermissionError):
        pass
    return sum(sizes.values()) / MIB, wal_bytes


def verify_workbook(path, rows):
    """Stream from disk after timing so a partial export cannot count as success."""
    with zipfile.ZipFile(path) as book:
        corrupt = book.testzip()
        if corrupt:
            raise zipfile.BadZipFile(corrupt)
        with book.open("xl/worksheets/sheet1.xml") as sheet:
            dimension = re.search(rb'<dimension ref="A1:[A-Z]+(\d+)"', sheet.read(2048))
        if not dimension or int(dimension[1]) != rows + 1:
            raise ValueError("Unexpected raw worksheet row count")


def memory(path, key):
    for line in Path(path).read_text().splitlines():
        if line.startswith(key + ":"):
            return int(line.split()[1]) / 1024
    return 0


def observe(command, root, tmpdir, limit, log=None):
    env = dict(os.environ, TMPDIR=str(tmpdir), OMP_NUM_THREADS="1", OPENBLAS_NUM_THREADS="1")
    for key in ("ctx_api_key", "CTX_API_KEY"):
        env.pop(key, None)
    points = []
    scratch = 0
    failure = ""
    with subprocess.Popen(command, stdout=log, stderr=log, env=env) as child:
        while child.poll() is None:
            try:
                rss = memory(f"/proc/{child.pid}/status", "VmRSS")
            except (FileNotFoundError, PermissionError):
                break
            disk, wal = footprint(root, child.pid)
            points.append((time.time(), rss, disk, wal))
            if tmpdir != root:
                scratch = max(scratch, footprint(tmpdir, child.pid)[0])
            if rss > limit or memory("/proc/meminfo", "MemAvailable") < 2048:
                failure = "memory guard"
            if shutil.disk_usage(tmpdir).free < 4 * 1024**3:
                failure = "disk guard"
            if failure:
                child.kill()
                break
            time.sleep(0.1)
    if not points:
        raise SystemExit(f"No resource samples. Child exit code {child.returncode}")
    return child.returncode, points, failure, scratch


def profile(root, mode, rows, phase, limit, cache="rds", variant=None):
    if phase not in ("cold", "warm", "append"):
        raise ValueError(f"Unknown session phase {phase!r}")
    timings = root / (phase + ".tsv")
    command = ["Rscript", "--vanilla", "scripts/session-benchmark/run.R", str(root), mode, str(rows), phase, cache]
    if variant is not None:
        command.append(variant)
    with (root / (phase + ".log")).open("x") as log:
        code, points, failure, _ = observe(command, root, root, limit, log)
    end = time.time()
    with (root / (phase + ".samples")).open("x") as out:
        csv.writer(out).writerows(points)
    with (root / (phase + ".csv")).open("x") as out:
        writer = csv.writer(out)
        writer.writerow(["mode", "rows", "phase", "stage", "elapsed", "cpu", "rss_mib", "disk_mib", "wal_bytes", "status"])
        lines = timings.read_text().splitlines() if timings.exists() else []
        for start, finish in zip(lines[::2], lines[1::2] + [""]):
            stage, _, t0, c0, r0 = start.split("\t")
            if finish:
                _, _, t1, c1, r1 = finish.split("\t")
                cpu = round(float(c1) - float(c0), 3)
            else:
                t1, cpu, r1 = end, "", r0
            samples = [p for p in points if float(t0) <= p[0] <= float(t1)]
            rss = max([float(r0), float(r1)] + [p[1] for p in samples])
            if not samples:
                samples = [min(points, key=lambda p: abs(p[0] - float(t1)))]
            peak = [round(rss, 2), round(max(p[2] for p in samples), 2), max(p[3] for p in samples)]
            record = [mode, rows, phase, stage, round(float(t1) - float(t0), 3), cpu, *peak,
                      "ok" if finish else (failure or "error")]
            writer.writerow(record)
            print(*record, flush=True)
    if code or failure:
        raise SystemExit(f"{failure or 'R failed'} during {phase}. See {root}/{phase}.log")
    workbook = root / "session.xlsx"
    verify_workbook(workbook, rows + (100 if phase == "append" else 0))
    parquet = root / "session_toxval.parquet"
    with parquet.open("rb") as stream:
        fingerprint = hashlib.file_digest(stream, "sha256").hexdigest()
    # Only a clean R exit and a checked export constitute a completed phase.
    receipt = {"xlsx_bytes": workbook.stat().st_size, "parquet_bytes": parquet.stat().st_size,
               "parquet_sha256": fingerprint}
    with (root / (phase + ".verified.json")).open("x") as out:
        json.dump(receipt, out)


def retention(root, stage, rows, trial, limit):
    """Use one child per invocation so Linux reports the peak for this operation."""
    import resource

    prepared = root.parent / f"{root.name}-prepare.csv"
    receipt = prepared if stage == "prepare" else root / f"resources-{stage}-{trial}.csv"
    if receipt.exists() or (stage == "prepare" and root.exists()):
        raise FileExistsError(receipt if receipt.exists() else root)
    if stage != "prepare":
        (root / "iteration.rds").stat()
        previous = "prepare" if stage == "publish" else "publish"
        source = prepared if previous == "prepare" else root / f"resources-publish-{trial}.csv"
        with source.open(newline="") as saved:
            records = list(csv.DictReader(saved))
        expected = dict(stage=previous, rows=str(rows), exit="0", reason="")
        if previous == "publish":
            expected["trial"] = str(trial)
        if len(records) != 1 or any(records[0].get(key) != val for key, val in expected.items()):
            raise ValueError(f"Expected a successful {previous} for {rows} rows in {source}")
    command = ["Rscript", "--vanilla", "scripts/session-benchmark/retention.R",
               str(root), str(rows), stage, str(trial)]
    initial = footprint(root, os.getpid())[0]
    with receipt.open("x", newline="") as out, tempfile.TemporaryDirectory(dir=receipt.parent) as tmp:
        start = time.monotonic()
        code, points, reason, scratch = observe(command, root, Path(tmp), limit)
        usage = resource.getrusage(resource.RUSAGE_CHILDREN)
        record = dict(rows=rows, stage=stage, trial=trial, wall_s=round(time.monotonic() - start, 3),
                      cpu_s=round(usage.ru_utime + usage.ru_stime, 3), rss_mib=round(usage.ru_maxrss / 1024, 2),
                      delta_mib=round(max(p[2] for p in points) - initial, 2), scratch_mib=round(scratch, 2),
                      wal_mib=round(max(p[3] for p in points) / MIB, 2), exit=code, reason=reason)
        writer = csv.DictWriter(out, fieldnames=list(record))
        writer.writeheader()
        writer.writerow(record)
    if code or reason:
        raise SystemExit(f"{reason or 'R failed'} during {stage}. See {receipt}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("work", type=Path)
    parser.add_argument("mode", choices=["shiny", "headless", "prepare", "publish", "restore"])
    parser.add_argument("rows", type=int)
    parser.add_argument("phases", nargs="*")
    parser.add_argument("--trial", type=int)
    parser.add_argument("--cache", choices=["rds", "sqlite"], default="rds")
    parser.add_argument("--rss-mib", type=int)
    args = parser.parse_args()
    if args.rows < 1 or (args.rss_mib is not None and args.rss_mib < 1):
        parser.error("The row count and RSS limit must be positive")
    root = args.work.resolve()
    os.umask(0o077)
    if args.mode in ("prepare", "publish", "restore"):
        if args.phases or args.cache != "rds" or (args.trial is not None and args.trial < 1):
            parser.error("Use a positive trial number without session phases or a cache override")
        retention(root, args.mode, args.rows, args.trial or 1, args.rss_mib or 9100)
        return
    if args.trial is not None:
        parser.error("Use a fresh directory for each session trial")
    root.mkdir(parents=True, mode=0o700)
    for phase in args.phases or ("cold", "warm", "append"):
        profile(root, args.mode, args.rows, phase, args.rss_mib or 8704, args.cache)


if __name__ == "__main__":
    main()
