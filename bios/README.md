# BIOS settings on a UGREEN DXP4800 Plus (Ubuntu, 24/7)

UGREEN publishes no BIOS download or update procedure for this box (checked Oct 2026), and a UGOS update is not a BIOS update, so the installed 5.27 stays (AMI Aptio, FSP 0C.00.BD.40, Pentium Gold 8505). These are the settings changed for a NAS that runs Ubuntu around the clock, what they did, and what was left alone. Install notes are in [`../ubuntu-on-dxp4800`](../ubuntu-on-dxp4800).

## The short version

- Package C-states are off from the factory. With `C states` disabled the CPU package stays in PC0 all the time, even though the cores idle in C10. With it on, the package sits in PC2 about 40 % of the time at idle, never deeper.
- The power meter shows no gain: median 45 W over the week before and 46 W over the five days after, in normal use, with daily medians from 43 to 48 W on both sides (Zigbee smart plug; 2 HDDs, 3 NVMe and the 10 GbE link up). A week-to-week difference of 1 or 2 W wouldn't show. Probable cause: the AQC113 10 GbE controller, which has no ASPM support, together with the PCH root ports that have ASPM off, keeps the package from going deeper. A back-to-back test with the 10 GbE card off, then on again, read 41 W and 42 W (medians, same plug), which is too close to conclude.
- Ubuntu blacklists the driver of the hardware watchdog. Once it's loaded, systemd feeds the watchdog. See below.
- Keep UGREEN's own watchdog off. `Advanced > WatchDog Settings > Watch Dog Control` (the IT8613 Super I/O) is enabled from the factory and is reported to reboot the box every 3 minutes when UGOS isn't feeding it. The Debian wiki says to disable it too. It's disabled here, so that reboot was never seen.

## Getting into the BIOS

`Ctrl+F12` at power-on opens the boot menu (used here); `Ctrl+F2` is reported to go straight to setup. From Linux, so you don't have to catch the key at boot: `sudo systemctl reboot --firmware-setup`.

Inside setup, `Ctrl+F1` unlocks the hidden menu and the Advanced tab goes from 8 to about 40 entries. It also flips `Advanced > OEM Items(BCP) > Debug Mode` to Enabled; setting it back to Disabled as the very last change closes the menu again.

## Changed settings

| Setting | Factory → now | What it does |
| --- | --- | --- |
| `Advanced > Power & Performance > CPU - Power Management Control > C states` | Disabled → Enabled | Lets the package sleep (PC2 here) |
| `Chipset > System Agent (SA) Configuration > PCI Express Configuration > PCI Express Root Port 1, 2, 3 > ASPM` | Disabled → L1 | Power saving on the two M.2 data SSDs (port 2 is empty). No NVMe errors in the first 9 days (to 18 Dec 2026) |
| `Advanced > PCI Subsystem Settings > PCI Express GEN 2 Settings > LTR Mechanism Enable`, `Clock Power Management` | Disabled → Enabled | Lets devices tell the chipset how long they can wait |
| `Advanced > PCI Subsystem Settings > PCI Express Settings > Unpopulated Links` | Keep Link ON → Disable Link | Empty slots stay off |
| `Chipset > PCH-IO Configuration > HD Audio Configuration > Onboard Audio` | Enabled → Disabled | There's no audio output anyway |
| `Chipset > PCH-IO Configuration > Security Configuration > BIOS Lock` | Disabled → Enabled | Locks the flash. UEFI variable writes should keep working (they go through SMM) |
| `Chipset > PCH-IO Configuration > Enable TCO Timer` | Disabled → Enabled | Hardware watchdog, see below. Intel's FSP header warns it has a "huge power impact"; the package still reaches PC2 with it on |
| `Advanced > Debug Configuration > Serial Debug Messages` | Load, Error, Warnings & Info → Disabled | Nothing is connected to the serial port |

The two M.2 slots for data are on CPU root ports 1 and 3 (00:06.0, 00:06.2). The internal M.2 (system disk), the AQC113, the I226 and the ASM1164 all hang off PCH root ports, so the SA ASPM setting only touches the two data SSDs. The FADT says the platform doesn't support ASPM, so Linux won't change it: it has to be done in the BIOS. ASPM is better left off on the I226's root port: there are known link drops with ASPM/EEE on that NIC under Linux.

