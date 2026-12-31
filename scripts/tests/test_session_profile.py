"""Run on Linux with python3 scripts/tests/test_session_profile.py."""
from pathlib import Path
import os
import runpy
import tempfile
import unittest
from unittest.mock import patch
import zipfile

script = Path(__file__).resolve().parents[1] / "session-benchmark" / "profile.py"
profile = runpy.run_path(str(script))
combined = runpy.run_path(str(script.with_name("combined.py")))


class Profile(unittest.TestCase):
    def setUp(self):
        root = tempfile.TemporaryDirectory()
        self.addCleanup(root.cleanup)
        self.root = Path(root.name)

    def test_counts_unlinked_temporary_files_and_wal_once(self):
        baseline = profile["footprint"](self.root, os.getpid())[0]
        wal = self.root / "lookup.sqlite-wal"
        wal.write_bytes(b"w" * 8192)
        os.link(wal, self.root / "alias")
        with tempfile.NamedTemporaryFile(dir=self.root, delete=False) as opened:
            opened.write(b"a" * 8192)
            opened.flush()
            size = wal.stat().st_blocks + os.fstat(opened.fileno()).st_blocks
            os.unlink(opened.name)
            total, wal_bytes = profile["footprint"](self.root, os.getpid())
            self.assertAlmostEqual(total - baseline, 512 * size / 1024**2)
            self.assertEqual(wal_bytes, 8192)

    def test_check_exported_rows_and_zip_integrity(self):
        book = self.root / "session.xlsx"
        with zipfile.ZipFile(book, "w") as z:
            z.writestr("xl/worksheets/sheet1.xml", '<dimension ref="A1:E100001"/>')
        check = profile["verify_workbook"]
        check(book, 100000)
        with self.assertRaisesRegex(ValueError, "row count"):
            check(book, 100001)
        book.write_bytes(book.read_bytes().replace(b"E100001", b"E100002"))
        with self.assertRaises(zipfile.BadZipFile):
            check(book, 100001)

    def test_workbook_parts_exclude_clocks_but_detect_changed_session_state(self):
        def book(time, identity):
            path = self.root / "example.xlsx"
            with zipfile.ZipFile(path, "w") as z:
                z.writestr("docProps/core.xml", time.replace(" UTC", "Z").replace(" ", "T"))
                z.writestr("xl/worksheets/sheet9.xml", f"<t>{time}</t>")
                z.writestr("xl/worksheets/sheet10.xml", f"<t>{identity}</t>")
            return combined["workbook_parts"](path)

        a = book("2026-12-01 19:20:21 UTC", "source decision")
        b = book("2026-12-04 12:20:21 UTC", "source decision")
        self.assertEqual(a, b)
        self.assertNotEqual(a, book("2026-12-01 19:20:21 UTC", "other decision"))

    def test_storage_includes_duckdb_journals_and_preserves_existing_results(self):
        journal = self.root / "stopped.duckdb.wal"
        journal.write_bytes(b"journal")
        self.assertEqual(profile["footprint"](self.root, os.getpid())[1], len(b"journal"))
        checkpoint = self.root / "iteration.rds"
        checkpoint.write_bytes(b"checkpoint")
        receipt = self.root / "resources-publish-1.csv"
        receipt.write_bytes(b"prior measurement")
        for stage in ("prepare", "publish"):
            with self.assertRaises(FileExistsError):
                profile["retention"](self.root, stage, 40, 1, 9100)
        self.assertEqual(checkpoint.read_bytes(), b"checkpoint")
        self.assertEqual(receipt.read_bytes(), b"prior measurement")
        self.assertEqual(journal.read_bytes(), b"journal")

    def test_reject_mislabeled_or_incomplete_storage_trials_before_running_r(self):
        root = self.root / "fixture"
        root.mkdir()
        (root / "iteration.rds").write_bytes(b"checkpoint")
        receipt = self.root / "fixture-prepare.csv"
        receipt.write_text("rows,stage,trial,exit,reason\n40,prepare,1,0,\n")
        publish = root / "resources-publish-2.csv"
        publish.write_text("rows,stage,trial,exit,reason\n40,publish,2,-9,disk guard\n")
        with patch("subprocess.Popen", side_effect=AssertionError("Started an invalid trial")):
            for stage, rows, trial in (("publish", 400, 1), ("restore", 40, 2)):
                with self.assertRaisesRegex(ValueError, "successful"):
                    profile["retention"](root, stage, rows, trial, 9100)
        self.assertFalse((root / "resources-restore-2.csv").exists())
        self.assertIn("disk guard", publish.read_text())


if __name__ == "__main__":
    unittest.main()
