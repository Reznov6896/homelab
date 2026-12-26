# Wiping a SATA SSD, verified from the host

Goal: make the old contents of a 1 TB SATA SSD (Crucial MX500) unreadable before the drive leaves the server for good, and check the result from the host. The drive was in a SATA bay of the NAS. TRIM and Secure Erase reported success, and the old data could still be read. What worked was a full overwrite, checked by the drive's own write counter and by uncached re-reads after a delay.

## What failed

| Method | Reported | Measured |
| --- | --- | --- |
| `blkdiscard` (TRIM of the whole disk) | success | 16/16 sampled blocks non-zero **before and after**. 4 blocks read as root: 99.6 % non-zero bytes, all 256 byte values (consistent with old compressed files; no recovery was attempted). The drive does not advertise "Deterministic read ZEROs after TRIM" in `hdparm -I`. |
| ATA Secure Erase, enhanced | success in 21 s, security state back to "not enabled" | a check right after read zeros (buffered `dd`, buffers flushed first, 1 MiB read per block); **three minutes later, with O_DIRECT reads, 16/16 positions were full, and the 4 blocks captured before the erase compared identical.** |

TRIM isn't an erase command, so its result is no anomaly. The Secure Erase result is one: seen once, on one drive, cause unknown. Unreliable built-in erase commands on flash drives have been documented since Wei et al., *Reliably Erasing Data from Flash-Based Solid State Drives*, USENIX FAST '11. The logs of the erase scripts were kept. The uncached re-read was run outside the scripts and noted the same evening: its output and the four captured blocks weren't kept.

## What worked: full overwrite

- All 1,000,204,886,016 bytes overwritten with zeros (Python, O_DIRECT, 16 MiB writes): 33 min, about 507 MB/s. Run detached (`systemd-run`), so a closed terminal cannot kill it halfway.
- The drive counted the writes: SMART attribute 246 (total LBAs written on Crucial/Micron drives) went from 24,868,922,080 to 26,822,447,248: +1,953,525,168 LBAs, exactly the disk size / 512.
- 1,024 blocks read with O_DIRECT right after the overwrite, and 64 more 120 s later, were all zeros. So were the 4 positions that had kept old data after the Secure Erase.
- Then a new GPT and an NTFS partition for the next use.

Limit: this proves what the host can address. Over-provisioned and remapped flash is out of reach of any host-side overwrite; only the drive's firmware can sanitize it, and here the firmware command did not work.

## Checks that were wrong

- Ubuntu 26.04 ships the Rust coreutils (uutils): `dd iflag=direct` failed with "Invalid input" on a loop device, and `dd ... | tr -d '\000' | wc -c` then printed `0`, which reads as "all zeros". The check now verifies the number of bytes actually read, and counts the same blocks before the wipe: a block that was already zero would pass for a wiped one.
- The check run right after the Secure Erase read zeros and reported OK. It was wrong, and whether those zeros came from the drive or from the read path wasn't established. The sampled blocks are now read again after a delay, with O_DIRECT.
- The overwrite was rehearsed on a fake disk first (2 GiB loop device filled with random data): the refusals (unknown argument, no sudo, wrong filesystem) and a normal detached run (exactly 4,194,304 sectors written, re-reads all zero).
