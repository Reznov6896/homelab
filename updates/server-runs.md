# The monthly updates of this server

The apps of the server (35 on 23 December 2026) update on their own: on the 15th of each month until December 2026, on the 10th and the 20th from January 2027. Before each update the running image and the app's data are set aside. If an app with a measured health probe stops responding, image and data are rolled back together. For the others there is only an alert.

The script is tied to CasaOS and to this server, so it isn't published. [`update-with-rollback.sh`](README.md) is the version for plain Docker Compose apps.

## What it does for each app

1. Image safety net: running image kept under a local rollback tag (`retour-arriere/<app>:<version>-<date>`, French for "rollback") with a copy of its compose file.
2. Disk space: requires the current image size + 10 GB free on the system disk before any pull; otherwise the app keeps its version and a message says so.
3. Pull.
4. Dry run: the app manager (CasaOS) must accept the new configuration before anything is stopped (a refusal after the stop would leave the app down).
5. Data safety net: app stopped, data folders copied and read back; no copy, no update.
6. Recreate, then: every container `running` (not restarting), environment under 2,000 bytes (see `$` below).
7. Health probe: up to 15 polls, 10 s apart. No answer after 150 s → automatic rollback to the old image and the old data. (90 s was too short: a recreate after an update takes longer than a plain restart's 15–22 s, and a false negative triggers a needless rollback.)

Image safety nets kept 25 days, data copies 90 days; expired nets are purged before the run's downloads, not after.

"Frozen" apps (Home Assistant, photo library, media server, monitoring, backup, the Tailscale package and others: 14 in December) use a separate script: data backup first, as a rule no major version on its own (the media server is an exception, it went from 10.11 to 12.1 in December once its plugins had matching versions), Home Assistant one minor version per month, and a check that the app does its job (for Tailscale: remote access and its shares are back). Coupled components move together (photo server + its ML engine).

Until December, Home Assistant rebooted the server after each run; the reboot is now quarterly. A post-reboot check re-reads mounts, automations and integrations. A push monitor turns red if a run failed or is overdue.

## What went wrong before

- `docker system df` counts the rollback images as "reclaimable", along with a few images used as tools. `docker image prune -a`, or Portainer's "remove unused images", breaks rollback; it once destroyed the image of an app that was deliberately stopped.
- Old image + converted database = boot loop: a stale probe (on a port closed earlier) judged a healthy update dead; the rollback restored the old image, but the new version had already migrated its database. Fixed the same day; data is now restored together with the image, and probes are re-measured whenever a port changes.
- An app without a measured probe gets one derived from its CasaOS metadata. That one alerts but can't trigger a rollback. Probes are measured with the script's exact options: four apps answer 302, or 200 when redirects are followed.
- 10 s stop timeout is too short: an app killed before writing its state re-checks its files on every recreate. Longer `stop_grace_period` where needed (Home Assistant 60 s).
- One run was heading for a system disk 99.7 % full. That's why the space is checked before every pull, tested in dry runs with and without enough of it. The system disk has since been replaced by a larger one; the check stays.
- CasaOS doubles `$` on every re-apply: a variable full of `$` once caused a restart loop. After every apply: container `running` and environment < 2,000 bytes.
- A CLI that fails 1 time in 1,000: the CasaOS CLI exited 127 with no output on the photo library update in October. ~70 calls per run → a few percent risk per month. A wrapper retries that exact case and logs it; root cause (UPX 3.96) reported upstream with the fix: [CasaOS #2588](https://github.com/IceWhaleTech/CasaOS/issues/2588).
- GHCR answered "too many requests" mid-listing and the script concluded "current". It also lists tags oldest first, so a page limit could hide the newest. Now: retry after 429, a truncated list is an error, and no answer is reported as "not verified".

## Results

| Run (2026) | Updated | Rolled back | What it missed |
| --- | --- | --- | --- |
| 15 Sep | 11 | 0 | A USB disk wasn't remounted after the reboot. Automatic remount added |
| 15 Oct | 6 | 0 | The photo library wasn't updated (CLI exit 127, above). The monitor turned red, a prepared script was run by hand the next day. First real use of the data copy |
| 15 Nov | 20 | 0 | Nothing |
| 15 Dec | 27 | 2 | See below. The 27 include the frozen apps, not the two catch-up runs started by hand on 16 and 17 Dec |

Two rollbacks happened in December, one right and one wrong:

- the new version of a system monitor restarted in a loop. The old image and its data were back about two minutes after the update started;
- a game server manager was healthy, but its API had moved the version field the probe reads, so the probe called it dead. The probe was fixed and the update went through the next day.

The photo library was skipped that night because one of its two images couldn't be downloaded; it kept its version.

More apps joined the process along the way, so the update counts of two runs can't be compared.
