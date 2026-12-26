# Reading a sample of the backup back every month

Kopia 0.23 (checked Oct 2026). Its automatic maintenance compacts indexes and removes unreferenced data; it does not read file content back. The repository lives on a single HDD, so silent corruption (a weak sector, a truncated pack) would stay invisible until a restore is needed. The restore path had only been tested by hand, in September 2026.

A monthly job now reads a sample back and compares it: [verify_backup_sample.py](verify_backup_sample.py), a cleaned-up copy of the one in service. It ran on the 2nd until December 2026 and moves to the 15th from January 2027.

## What it checks

A. Content verification. `kopia snapshot verify --verify-files-percent=3` on the snapshots of every source in service (five in October, eight in December): snapshot metadata, plus a random 3 % of the files decrypted and re-hashed (8 to 10 GB per run, about 2.5 minutes).

B. Restore and compare. Three files drawn at random from the latest snapshot of randomly chosen sources are read back from the repository (`kopia show <object-id>`) and compared by SHA-256 and size with the live file.

- Only if the live file still has the same size and modification time as in the snapshot, checked before and after hashing: a file that changed in the meantime is skipped, not counted as a failure.
- Only files from 1 KB to 100 MB.
- Databases, logs, caches and temporary, lock or journal files are never drawn, their content changes all the time. `KOPIA_SKIP` adds paths to that list.
- Fewer than three files restored is a failure, even if those were identical.

## States

| Code | Meaning |
| --- | --- |
| 0 | both checks pass |
| 1 | the repository cannot be opened, a source has no snapshot, `verify` reports an error, a restore fails or differs from the original, fewer files than asked could be restored, or one of these gets no answer in time (2 h for `verify`, 10 min for a file) |
| 3 | inconclusive (neither pass nor failure): a backup is still running after waiting up to 30 min |

A `verify` summary that cannot be parsed, or that reports 0 objects or 0 files read, counts as a failure.

## Use

Needs Python 3 on the host and Kopia in a Docker container, with the sources mounted in it at the paths Kopia knows.

```bash
KOPIA_SOURCES=/sources/documents:/sources/photos python3 verify_backup_sample.py
```

The names of the restored files go to the log. Three settings decide what can be drawn:

| Variable | Default | Meaning |
| --- | --- | --- |
| `KOPIA_FILES` | 3 | how many files to restore. Lower it for a repository with few files, 0 to only verify |
| `KOPIA_NO_RESTORE` | none | sources to verify without drawing a file from them, separated by `:` |
| `KOPIA_SKIP` | none | paths never to draw, as a regular expression, like `jellyfin` |

The other settings are at the top of the script. It only reads the repository.

## Results

Four runs on three dates, 12 files restored in all. It's a sample, on the machine that holds the originals, and databases aren't in it.

| Run | Read back | Errors | Restored and identical |
| --- | --- | --- | --- |
| 25 Oct 2026 | 10.3 GB | 0 | 3 of 3 |
| 25 Oct 2026, second run | 8.7 GB | 0 | 3 of 3 |
| 2 Nov 2026 | 9.9 GB | 0 | 3 of 3 |
| 2 Dec 2026 | 8.2 GB | 0 | 3 of 3 |

Failure paths, each exercised on a modified copy of the job in service: restored hash forced to zeros → exit 1; error line injected into the `verify` output → exit 1; `--verify-files-percent=0` (0 files read) → exit 1 ("blind check"). The published copy has [its own tests](../tests/test_verify_backup_sample.py), and was run on a small real repository: exit 0 when intact, exit 1 when only two files could be restored, exit 1 once its pack files were damaged.

## Related: disk self-tests

A SMART extended self-test of the six disks now runs every quarter. It was monthly in November and December 2026, and 6 of 6 passed both times. A second job checks the results. The check requires, for each disk, a completed test of the right type, run after the launch, and passed (disks resolved by serial number, not `/dev/sdX`).
