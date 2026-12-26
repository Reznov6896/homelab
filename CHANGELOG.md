# Changelog

## 1.0.0

First public version, December 2026.

- 13 write-ups: hardware (4), operations (6), Home Assistant and data (3).
- Update script for Docker Compose apps with rollback of the image and the data, run on four real apps in a throwaway Docker.
- Host actions for Home Assistant: script, systemd units, sudoers file, tested under a real systemd in a container.
- Bridge for a Bluetooth oximeter (JKS50C), with its service and its sensors.
- Smaller scripts: cron job wrapper and its state library, monthly read-back of a Kopia backup, DNS burst test, hash of the pixels of an image, three systemd units for the NAS.
- Decisions and pull requests on their own pages.
- Tests for the scripts, the units, the links and the images, run on every push.