For auto power-on after an outage, the setting that counts is `Advanced > Power Settings > Power Loss`, not the PCH's `State After G3`.

## Hardware watchdog under Ubuntu

With the TCO timer on, the firmware publishes an ACPI WDAT table and the driver that binds is `wdat_wdt`, not `iTCO_wdt`. Ubuntu blacklists both (`/lib/modprobe.d/blacklist_linux_*.conf`), and a file in `/etc/modules-load.d/` won't help because `systemd-modules-load` honours the blacklist. What works is a small oneshot unit with `DefaultDependencies=no` and `Before=sysinit.target` that runs `modprobe -a iTCO_wdt wdat_wdt`.

Then `RuntimeWatchdogSec=5min` in `/etc/systemd/system.conf.d/`, and systemd feeds `/dev/watchdog0`: the box should reboot by itself if the kernel hangs (no hang was provoked to check). `cat /sys/class/watchdog/watchdog0/{identity,state,timeout}` should show `wdat_wdt`, `active`, `300`. If it ever boot-loops, set `Enable TCO Timer` back to Disabled, or add `systemd.mask=<unit>.service` to the kernel line from GRUB.

## Left alone

- `Flash Protection Range Registers` (`Chipset > PCH-IO Configuration`): reports on the Level1Techs and BIOS-Mods forums say they can end up covering the NVRAM and block every UEFI variable write: boot entries, `grub-install`, even F10. Not worth the risk on a BIOS that can't be reflashed.
- `L1 Substates` on the SSD root ports: users report link drops with both SSD controllers here (WD SN730, Phison E13T; not reproduced). With the option off, the root ports don't advertise L1SS at all, so its effect is unknown. The option stays greyed out until `Enable ClockReq Messaging` is on.
- `In-Band ECC`: it's in the menu, but this CPU and host bridge (`8086:4619`) don't support it.
- SATA `Aggressive LPM Support`: the drive bays hang off an ASMedia ASM1164 and the Intel SATA ports are empty, so it does nothing. Link power for the bays is a Linux setting on that controller.
- `Firmware Configuration`: `Test` is the factory value. `Ignore Policy Update` is reported to be able to stop POST; the other choices aren't documented for this board.
- Secure Boot and TME: no real gain for the risk on a firmware you can't recover.
- A BIOS password: remote access to the console goes through a KVM that already has its own password, on a private network.

The 2,672 hidden options were read by an LLM, as 1,175 groups (the same option repeats for each port). Nothing looked worth changing for 24/7 use. It's a first sort. The S0ix substates only matter for Modern Standby, and `Package C State Limit` is already Auto.

## Reading every option without changing anything

1. Dump the BIOS region read-only, twice, and compare: `flashrom -p internal --ifd -i bios -r bios.bin`. The chipset refuses writes anyway.
2. `UEFIExtract` to pull the setup module, `IFRExtractor-RS` to decode its forms: 253 forms, 4,777 options.
3. Current values come from the `Setup`, `SaSetup`, `PchSetup`, `CpuSetup`, `MeSetup` and `AMITSESetup` variables in `/sys/firmware/efi/efivars/`, readable by any user. Factory values come from the `StdDefaults` store in the dump.

2,105 options are visible in the menus and 2,672 are hidden. Before this round, 91 differed from factory: about half are written by the firmware itself (turbo ratios, memory timings), the rest were earlier manual changes (fan curves, power-loss behaviour, watchdog, ASPM) plus a dozen unexplained ones.

## Credits

- [LongSoft/UEFITool](https://github.com/LongSoft/UEFITool) (UEFIExtract), [LongSoft/IFRExtractor-RS](https://github.com/LongSoft/IFRExtractor-RS), [flashrom](https://flashrom.org)
- Intel FSP headers (`FspmUpd.h`) for the TCO timer
- [Debian wiki, InstallingDebianOn/Ugreen](https://wiki.debian.org/InstallingDebianOn/Ugreen), r/UgreenNASync and ServeTheHome threads on C-states and the IT8613 watchdog
