# Running a server with an AI agent

Claude Code (Anthropic) works on the server under the main user account. This page describes the setup up to 23 December 2026, with the agent running on a PC and reaching the server over SSH. Its notes go out of date, and some actions are too risky to leave to it.

## 1. Checking the agent's notes against the server

Every session starts with a 20-point check run on the server (disks, backups, DNS, time, services, failing jobs; the script isn't published). The result goes into the agent's context with one rule: if a note disagrees with the measurement, the note gets corrected.

- There are three verdicts: compliant, deviation and "could not measure".
- Each check was made to fail once first. That turned up a "server reachable" check that passed on any answer, even an answer saying it was unreachable.

## 2. Actions the tool refuses

In auto mode, a model inside Claude Code reviews the actions and blocks the ones it finds risky, sometimes even after they were asked for. This part comes with Claude Code. The model decides case by case and the user can approve an action it blocked. Anthropic's documentation says it [does not guarantee safety](https://code.claude.com/docs/en/permission-modes). Refused here in September and October 2026:

- shutdown/reboot, stopping a container or service
- uninstalling an app, applying a configuration without review
- partitioning, formatting
- recursive delete, deleting images / named archives / backup snapshots, image pruning
- TLS certificate changes, remote-access tunnel settings
- reading the system password file, handling credentials, writing to a secret store
- preparing SSH access to another computer
- running the update of the sensitive apps ("production deployment")

Since December 2026, custom hooks (not published) go further: a deletion is refused until a person has seen what goes and said yes.

After a refusal, the agent prepares a script with its own checks (backup copy, dry run when possible, exit on the first doubt) and a person runs it. The failed October update of the photo library was finished that way.

## 3. What stays with a person

- The agent never gets the `sudo` password. When a command needs it, the agent prepares a script that a person runs.
- None of this stops an intruder. The account is in the `docker` group, which amounts to root. That puts the three backups within reach, since they're on the same machine. An off-site copy that the server can't delete would protect the backups. There isn't one yet.
- Secrets live in owner-only files, never in scripts, and a script fails if its secret is missing. There was a counter-example: a watcher that queried Home Assistant without its token was refused, and reported "not ready yet", in green, indefinitely.
- Nothing is pushed to this repository before it passes gitleaks, a search for IP/MAC/e-mail patterns, a private word list and the values of the server's known secrets, commit messages included. Each check first has to catch a planted example. All of that runs on the server, before the push. The public workflow only runs the reusable part, [git-privacy-check](https://github.com/Reznov6896/git-privacy-check).

## 4. Where the agent was wrong

- It advised a 30 W power limit against the CPU heat. A bench showed the same 100 °C peak and a bit more throttling, so the limit was dropped ([thermal](../thermal/)).
- It blamed the nightly backups for the throttling. The backup jobs take 3 and 13 seconds, and the events came from the agent's own benches.

## 5. The switch

Two Home Assistant buttons cut and restore the agent's SSH access. They go through the same chain as the other buttons, which is published with its files in [host-actions](../host-actions/).

Cutting moves the agent's SSH key to a reserve file. `sshd` reads `authorized_keys` on every connection, so new SSH connections are refused at once. A session already open, a detached process or an installed job keeps running. The indicator shows online, offline (cut on purpose) or anomaly (key missing and no reserve). One SSH key is authorised on the server, none for root.

What testing found:

- `grep -v` exits non-zero when no line is left, so with a single key, cutting did nothing. The first probe also couldn't tell a deliberate cut from a fault.
- Asked to check by measurement that the button cut all its access, the agent answered no: it still held, on a PC, a Home Assistant API token that works without SSH, with which it could press "restore" itself. The token was revoked. The new one only exists on the server, so no SSH means no token.
- The switch covers SSH and nothing else.
