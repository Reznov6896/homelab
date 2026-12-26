# Ubuntu on a UGREEN DXP4800 Plus

Replacing UGOS Pro with Ubuntu Server, and keeping the box bootable: the firmware drops boot entries that point to the second M.2 slot (the third one wasn't tried). Also: front LEDs under Linux, cloning the system disk, and the BIOS that cannot be updated. Measured on one unit.

## Hardware

| | |
| --- | --- |
| Machine | UGREEN NASync DXP4800 Plus |
| CPU | Intel Pentium Gold 8505 (Alder Lake-U, 5 cores, 6 threads) |
| Memory | 16 GB DDR5 at install, 32 GB in two modules since |
| Network | 2.5 GbE (Intel I226) + 10 GbE (Aquantia AQC113) |
| Storage | 4 SATA bays, 3 M.2 NVMe slots |
| Firmware | AMI Aptio UEFI |
| OS | Ubuntu Server 26.04 LTS (since Aug 2026), in place of UGOS Pro |

UGOS Pro (modified Debian) was overwritten after a full image of its disk was saved and checksummed: no restore image is published by UGREEN (checked Oct 2026).

## Boot: cause and fix

Ubuntu was first installed on a disk in the second M.2 slot. The install was correct (kernel, initrd, `shimx64.efi`, `grubx64.efi`, `grub.cfg` with the right `root=UUID`), but the machine never booted it. NVRAM boot list before and after a reboot:

```text
before reboot:  BootOrder: 0001,0002   Boot0001* Ubuntu (2nd M.2 slot)   Boot0002* debian (system disk ESP)
after  reboot:  BootOrder: 0002         Boot0002* debian
```

- The new entry survives while the system runs (read back 10 s after creation); it is gone after the next POST.
- Recreating it, `BootNext` and reordering `BootOrder` were all tried, twice: same result. An entry pointing to the second M.2 slot does not survive a reboot.
- Entries on the system disk's ESP do survive: as of 17 Oct 2026, `Boot0002* debian` and `Boot0003* ubuntu` (both on that ESP, `BootOrder: 0002,0003`) have persisted across reboots since August 2026.

Fix: install Ubuntu on the system disk and boot through the entry the firmware already uses, `\EFI\debian\shimx64.efi` on that disk's ESP, without touching NVRAM:

```bash
grub-install --bootloader-id=debian --no-nvram
```

As a fallback, copy the shim to `\EFI\BOOT\BOOTX64.EFI`, with `fbx64.efi` next to it. Without that second file, the shim would look for `grubx64.efi` in this folder; with it, the missing boot entries are recreated. The fallback is in place here but was never needed: `BootCurrent` is `0002` (`debian`).

If you repartition the system disk, the `debian` entry points at the ESP by exact geometry:

```text
Boot0002* debian  HD(1,GPT,<ESP-partition-GUID>,0x200,0x80000)/\EFI\debian\shimx64.efi
```

GUID, first sector 512 (`0x200`) and size 524288 sectors (`0x80000`, 256 MiB) must match. `sgdisk` silently realigns to sector 2048, so force alignment 1 for the ESP only:

```bash
sgdisk -a 1 -n "1:512:524799" -t 1:ef00 -u "1:<ESP-GUID>" /dev/<system-disk>
sgdisk -a 2048 -n 2:0:0 -t 2:8300 /dev/<system-disk>   # next partition, up to the end of the disk
```

The ESP is 256 MiB: no room for a second kernel. If GRUB must read kernel and initrd from the ESP, set `MODULES=dep` in `/etc/initramfs-tools/initramfs.conf` to keep the initramfs small.

## Install settings

From the Debian wiki for the UGREEN NASync series (written for the DXP4800, not the Plus); `Ctrl+F12` and step 2 were used on this unit, `Ctrl+F2` and step 3 weren't tested:

1. Firmware access: `Ctrl+F12` (boot menu) or `Ctrl+F2` (setup), short window after power-on.
2. Installer: *Force UEFI installation: Yes*, otherwise the NVMe drive is not listed as bootable.
3. Disable the system-disk controller in the firmware during install to hide UGOS from the installer.

Watchdog: the IT87 hardware watchdog is fed by systemd under UGOS (`RuntimeWatchdogSec=1200` in `/etc/systemd/system.conf`). Left on with nothing to feed it, it is reported to reboot the box every few minutes. On this unit it's disabled in the BIOS, and Ubuntu blacklists its driver (`it87_wdt`): no reboot loop. Since 12 Dec 2026 the box uses the chipset watchdog instead (`wdat_wdt`, 5 min): see [bios](../bios/).

## Front LEDs

Solved by [`miskcoo/ugreen_leds_controller`](https://github.com/miskcoo/ugreen_leds_controller) (MIT): CLI `ugreen_leds_cli` and kernel module `led-ugreen`, I2C address `0x3a` on the i801 SMBus; the DXP4800 Plus is in its tested list. CLI and module claim the same device: use one, and load `i2c-dev` first. Two units turn every LED off:

- [`ugreen-leds-off.service`](ugreen-leds-off.service): loads `i2c-dev`, runs `ugreen_leds_cli all -off` (CLI installed beforehand).
- [`leds-off.service`](leds-off.service): turns off every LED the kernel exposes under `/sys/class/leds`.

They cover different LEDs (vendor controller vs kernel-driven).

## Replacing the system disk by cloning

The system SSD was replaced by a larger NVMe without reinstalling (root and ESP are mounted by UUID and carry over). Do it from a USB stick, with neither disk mounted. Here the running system was cloned instead: it worked, but such a copy isn't even crash-consistent, since its blocks are read at different moments.

1. New NVMe in the free M.2 slot; check it is seen and healthy; note its `by-id` path.
2. From the USB stick, clone, then grow the root partition:

   ```bash
   dd if=/dev/<source> of=/dev/<target> bs=16M status=progress conv=fsync
   sfdisk --relocate gpt-bak-std /dev/<target>   # move the backup GPT to the new end
   sfdisk -N 2 /dev/<target> <<< ", +"           # extend partition 2 to the end
   e2fsck -f /dev/<target>p2
   resize2fs /dev/<target>p2
   ```

3. Power off, take the old disk out of the system slot and put the new one in its place. Left in the other slot, the new disk wouldn't boot: the firmware drops its entry (see above).
4. The old disk is never written (mount `ro,noload` if at all): that is the rollback.

Never boot with both system disks attached: same UUIDs, the kernel may mount the wrong one.

After the swap:

- `nvme0`/`nvme1` can swap between boots: never depend on `/dev/nvmeXnY`; use label, serial or UUID.
- A container with a `devices:` entry naming the old disk (a SMART dashboard here) refuses to start until pointed at the new `by-id` path.

## Limits

- BIOS cannot be updated: no BIOS image, flashing image or update procedure is published by UGREEN (checked Oct 2026). A UGOS update is not a BIOS update. Intel FPT / AMI AFU need a correct image for this board (none is published); an SPI programmer (CH341A) only makes sense for backup or recovery. Whether Intel Boot Guard is fused on this board is unknown, and it decides whether any third-party firmware could boot.
- Fans: Ubuntu's drivers expose neither speed nor control (no `pwm*` / `fan*_input`). The curve is set in the BIOS. An out-of-tree driver exists, not tried.
- Thermals: [thermal write-up](../thermal/).

## Credits and sources (checked 17 Oct 2026)

- [`miskcoo/ugreen_leds_controller`](https://github.com/miskcoo/ugreen_leds_controller) (MIT): LED CLI and kernel module. Not redistributed; only the two units above are.
- [Debian wiki, Installing Debian on UGREEN](https://wiki.debian.org/InstallingDebianOn/Ugreen): firmware keys, *Force UEFI installation*, controller and watchdog settings.
