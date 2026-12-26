"""check_docs.py has to accept this repository and refuse a damaged copy of it."""
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent


def check(root):
    r = subprocess.run([sys.executable, str(HERE / "check_docs.py"), str(root)], check=False, capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr


class CheckDocs(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.copy = Path(folder.name) / "copy"
        shutil.copytree(HERE.parent, self.copy, ignore=shutil.ignore_patterns(".git"))

    def refused(self, reason):
        code, out = check(self.copy)
        self.assertEqual(code, 1, out)
        self.assertIn(reason, out)

    def test_repository_passes(self):
        self.assertEqual(check(self.copy)[0], 0)

    def test_page_missing_from_main_readme(self):
        (self.copy / "orphan").mkdir()
        (self.copy / "orphan" / "README.md").write_text("# Orphan\n", encoding="utf-8")
        self.refused("orphan/ is not linked")

    def test_dead_local_link(self):
        with open(self.copy / "thermal" / "README.md", "a", encoding="utf-8") as f:
            f.write("[gone](missing.csv)\n")
        self.refused("missing.csv does not exist")

    def test_dead_local_link_next_to_the_main_readme(self):
        with open(self.copy / "DECISIONS.md", "a", encoding="utf-8") as f:
            f.write("[gone](nowhere/)\n")
        self.refused("nowhere/ does not exist")

    def test_broken_image(self):
        (self.copy / "schemas" / "overview.svg").write_text("<svg>", encoding="utf-8")
        self.refused("overview.svg")


if __name__ == "__main__":
    unittest.main()
