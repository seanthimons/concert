"""Archive verified CONCERT benchmarks. Run without --apply to preview."""
import argparse
import csv
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import tempfile


PAYLOAD = re.compile(r"iteration\.rds|(?:shared/)?chemicals-v1/(?:chemi-transforms-v1/)?[A-Za-z0-9_-]+\.rds")
MANIFEST = "benchmark-archive.json"


def protected(root, run):
    for folder in [run, *run.parents]:
        if folder.is_symlink() or any((folder / name).exists() for name in (".pin", ".running")):
            return True
        if folder == root:
            break
    return any(run.rglob("*.lock"))


def eligible(root, run):
    if (run / MANIFEST).exists() or protected(root, run):
        return False
    try:
        with (run / "metrics.csv").open() as f:
            metrics, = csv.DictReader(f)
        versions = json.loads((run / "review/run_lock.json").read_text())["versions"]
        result = run / "iteration.rds"
        return bool(versions and metrics["recovery"] == "0" and result.is_file()
                    and not result.is_symlink() and result.stat().st_nlink == 1)
    except (OSError, ValueError, KeyError, TypeError):
        return False


def plan(root, markers):
    groups = {}
    for run, meta in markers.items():
        if eligible(root, run):
            groups.setdefault(meta["dataset"], []).append((meta["completed"], run))
    for group in groups.values():
        for _, run in sorted(group)[:-2]:
            paths = [run / "iteration.rds"]
            for prefix in ("chemicals-v1", "shared/chemicals-v1"):
                cache = run / prefix
                paths.extend(p for p in cache.rglob("*.rds") if PAYLOAD.fullmatch(p.relative_to(run).as_posix()))
            if all(p.resolve() == p and p.is_file() and p.stat().st_nlink == 1 for p in paths):
                yield run, paths


def transfer(src, dest=None):
    digest = hashlib.sha256()
    while chunk := src.read(1024 * 1024):
        digest.update(chunk)
        if dest is not None:
            dest.write(chunk)
    return digest.hexdigest()


def unpack(pool, key, dest=None):
    if not re.fullmatch("[a-f0-9]{64}", key):
        raise ValueError("Invalid object name")
    blob = pool / (key + ".gz")
    if blob.is_symlink():
        raise ValueError("Symlink in archive")
    with gzip.open(blob, "rb") as src:
        if transfer(src, dest) != key:
            raise ValueError("Archive checksum mismatch")


def archive(root, run, paths):
    pool = root / ".benchmark-archive"
    if pool.is_symlink():
        raise ValueError("Symlink in archive path")
    pool.mkdir(exist_ok=True)
    before = {p: p.stat() for p in paths}
    files = {}
    for path in paths:
        with path.open("rb") as src:
            key = transfer(src)
            blob = pool / (key + ".gz")
            if not blob.exists():
                src.seek(0)
                with tempfile.NamedTemporaryFile(dir=pool) as temp:
                    with gzip.GzipFile(filename="", fileobj=temp, mode="wb", compresslevel=1) as gz:
                        transfer(src, gz)
                    temp.flush()
                    os.fsync(temp.fileno())
                    os.link(temp.name, blob)
        # Check even existing objects by decoding every byte before removal.
        unpack(pool, key)
        files[path.relative_to(run).as_posix()] = key
    if not eligible(root, run) or any(
        p.resolve() != p or p.stat().st_ctime_ns != st.st_ctime_ns or p.stat() != st
        for p, st in before.items()
    ):
        raise ValueError("Run changed during archiving")
    manifest = run / MANIFEST
    with manifest.open("x") as f:
        json.dump(files, f, indent=2)
        f.flush()
        os.fsync(f.fileno())
    if json.loads(manifest.read_text()) != files:
        raise ValueError("Manifest verification failed")
    # Persist both directory entries before making the archive the sole copy.
    if os.name == "posix":
        for directory in (pool, run):
            fd = os.open(directory, os.O_RDONLY)
            try:
                os.fsync(fd)
            finally:
                os.close(fd)
    for path in paths:
        path.unlink()


def restore(root, relative, destination):
    run = root / relative
    if root not in run.resolve().parents or run.resolve() != run or destination.exists():
        raise ValueError("Choose a run inside the root and a new destination")
    files = json.loads((run / MANIFEST).read_text())
    pool = root / ".benchmark-archive"
    if pool.is_symlink() or "iteration.rds" not in files:
        raise ValueError("Invalid archive")
    with tempfile.TemporaryDirectory(dir=destination.parent) as temp:
        for name, key in files.items():
            if not PAYLOAD.fullmatch(name):
                raise ValueError("Invalid payload path")
            target = Path(temp) / name
            target.parent.mkdir(parents=True, exist_ok=True)
            with target.open("xb") as f:
                unpack(pool, key, f)
        Path(temp).rename(destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--apply", action="store_true")
    mode.add_argument("--restore", nargs=2, metavar=("RUN", "NEW_DIRECTORY"))
    args = parser.parse_args()
    root = args.root.resolve(strict=True)
    if args.restore:
        restore(root, args.restore[0], Path(args.restore[1]))
        return
    markers = {p.parent: json.loads(p.read_text()) for p in root.rglob("benchmark.json") if not p.is_symlink()}
    for run, paths in plan(root, markers):
        print(run.relative_to(root), len(paths), "files,", sum(p.stat().st_size for p in paths), "bytes")
        if args.apply:
            archive(root, run, paths)


if __name__ == "__main__":
    os.umask(0o077)
    main()
