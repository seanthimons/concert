"""Run with python3 scripts/tests/test_benchmark_archive.py."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "benchmark_archive.py"


class Archive(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name)
        for dataset in ("A", "B"):
            for stamp in range(4):
                run = self.root / f"{dataset}{stamp}"
                (run / "review").mkdir(parents=True)
                (run / "review/run_lock.json").write_text('{"versions":{"concert":"1"}}')
                (run / "metrics.csv").write_text("recovery\n0\n")
                data = {"dataset": dataset, "completed": stamp}
                (run / "benchmark.json").write_text(json.dumps(data))
                (run / "iteration.rds").write_bytes(b"abcd" * 5000)
                (run / "shared/chemicals-v1").mkdir(parents=True)
                (run / "shared/chemicals-v1/one.rds").write_bytes(b"private")
                (run / "report.rds").write_bytes(b"report")
        (self.root / "A1/.pin").touch()
        (self.root / "B0/.running").touch()
        (self.root / "B1/metrics.csv").write_text("recovery\n12\n")

    def cli(self, *args, ok=True):
        call = subprocess.run([sys.executable, SCRIPT, self.root, *args],
                              capture_output=True, text=True)
        self.assertEqual(call.returncode == 0, ok, call.stderr)
        return call.stdout

    def test_retention_roundtrip(self):
        self.assertIn("A0", self.cli())
        self.assertFalse((self.root / ".benchmark-archive").exists())
        (self.root / "A1/.pin").unlink()
        self.cli("--apply")
        for run in self.root.glob("[AB]?"):
            self.assertEqual((run / "iteration.rds").exists(), run.name not in ("A0", "A1"))
            self.assertEqual((run / "report.rds").read_bytes(), b"report")
        blobs = list((self.root / ".benchmark-archive").glob("*.gz"))
        self.assertEqual(len(blobs), 2)
        self.assertLess(sum(b.stat().st_size for b in blobs), 20000)
        dest = self.root / "restored"
        self.cli("--restore", "A0", dest)
        self.assertEqual((dest / "iteration.rds").read_bytes(), b"abcd" * 5000)
        self.assertEqual((dest / "shared/chemicals-v1/one.rds").read_bytes(), b"private")
        self.cli("--restore", "A0", dest, ok=False)
        self.cli("--apply")

    def test_recheck_blobs_and_protect_incomplete_runs(self):
        self.cli("--apply")
        (self.root / "A1/.pin").unlink()
        for blob in (self.root / ".benchmark-archive").glob("*.gz"):
            blob.write_bytes(b"corrupt")
        self.cli("--apply", ok=False)
        self.assertTrue((self.root / "A1/iteration.rds").exists())
        self.cli("--restore", "A0", self.root / "bad", ok=False)
        self.assertFalse((self.root / "bad").exists())

    def test_missing_lock_symlink_and_traversal(self):
        (self.root / "A0/review/run_lock.json").unlink()
        (self.root / "A1/.pin").unlink()
        (self.root / "A1/iteration.rds").unlink()
        (self.root / "A1/iteration.rds").symlink_to(self.root / "B1/iteration.rds")
        self.cli("--apply")
        self.assertFalse((self.root / ".benchmark-archive").exists())
        self.cli("--restore", "../outside", self.root / "bad", ok=False)


if __name__ == "__main__":
    unittest.main()
