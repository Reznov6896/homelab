# Scheduled jobs that report their state

63 jobs and services on 23 Dec 2026 (42 on 17 Oct): backups, disk checks, updates, media housekeeping. By default a failed cron job goes unnoticed: cron only mails its output, and only if the machine can send mail. Here each job reports its own state, and a daily check looks for jobs missing from the lists.

This folder has the wrapper and its state library. The catalogue, the Home Assistant page and the daily check are written for this server, so they're only described.

## Wrapper

Jobs are launched through a wrapper (43 of the 44 crontab lines; the last one only starts the SMART self-tests):

```text
0 8 * * *  /usr/local/bin/run-and-report.sh disk-watch /usr/local/bin/disk-watch.sh
```

Both paths are complete because cron runs with a short `PATH`.

[`run-and-report.sh`](run-and-report.sh) runs the command, measures its duration, captures the exit code and the last non-empty line of the output (what follows a progress bar included), and writes them to a state file. The exit code is kept, and stdout and stderr go back where they were headed, once the job has ended. The last output of each job stays in the state folder. If it can't be captured, the job still runs.

[`lib-job-state.sh`](lib-job-state.sh) writes the state under a lock, atomically (several jobs can finish in the same second), and maps the exit code:

| Code | State | Meaning |
| --- | --- | --- |
| 0 | ok | the job did its work |
| 3 | warning | "ran and found something" (hot disk, drift), **declared jobs only** |
| anything else | failed | the job failed |

The list of jobs allowed to return a warning is explicit: a global "3 = warning" would silently repaint a real failure of another job.

A catalogue gives each job a title, schedule, family (system, network, media, disks, backups and others) and a lateness tolerance. A job that has not reported within its tolerance turns red. A job never seen is "unknown".

## In Home Assistant

The state file becomes a Home Assistant sensor; a "Jobs" page shows each job by family with its indicator. Two Telegram alerts:

- a job in error;
- a job that wasn't there before.

A job that keeps failing sends one message.

## Consistency check

Three lists describe the same jobs: the crontab (what runs), the catalogue (what Home Assistant shows) and a calendar (what a human reads). A daily check cross-references them:

1. every catalogue job is launched by something;
2. every cron job is in the catalogue;
3. every fixed-time job has its calendar event;
4. every calendar event matches a job;
5. the label "every day at 08:00" matches the cron expression.

## Outside cron

- Long-running services (Bluetooth bridge, Matter server, fail2ban…) are probed every 10 min and appear as jobs. In-house bridges are judged on the content of their answer, not on the `200`.
- Memory: when the kernel OOM-kills a process, the container stays "running" and nothing lights up. A probe counts OOM kills over 24 h, including the rotated kernel log (otherwise a kill rotated into the weekly archive became invisible).
- Uptime Kuma monitors the apps (62 active monitors on 23 Dec 2026); a probe checks Kuma itself through the age of its last heartbeat in its database, since a frozen Kuma can keep serving its page. Kuma runs on the server it watches, so it can't see a full outage: since 22 Dec 2026 a separate device on the network checks the server every minute and sends a Telegram message after 10 minutes of silence.

## Rules from incidents

- Each new check is first made to fail on purpose.
- The photo library answered while some videos were never processed. Its probe now measures the backlog, not the HTTP code.
- After the jobs moved from the previous server to this NAS, 28 of them had no alert: the automation was still triggered by the old sensor. Alerts are now checked by the entity that triggers them.
- "Could not measure" is displayed as such, and the wrapper says on stderr when it couldn't write a state.

## Setup

Needs `bash`, `jq` and `flock`. Keep both files in the same folder. The state goes to `~/job-state`, or to `STATE_DIR` if it's set. `WARNING_KEYS` lists the jobs allowed to return a warning, separated by spaces. It's empty by default. Create the state file before the first run, e.g. `mkdir -p ~/job-state && echo '{"jobs":{}}' > ~/job-state/state.json`. `write_state` never creates it: without it, the job still runs and keeps its exit code, and stderr says that nothing was recorded. The state folder must belong to the user who runs the job, or the script refuses to write in it. Without that rule, another user could plant a symlink there and have root overwrite any file. Jobs in root's crontab need a second folder that only root can write (the default there is `/root/job-state`), read as a second state file. [Tests](../tests/test-run-and-report.sh).
