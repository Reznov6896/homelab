# DXP4800 Plus thermals

Under full load the Pentium Gold 8505 in this NAS reaches 100 °C in 16 to 20 s and slows itself down. With a phase-change thermal pad, a re-tightened heatsink and a pad on the system SSD, steady loads run cooler at equal power: 8 to 13 °C in a stepped bench, about 5 °C at the end of a 2-minute run. It still peaks at 100 °C.

## What happens under load

With all 6 threads busy there are two phases:

- the burst: 23–25 W, 100 °C in 16 to 20 s, thermal throttling;
- the steady state: about 17.5 W with all 6 threads, next to the CPU's long-term power limit (`PL1`, 18 W averaged over 28 s).

The die is bare, under a small heatsink. The CPU has 5 cores and 6 threads (1 P-core with 2 threads, 4 E-cores). Throttling is counted by the kernel (`core_throttle_count`), before and after each bench.

## Tried on the stock paste

| Attempt | Result |
| --- | --- |
| `PL1` 18 → 12 W | Same 100 °C peak, −500 MHz. The peak comes before the 28 s average acts |
| `PL2` 55 → 30 W | Could not help: the package draws 25 W at most. Same peak, 15,858 throttle events against 14,972 (one 45 s run each) |
| `thermald` | No effect: it polls every 4 s |
| Frequency cap at 80 % | Works, see below |

Not tried:

- Undervolting. A lower voltage means less power and less heat, so it could help.
- Driving the fans from Linux. Ubuntu's drivers expose no `pwm*` or `fan*_input` here. An out-of-tree `it87` driver lists the IT8613E, the chip in this box. For now the BIOS drives them.

## Frequency cap

`intel_pstate` `max_perf_pct`, stock paste, 31 Aug 2026, same load at each step:

| Cap | Peak | Sustained | Throttle events |
| --- | --- | --- | --- |
| 100 % | 100 °C | 95 °C | 5,612 |
| 80 % | 96 °C | 80 °C | 0 |
| 75 % | 89 °C | 74 °C | 0 |

At 85 % it still reached 100 °C. The load wasn't noted, so the 95 °C can't be compared with the tables below. The cap cost 11 % on a local LLM (6.51 → 5.81 tokens/s).

## Thermal pad

Changed together on 5 September: a Honeywell PTM7950 pad in place of the stock paste, the heatsink re-tightened, a thermal pad on the system SSD. The result is the sum of the three. Shell busy loops, no cap on either side:

![Steady-state temperature at equal power, before and after the three changes](plateaus.svg)

| Load | 28 Aug | 13 Sep | Difference |
| --- | --- | --- | --- |
| 1 thread | 15.1 W, 91 °C | 15.5 W, 81 °C | −10 °C |
| 2 threads | 19.5 W, 100 °C | 19.4 W, 87 °C | −13 °C |
| 4 threads | 17.9 W, 90 °C | 18.0 W, 82 °C | −8 °C |
| 6 threads | 17.5 W, 91 °C | 17.7 W, 81 °C | −10 °C |

| 6 threads for 120 s | 28 Aug | 13 Sep |
| --- | --- | --- |
| Peak | 100 °C at 20 s | 100 °C at 16 s |
| Last 60 s | 84–87 °C | 79–81 °C |
| Throttle events | 13,864 | 2,516 |

Limits of this comparison:

- One run on each side. The raw output of 28 August is lost, and nothing proves the busy loop was the same to the letter.
- The 2-thread step drew 19.5 W, above `PL1`. The step length wasn't noted, so it may not be a settled state.
- Throttle events count triggers, not lost time, and don't compare between benches: 14,972 in 45 s in one, 13,864 in 120 s in another.
- On 28 August, 6 threads gave 91 °C in one bench and 84–87 °C in the other. Not explained, so count about 5 °C of spread between two runs.
- A room sensor shows the air wasn't cooler the second time, but the NAS had moved between the two runs.
- The BIOS fan curves were the same. Fan speed wasn't recorded.
- In the 1 to 6 threads bench of 13 September, all 5,103 throttle events came from the ramps, none from the steady phases.

The cap has been off since 5 September. That day, an LLM running for 162 s peaked at 83 °C without throttling. Daily use still throttles at times: 2,757 events between 15 and 23 December.

## The cap as a power switch

The cap is now a power-saving switch. Measured on 17 October with `openssl speed` (SHA-256, 6 threads, 30 s per step), [raw results](cap-bench-2026-10-17.csv):

| Cap | Package power | Throughput | Highest temperature |
| --- | --- | --- | --- |
| 100 %, first and last step | 22.1 and 22.4 W | 10,969 and 10,831 MB/s | 92 and 98 °C |
| 80 % | 12.2 W | 8,916 MB/s (−19 %) | 74 °C |
| 50 % | 5.3 W | 5,497 MB/s (−50 %) | 57 °C |

Each step lasted 30 s, about the length of the 28 s `PL1` window, so the 100 % line is burst power. A long load settles lower (17.5 W with shell loops), so the saving over minutes should be smaller than in this table.

At idle, a 50 % cap only saves 0.5 W (1.6 → 1.1 W).

## Measuring

- Power comes from the RAPL counters (`/sys/class/powercap/…/energy_uj`). Only root can read them, so a throwaway container does.
- Idle temperatures from before and after can't be compared: the cap was lifted the same day.

Files: [`cpu-frequency-cap.service`](cpu-frequency-cap.service), [`cap-bench-2026-10-17.csv`](cap-bench-2026-10-17.csv).
