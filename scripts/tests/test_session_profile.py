"""Run on Linux with python3 scripts/tests/test_session_profile.py."""
from pathlib import Path
import os
import runpy
import tempfile
import unittest
import zipfile

script = Path(__file__).resolve().parents[1] / "session-benchmark" / "profile.py"
profile = runpy.run_path(str(script))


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


if __name__ == "__main__":
    unittest.main()
