# Backups, and how they are checked

Three backup paths cover the irreplaceable data: photos, music, notes, documents and configuration. Each one is monitored by the age of its latest copy and has had a restore test (configuration only for Home Assistant). Each app's data is also copied before an update. All of it is on the same machine: there is no off-site copy yet (23 Dec 2026).

![Three backup paths and what monitors them](diagram.svg)

## What is backed up

| What | How | When | Retention |
| --- | --- | --- | --- |
| Photos, music, notes, documents, app data, home folder | **Kopia**: encrypted, deduplicated repository (~325 GiB) on another disk, 8 sources | every other day | global policy: 7 daily, 4 weekly, 24 monthly, 3 yearly |
| App databases, system configuration (`/etc` **without** passwords or keys, `/usr/local`) | **nightly archive** `.tar.gz`, picked up by Kopia | nightly | 14 days |
| Home Assistant | built-in backup, picked up by Kopia as its own source | nightly | last 3 on the server, 30 days in Kopia |
| App data before each update | copy with the app stopped, then read back | at each update run | 90 days |

Kopia excludes live database files (a copy during writes is inconsistent). Databases are exported instead: `pg_dump` for PostgreSQL, SQLite `.backup` API, plus the photo library's own nightly DB export, all in the nightly archive.

The nightly archive checks itself:

- an export can "succeed" with only the schema: the photo DB export must contain enough tables, data blocks and bytes;
- if a secret file slips into the `/etc` archive, the archive is removed;
- on a night with a problem, the 14-day rotation is skipped (otherwise good archives rotate out and only truncated ones remain).

## Checks

A health check runs when an admin session opens, and four of its checks watch the backups. Between sessions, the backup jobs report their own state, and a failed or late one turns red ([monitoring](../monitoring/)):

| Check | Measures | Green if |
| --- | --- | --- |
| S2 | nightly archive present | < 26 h |
| S3 | Kopia repository **size** | > 100 GB |
| S4 | latest Home Assistant backup | < 26 h |
| S5 | **freshness**: age of the latest snapshot of each declared source, keeping **the worst** | < 50 h |

S5 was added after an outage: in early September 2026, three sources out of four sent nothing for two days. The folder had been remounted on the host, but the backup container kept the old, dead bind mount. S3 stayed green throughout: a repository does not shrink when nothing comes in. It only catches a lost or emptied repository. Keeping the worst means one source that stops is enough to turn it red. What a container sees is checked inside it (`docker exec … ls`).

The expected sources are read from the backup script, not copied into the probe: a new source needs no probe change, and a declared source with no snapshot turns it red.

## What the backup script checks itself

- An empty source is refused: `kopia snapshot create` succeeds on an empty folder, which would give a fresh snapshot (green S5) of a dead mount. Each source's content is counted from the container first.
- With a full repository, in a sandbox (October 2026), Kopia printed `Created snapshot…`, wrote nothing and exited 1. After each snapshot the script re-reads the list as JSON and requires a snapshot started after its own launch; an unreadable list is a failure.

## Restores tested

By hand, in September 2026. Since 25 Oct 2026 a scheduled job also reads a sample back and compares it: [backup-content-check](../backup-content-check/).

| Path | Test | Result |
| --- | --- | --- |
| Nightly archives | extracted, files counted (contents not compared) | 84/84 and 161/161, 0 errors |
| Kopia (after moving the repository to a new disk) | witness file written, backed up, restored alone | md5 identical |
| Photo DB | export restored into a throwaway PostgreSQL | restored in 19 s, on the second try (see below) |
| Home Assistant | configuration only, through `check_config`, no full restore | valid; fails on a damaged config |

Three of these failed at first, or seemed to:

- The first Kopia test "failed" on 3 files because it compared the previous day's snapshot with files changed since.
- The first photo-DB restore returned success and an empty database (the dump does not create the DB). Create it, restore, then count rows.
- The Home Assistant check failed 3 times in a throwaway container because overriding the image entrypoint broke its Python environment; it passed in the running container.

## Misleading output

- `kopia snapshot list` folds identical snapshots ("+ N identical snapshots until…"): the dated lines give a date that is too old. S5 reads the JSON output instead.
- `du` does not descend into a root-only folder and does not say so: the repository looked like 180 KB, it is over 300 GB. Sizes are measured from a container with the rights.
- `docker exec -t` adds carriage returns: a `pg_dump | gzip` through it is corrupted. No `-t` for binary output.

## Off-site copy: not live

As of 23 Dec 2026, originals and backups are in one location: theft or fire would take both. The script for a second encrypted Kopia repository on cloud storage is written but not in service:

- it copies the snapshots source by source, and the live repository is mounted read-only;
- it only removes old remote copies once every source has arrived and a file restored from the remote side has the same checksum as the local one;
- it leaves out the music, to fit in the storage;
- it is written to report to the health check like the other paths.
