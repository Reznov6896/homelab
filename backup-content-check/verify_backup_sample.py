#!/usr/bin/env python3
"""Read a random sample of a Kopia repository back, and restore a few files bit for bit.

Kopia runs in a Docker container; this script runs on the host, once a month.

  A. `kopia snapshot verify --verify-files-percent=N` on every source: snapshot
     metadata, plus a random N % of the files decrypted and re-hashed.
  B. A few files drawn at random from the latest snapshots are read back with
     `kopia show` and compared by SHA-256 and size with the live file. A live file
     that changed since the snapshot is skipped, not counted as a failure.

Settings (environment):
  KOPIA_SOURCES    source paths as Kopia knows them, separated by ":" (required)
  KOPIA_NO_RESTORE sources to verify but never draw files from, same format
  KOPIA_FILES      how many files to restore         (default: 3, 0 for none)
  KOPIA_SKIP       paths never to draw, as a regular expression, on top of the
                   databases, logs, caches and temporary files (optional)
  KOPIA_CONTAINER  container name                      (default: kopia)
  KOPIA_CONFIG     repository config in the container  (default: /config/config/repository.config)
  KOPIA_LOG        log file                            (default: ~/verify-backup-sample.log)
  BACKUP_PROCESS   pattern of the backup job to wait for, as `pgrep -f` takes it (optional)

Exit codes: 0 both checks pass, 1 a check fails, gets no answer in time or restores
fewer files than asked, 2 wrong usage, 3 a backup was still running.
The last line printed is the verdict, short enough for a dashboard.
"""
import hashlib
import json
import os
import random
import re
import shlex
import subprocess
import sys
import tempfile
import threading
import time

PERCENT = 3
WAIT_MAX = 1800
VERIFY_MAX, RESTORE_MAX = 7200, 600  # seconds, for the whole verify and for one file
SIZE_MIN, SIZE_MAX = 1024, 100 * 1024 * 1024
# content that changes all the time
SKIP = re.compile(r"(?i)cache|\.db($|-)|\.sqlite|\.log$|\.tmp$|/tmp/|\.lock$|/logs?/|\.wal$|\.journal$")

CONTAINER = os.environ.get("KOPIA_CONTAINER", "kopia")
CONFIG = os.environ.get("KOPIA_CONFIG", "/config/config/repository.config")
FILES = os.environ.get("KOPIA_FILES", "3")
SKIP_TOO = os.environ.get("KOPIA_SKIP", "")
LOG = os.path.expanduser(os.environ.get("KOPIA_LOG", "~/verify-backup-sample.log"))


def paths(name):
    return [p for p in os.environ.get(name, "").split(":") if p]


def log(text):
    with open(LOG, "a", encoding="utf-8") as f:
        f.write(time.strftime("%F %T  ") + text + "\n")


def kopia(*args, timeout):
    return subprocess.run(["docker", "exec", CONTAINER, "kopia", *args, "--config-file=" + CONFIG],
                          capture_output=True, text=True, timeout=timeout, check=False)


def in_container(command, timeout=600):
    return subprocess.run(["docker", "exec", CONTAINER, "sh", "-c", command], capture_output=True, text=True, timeout=timeout, check=False)


def live_state(path):
    """Size and modification time of the live file, in the format of `kopia ls -l`."""
    r = in_container("stat -c '%s %Y' " + shlex.quote(path))
    if r.returncode != 0:
        return None
    size, mtime = r.stdout.split()
    return int(size), in_container(f"date -d @{mtime} '+%F %T'").stdout.strip()


def backup_running():
    pattern = os.environ.get("BACKUP_PROCESS")
    return bool(pattern) and subprocess.run(["pgrep", "-f", pattern], capture_output=True, check=False).returncode == 0


def snapshots_of(source):
    return json.loads(kopia("snapshot", "list", source, "--json", timeout=300).stdout or "[]")


def check_verify(sources):
    # `kopia snapshot verify` says nothing about a source it doesn't know
    for source in sources:
        if not snapshots_of(source):
            return False, f"no snapshot of {source}"
    r = kopia("snapshot", "verify", *["--sources=" + s for s in sources], f"--verify-files-percent={PERCENT}", "--parallel=4", timeout=VERIFY_MAX)
    output = (r.stdout + r.stderr).strip()
    lines = output.splitlines() or ["no output"]
    log(f"verify exit {r.returncode}: {' | '.join(lines[-3:])[:600]}")
    errors = [line for line in lines if re.search(r"(?i)\berror\b|unable to|corrupt|invalid", line)]
    if r.returncode != 0 or errors:
        return False, f"verify failed (exit {r.returncode}): {(errors or lines)[-1][:150]}"
    # Kopia 0.23: "Finished processing 4280 objects (106.5 MB). Read 263 files (9 MB)."
    m = re.search(r"Finished processing (\d+) objects? \(([^)]*)\)\. Read (\d+) files? \(([^)]*)\)", output)
    if not m:
        return False, "verify: no summary in the output (blind check)"
    objects, files = int(m[1]), int(m[3])
    if objects == 0 or files == 0:
        return False, f"verify: {objects} objects, {files} files read (blind check)"
    return True, f"{objects} objects verified, {files} files read ({m[4]}), 0 errors"


