# Homelab: Docker Compose updates with rollback, on a UGREEN DXP4800 Plus

[![Checks](https://github.com/Reznov6896/homelab/actions/workflows/checks.yml/badge.svg)](https://github.com/Reznov6896/homelab/actions/workflows/checks.yml)

[`update-with-rollback.sh`](updates/update-with-rollback.sh) updates Docker Compose apps one at a time. If the new version doesn't answer, the old image comes back, and the data from before the update with it. It never deletes a volume, a data folder or an image, and leaves an app alone when it isn't sure it could put it back.

It comes from a home server, a UGREEN DXP4800 Plus NAS running Ubuntu Server, Docker and Home Assistant. The other scripts, measurements and write-ups of that server are here too.

For anyone who runs Docker Compose apps on a Linux machine and wants a failed update to undo itself. [bios](bios/), [ubuntu-on-dxp4800](ubuntu-on-dxp4800/) and [thermal](thermal/) are for owners of this NAS.

## Quick start

It needs `bash` 4.4, Docker Compose v2, `curl` 7.75, `flock` and `setsid`.

```bash
git clone https://github.com/Reznov6896/homelab.git
cd homelab/updates
cp apps.example.conf apps.conf              # then list your apps in it, one per line
./update-with-rollback.sh probe apps.conf   # does every app answer, can it be updated? changes nothing
./update-with-rollback.sh run apps.conf
```

Output of a run on four real apps in a throwaway Docker, where Uptime Kuma was given a health check that only version 1 passes, to provoke a rollback after the database is converted (Compose and app logs left out):

```text
2026-12-25 23:12:42  adguard updated
2026-12-25 23:13:03  flatnotes updated
2026-12-25 23:13:24  navidrome updated
2026-12-25 23:15:27  kuma doesn't answer after the update, going back
2026-12-25 23:15:39  kuma keeps its version: rolled back, image and data
3 updated, 0 already up to date, not updated: kuma
```

[How to use it, its limits, and the apps it was tested on](updates/README.md).

## Other files to reuse

The scripts are tested and the units checked on every push ([`tests`](tests/)).

| Folder | Needs | Use |
| --- | --- | --- |
| [host-actions](host-actions/) | systemd, Home Assistant in a container | Dashboard buttons that reboot the server or a Windows PC, without giving root to the container |
| [monitoring](monitoring/#setup) | `bash`, `jq`, `flock` | Wrap a cron job and record its exit code, duration and last line in a JSON file |
| [backup-content-check](backup-content-check/#use) | Python 3, Kopia in a Docker container | Read a random 3 % of a backup back and restore three files |
| [oximeter-ble](oximeter-ble/) | BlueZ, Bleak | Read a JKS50C pulse oximeter without its app |
| [photo-duplicates](photo-duplicates/) | `ffmpeg` | Find the images with the same pixels, whatever their metadata |
| [dns-rate-limit](dns-rate-limit/) | `bash`, `dig` | Count the answers to 60 DNS queries sent at once |
| [thermal](thermal/) | systemd, `intel_pstate` | Cap the CPU at 80 %, stop the unit to lift the cap |
| [ubuntu-on-dxp4800](ubuntu-on-dxp4800/) | systemd, `ugreen_leds_cli` for the front LEDs | Turn off the LEDs of the NAS |

## Before and after

| | Before | After | Details |
| --- | --- | --- | --- |
| Skipping inside a track on a network soundbar | 10.3 s | 0.4 s | [async_upnp_client #328](https://github.com/StevenLooman/async_upnp_client/pull/328), merged and released |
| DNS queries answered, out of 60 sent at once | 20 | 60 | [dns-rate-limit](dns-rate-limit/), with the test that reproduces it |
| Reading the backup back | by hand, in September | every month since October, 12 files restored, no error | [backup-content-check](backup-content-check/) |
| Power draw with deeper CPU sleep states | 45 W | 46 W, no gain | [bios](bios/) |

## Write-ups

Hardware:

- [thermal](thermal/): 100 °C in 16 to 20 s, the new pads and the re-tightened heatsink, and a frequency cap
- [bios](bios/): sleep states, hidden menu, and the hardware watchdog that Ubuntu blacklists
- [ubuntu-on-dxp4800](ubuntu-on-dxp4800/): boot entries the firmware drops, front LEDs, cloning the system disk
- [ssd-wipe-verified](ssd-wipe-verified/): one SSD that still returned its old data after a "successful" Secure Erase (seen once)

Operations:

- [backups](backups/): three paths, each watched by the age of its latest copy
- [backup-content-check](backup-content-check/): reading a sample of the backup back on a schedule
- [updates](updates/): the script for Docker Compose apps, and [the monthly runs of this server](updates/server-runs.md) with what each one missed
- [monitoring](monitoring/): scheduled jobs that report their state, with the two scripts
- [dns-rate-limit](dns-rate-limit/): random DNS drops from a limit shared by the whole network, with a test that reproduces it
- [ai-under-control](ai-under-control/): what the agent is refused, what stays with a person, and a switch that cuts its SSH access

Home Assistant and data:

- [host-actions](host-actions/): buttons that act on the server without root in the container
- [oximeter-ble](oximeter-ble/): reading a Bluetooth oximeter without its app
- [photo-duplicates](photo-duplicates/): why "same size, looks the same" was wrong for 48 % of the pairs

![Diagram of the server: network, apps, Home Assistant, monitoring, storage and devices](schemas/overview.svg)

Also here: [why the server is set up this way](DECISIONS.md), and the [pull requests sent to other projects](UPSTREAM.md).

## Limits

- No off-site copy of the backups yet. A fire or a theft would take the data and its backup.
- One machine, no failover.
- `update-with-rollback.sh` is a general version of the script in service here. It hasn't run on the apps of this server, which CasaOS manages.
- Hardware results come from one unit, most of them from one run per side.

## The server

| | |
| --- | --- |
| Hardware | Pentium Gold 8505, 32 GB DDR5, 2.5 and 10 GbE bonded, 3 NVMe, 2 × 4 TB HDD, 1 USB SSD |
| System | Ubuntu Server 26.04 in place of UGOS |
| Apps | CasaOS and Docker: Home Assistant, Immich, Jellyfin, Navidrome, Music Assistant, AdGuard Home, Uptime Kuma, Kopia, Open WebUI and others |
| Size on 23 Dec 2026 | 35 apps in 50 containers, 63 monitored jobs and services, 62 active uptime monitors, 50 automations |

Written with the help of [Claude Code](https://claude.com/claude-code).

## License

[MIT](LICENSE). Third-party components keep their own licenses.
