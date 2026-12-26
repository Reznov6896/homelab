# Home Assistant buttons that act on the host, without root in the container

Home Assistant runs in a container. Its dashboard has buttons to reboot or power off the server, reboot it into firmware setup, and act on Windows PCs. The container holds no SSH key, no sudo right and no Docker socket: all it can do is create an empty file in a folder, and a systemd unit on the host does the rest.

```text
dashboard button
  -> shell_command: touch /config/commands/<action>
  -> host-actions.path, which watches that folder
  -> host-actions.service, run as an ordinary user
  -> host-actions.sh: whitelist -> local command, or SSH to a PC
```

The files here are a general version of the chain in service on this server.

| File | Goes to |
| --- | --- |
| [`host-actions.sh`](host-actions.sh) | `/usr/local/bin/`, holds the list of actions |
| [`host-actions.path`](host-actions.path), [`host-actions.service`](host-actions.service) | `/etc/systemd/system/` |
| [`host-actions.conf.example`](host-actions.conf.example) | `/etc/host-actions.conf`, the folder and the PC |
| [`sudoers.example`](sudoers.example) | `/etc/sudoers.d/host-actions`, the three commands allowed without a password |
| [`home-assistant.yaml`](home-assistant.yaml) | the `shell_command` block of `configuration.yaml` |

## Installation

Replace `admin` (in `host-actions.service`, `sudoers.example` and the first command) with your user, and `/srv/homeassistant/config` (in `host-actions.path`, `host-actions.conf.example` and the commands) with the folder mounted as `/config` in Home Assistant. Then, from this folder:

```bash
sudo install -d -o admin -g admin /srv/homeassistant/config/commands
sudo install -m 755 host-actions.sh /usr/local/bin/
sudo install -m 644 host-actions.path host-actions.service /etc/systemd/system/
sudo install -m 644 host-actions.conf.example /etc/host-actions.conf
sudo visudo -cf sudoers.example && sudo install -m 440 sudoers.example /etc/sudoers.d/host-actions
sudo systemctl daemon-reload && sudo systemctl enable --now host-actions.path
```

Try it without powering anything off, then add the `shell_command` block and restart Home Assistant:

```bash
sudo touch /srv/homeassistant/config/commands/test
journalctl -u host-actions.service -n 5      # "the chain works", after 5 s
```

For the PC actions, the user of the service needs an SSH key accepted by the PC (`pc-test` checks it). On Windows that's the OpenSSH server, with the key of an administrator for `pc-firmware`.

To add an action, add a line to the list in `host-actions.sh` and a `touch` in Home Assistant. If it needs `sudo`, add the exact command to the sudoers file.

## Guards

1. Only the names in the list run. The name picks a line and never becomes part of a command, and the content of the file is never read.
2. The file is taken out of the folder before the action, so a power-off can't repeat itself at the next boot.
3. A file older than 120 s when its turn comes is ignored: a leftover from a crash, or a power-off pressed behind an action that hangs. A remote command is cut after 60 s.
4. Only empty files count. The script stays in the folder it opened, so the container can't swap that folder for a link and have it take files elsewhere.
5. The sudoers file allows three exact commands. A rule for `systemctl` with any argument would amount to root.
6. `test` and `pc-test` exercise the whole chain without powering anything off.

## Presses that got lost

- Burst of presses. A remote's "hold" event repeats every 0.8 s. Five starts in 10 s hit systemd's default start limit: the service went to `start-limit-hit` and the `.path` unit failed with it, so every machine button stayed dead until `systemctl reset-failed`. Fix: `StartLimitIntervalSec=0` on the service, and `mode: single` on the Home Assistant automations.
- Presses during an action. systemd doesn't start the service again for a file dropped while it is still running. 10 presses were lost that way between 8 October and 4 November and found hours later, too old to run. The script now looks at the folder again until it is empty. A press that lands between the last look and the end of the service waits for the next one, and is ignored if that comes more than 120 s later.

## Tests

[`test-host-actions.sh`](../tests/test-host-actions.sh) runs the script on every push, with `sudo` and `ssh` replaced. [`host-actions-chain.sh`](../tests/host-actions-chain.sh) installs these files in a container with a real systemd, and goes from the empty file to the reboot of that container. The PC actions were only tried with the version in service.

The same chain carries the switch that cuts the AI agent's access to the server (see [ai-under-control](../ai-under-control/)).