def candidates(source):
    snapshots = snapshots_of(source)
    if not snapshots:
        return []
    r = kopia("ls", "-l", "-r", "-o", snapshots[-1]["rootEntry"]["obj"], timeout=1800)
    found, skip_too = [], re.compile(SKIP_TOO or r"(?!)", re.IGNORECASE)
    for line in r.stdout.splitlines():
        m = re.match(r"^-\S+\s+(\d+)\s+(\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}) \S+\s+([0-9a-zA-Z]+)\s+(.+)$", line)
        if m and SIZE_MIN <= int(m[1]) <= SIZE_MAX and not SKIP.search(m[4]) and not skip_too.search(m[4]):
            found.append((int(m[1]), m[2], m[3], m[4]))
    return found


def restored(object_id):
    """Read one object back from the repository: its SHA-256 and size, or None and Kopia's message."""
    command = ["docker", "exec", CONTAINER, "kopia", "show", object_id, "--config-file=" + CONFIG]
    digest, size, late = hashlib.sha256(), 0, threading.Event()
    with tempfile.TemporaryFile() as err, subprocess.Popen(command, stdout=subprocess.PIPE, stderr=err) as p:
        timer = threading.Timer(RESTORE_MAX, lambda: (late.set(), p.kill()))
        timer.daemon = True
        timer.start()
        while block := p.stdout.read(1024 * 1024):
            digest.update(block)
            size += len(block)
        code = p.wait()
        timer.cancel()
        if late.is_set():
            raise subprocess.TimeoutExpired(command, RESTORE_MAX)
        err.seek(0)
        message = err.read().decode("utf-8", "replace").strip()[:200]
    return (None, message) if code != 0 else ((digest.hexdigest(), size), "")


def check_restore(sources, files):
    if not files:
        return True, "no restore asked"
    tried, done, drawn = 0, [], {}
    random.shuffle(sources)
    # One file per source, then another round if there are fewer sources than files to draw.
    for source in sources * files:
        if len(done) >= files:
            break
        if source not in drawn:
            drawn[source] = random.sample(found := candidates(source), min(len(found), 15 * files))
        for _ in range(15):
            if not drawn[source]:
                break
            size, date, object_id, name = drawn[source].pop()
            live = source + "/" + name
            if live_state(live) != (size, date):
                continue  # changed since the snapshot
            tried += 1
            copy, message = restored(object_id)
            if copy is None:
                log(f"RESTORE FAILED {live}: {message}")
                return False, f"a file of {os.path.basename(source)} cannot be restored"
            live_hash = in_container("sha256sum " + shlex.quote(live)).stdout.lstrip("\\")[:64]
            if live_state(live) != (size, date) or len(live_hash) != 64:
                continue  # changed while it was being read
            if copy != (live_hash, size):
                log(f"DIFFERENT {live}: restored {copy[0]}/{copy[1]}, live {live_hash}/{size}")
                return False, f"a restored file differs from the original ({os.path.basename(source)}, {size} bytes)"
            log(f"identical: {live} ({size} bytes, sha256 {live_hash[:16]})")
            done.append(os.path.basename(source))
            break
    if len(done) < files:
        return False, f"only {len(done)} of {files} files restored, no other stable file to compare ({tried} tried)"
    return True, f"{len(done)} files restored, identical ({', '.join(done)})"


def in_time(check, *args):
    """Run a check. A command that never answers is a failed check, not a traceback."""
    try:
        return check(*args)
    except subprocess.TimeoutExpired as e:
        command = " ".join(e.cmd)
        log(f"NO ANSWER after {e.timeout:.0f} s: {command}")
        step = "kopia " + e.cmd[4] if e.cmd[3] == "kopia" else e.cmd[-1].split()[0]
        return False, f"no answer from `{step}` after {e.timeout:.0f} s"


def check_open():
    return kopia("repository", "status", timeout=120).returncode == 0, "the container cannot open the repository"


def usage_error(sources):
    if sys.argv[1:] or not sources:
        return "this script takes no argument and needs KOPIA_SOURCES"
    if not re.fullmatch(r"[0-9]+", FILES):
        return f"KOPIA_FILES is not a number: {FILES}"
    try:
        re.compile(SKIP_TOO)
    except re.error as e:
        return f"KOPIA_SKIP is not a regular expression: {e}"
    return None


def main():
    sources = paths("KOPIA_SOURCES")
    if wrong := usage_error(sources):
        sys.stderr.write(f"{__doc__}\nnothing was run: {wrong}\n")
        return 2
    waited = 0
    while backup_running() and waited < WAIT_MAX:
        time.sleep(60)
        waited += 60
    if backup_running():
        print(f"INCONCLUSIVE: a backup is still running after {WAIT_MAX // 60} min")
        return 3
    is_open, open_text = in_time(check_open)
    if not is_open:
        print(f"FAILED: {open_text}")
        return 1
    start = time.time()
    verify_ok, verify_text = in_time(check_verify, sources)
    restore_ok, restore_text = in_time(check_restore, [s for s in sources if s not in paths("KOPIA_NO_RESTORE")], int(FILES))
    if not verify_ok or not restore_ok:
        print(f"FAILED: {restore_text if verify_ok else verify_text} (details: {LOG})")
        return 1
    print(f"ok: {verify_text}; {restore_text} ({int(time.time() - start) // 60} min)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
