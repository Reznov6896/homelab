"""verify_backup_sample.py against a fake `docker`: no container, no repository.

The fake serves one snapshot of a real folder. FAKE says what goes wrong.
"""
import os
import pathlib
import resource
import stat
import subprocess
import sys
import tempfile
import textwrap
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "backup-content-check" / "verify_backup_sample.py"

# The script with short time limits: argv is the script, then its own arguments.
SHORT = """
import runpy, sys
sys.argv = sys.argv[1:]
script = runpy.run_path(sys.argv[0])
script["main"].__globals__.update(VERIFY_MAX=1, RESTORE_MAX=1, WAIT_MAX=0)
sys.exit(script["main"]())
"""

DOCKER = textwrap.dedent('''\
    #!{python}
    import json, os, shutil, subprocess, sys, time
    a, fault, data = sys.argv[3:], os.environ.get("FAKE", ""), os.environ["FAKE_DATA"]
    if a[0] == "sh":
        if fault == "moved" and a[2].startswith("stat"):
            print("1 1"); sys.exit()
        sys.exit(subprocess.run(a).returncode)
    a = [x for x in a[1:] if not x.startswith("--config-file")]
    if fault == "slow-" + a[0]: time.sleep(4)
    if a[0] == "repository":
        sys.exit(fault == "closed")
    if a[:2] == ["snapshot", "verify"]:
        if fault == "corrupt": print("ERROR blob is corrupt")
        read = 0 if fault == "nothing-read" else 7
        if fault != "mute": print("Finished processing 40 objects (1 MB). Read %d files (1 MB)." % read)
    elif a[:2] == ["snapshot", "list"]:
        print(json.dumps([] if a[2].endswith("typo") else [{{"rootEntry": {{"obj": "k0"}}}}]))
    elif a[0] == "ls":
        for i, n in enumerate(sorted(os.listdir(data))):
            s = os.stat(os.path.join(data, n))
            print("-rw-r--r-- %d %s CET o%d %s" % (s.st_size, time.strftime("%F %T", time.localtime(s.st_mtime)), i, n))
    elif a[0] == "show":
        if fault == "unreadable": sys.exit("cannot open object")
        f = open(os.path.join(data, sorted(os.listdir(data))[int(a[1][1:])]), "rb")
        if fault == "different": sys.stdout.buffer.write(f.read()[:-1] + b"?")
        else: shutil.copyfileobj(f, sys.stdout.buffer)
''')


class VerifySample(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = pathlib.Path(folder.name)
        self.data = self.root / "data"
        self.data.mkdir()
        for name in ("it's a photo.jpg", "a.txt", "b.txt"):
            (self.data / name).write_bytes(os.urandom(5000))
        fake = self.root / "docker"
        fake.write_text(DOCKER.format(python=sys.executable))
        fake.chmod(fake.stat().st_mode | stat.S_IXUSR)

    def run_script(self, *args, launcher=(), **env):
        settings = dict(os.environ, PATH=f"{self.root}:{os.environ['PATH']}", FAKE_DATA=str(self.data),
                        KOPIA_SOURCES=str(self.data), KOPIA_LOG=str(self.root / "log"))
        settings.update(env)
        r = subprocess.run([sys.executable, *launcher, str(SCRIPT), *args], env=settings, capture_output=True, text=True, timeout=60, check=False)
        return r.returncode, r.stdout.strip()

    def test_good_repository(self):
        code, said = self.run_script()
        self.assertEqual(code, 0, said)
        self.assertIn("7 files read", said)
        self.assertIn("3 files restored, identical (data, data, data)", said)
        self.assertEqual(len(set((self.root / "log").read_text().split("identical: ")[1:])), 3)

    def test_fewer_files_than_asked_fails(self):
        (self.data / "a.txt").unlink()
        code, said = self.run_script()
        self.assertEqual(code, 1, said)
        self.assertTrue(said.startswith("FAILED: only 2 of 3 files restored"), said)

    def test_number_of_files_is_a_setting(self):
        for files, expected in (("1", 0), ("4", 1)):
            with self.subTest(files):
                code, said = self.run_script(KOPIA_FILES=files)
                self.assertEqual(code, expected, said)
        code, said = self.run_script(KOPIA_FILES="0", FAKE="unreadable")
        self.assertEqual(code, 0, said)
        self.assertIn("no restore asked", said)

    def test_skipped_paths_are_a_setting(self):
        code, said = self.run_script(KOPIA_SKIP="photo|nothing")
        self.assertEqual(code, 1, said)
        self.assertNotIn("photo", (self.root / "log").read_text())
        (self.data / "jellyfin.txt").write_bytes(os.urandom(5000))
        self.assertEqual(self.run_script(KOPIA_SKIP="photo|nothing")[0], 0)

    def test_source_without_a_snapshot_fails(self):
        code, said = self.run_script(KOPIA_SOURCES=f"{self.data}:{self.root}/typo")
        self.assertEqual(code, 1, said)
        self.assertIn("no snapshot of", said)

    def test_each_fault_fails(self):
        for fault in ("closed", "corrupt", "mute", "nothing-read", "unreadable", "different"):
            with self.subTest(fault):
                code, said = self.run_script(FAKE=fault)
                self.assertEqual(code, 1, said)
                self.assertTrue(said.startswith("FAILED: "), said)

    def test_no_answer_in_time_fails(self):
        for fault, step in (("slow-snapshot", "kopia snapshot"), ("slow-show", "kopia show")):
            with self.subTest(fault):
                code, said = self.run_script(launcher=("-c", SHORT), FAKE=fault)
                self.assertEqual(code, 1, said)
                self.assertTrue(said.startswith(f"FAILED: no answer from `{step}` after 1 s"), said)

    def test_big_file_is_not_loaded_in_memory(self):
        os.truncate(self.data / "it's a photo.jpg", 95 * 1024 * 1024)
        code, said = self.run_script()
        self.assertEqual(code, 0, said)
        self.assertLess(resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss, 70 * 1024)  # KB

    def test_changed_files_are_not_restored(self):
        code, said = self.run_script(FAKE="moved")
        self.assertEqual(code, 1, said)
        self.assertIn("only 0 of 3 files restored", said)

    def test_database_is_not_drawn(self):
        (self.data / "a.txt").rename(self.data / "app.db")
        self.assertEqual(self.run_script()[0], 1)

    def test_source_kept_out_of_the_restore(self):
        code, said = self.run_script(KOPIA_NO_RESTORE=str(self.data))
        self.assertEqual(code, 1, said)
        self.assertNotIn("photo", (self.root / "log").read_text())
        self.assertEqual(self.run_script(KOPIA_NO_RESTORE=str(self.data), KOPIA_FILES="0")[0], 0)

    def test_running_backup_is_inconclusive(self):
        code, said = self.run_script(launcher=("-c", SHORT), BACKUP_PROCESS="verify_backup_sample")
        self.assertEqual(code, 3, said)

    def test_wrong_usage_runs_nothing(self):
        self.assertEqual(self.run_script("--help")[0], 2)
        for wrong in ({"KOPIA_SOURCES": ""}, {"KOPIA_FILES": "three"}, {"KOPIA_FILES": "-1"}, {"KOPIA_SKIP": "("}):
            with self.subTest(wrong):
                self.assertEqual(self.run_script(**wrong)[0], 2)
        self.assertFalse((self.root / "log").exists())


if __name__ == "__main__":
    unittest.main()
