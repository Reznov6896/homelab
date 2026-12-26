# Changelog

## 1.0.1 - 2026-12-26

- Update script: a curl older than 7.75 is refused at the start. It reported every app as down.
- The front page gives the version of curl, and the updates page says that deleting old data copies can need `sudo`.
- The front page says which failure was provoked, and what the script never deletes.

## 1.0.0 - 2026-12-26

First public version.

- 13 write-ups: hardware (4), operations (6), Home Assistant and data (3).
- Update script for Docker Compose apps with rollback of the image and the data, run on four real apps in a throwaway Docker.
- Host actions for Home Assistant: script, systemd units, sudoers file, tested under a real systemd in a container.
- Bridge for a Bluetooth oximeter (JKS50C), with its service and its sensors.
- Smaller scripts: cron job wrapper and its state library, monthly read-back of a Kopia backup, DNS burst test, hash of the pixels of an image, three systemd units for the NAS.
- Decisions and pull requests on their own pages.
- Tests for the scripts, the units, the links and the images, run on every push.
