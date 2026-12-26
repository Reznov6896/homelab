#!/bin/bash
# Runs the actions that Home Assistant asks for by creating an empty file in a folder.
# Started by host-actions.path each time that folder changes. It takes no argument.
#
# Settings, in /etc/host-actions.conf (read by the service) or in the environment:
#   DIR  the folder where the files are dropped (required)
#   PC   user@host of the Windows PC, reached over SSH with a key (only for the pc-* actions)
#
# Exit codes: 0 everything asked for ran, was refused or was too old, 1 an action failed, 2 wrong usage.
set -u
[ $# -eq 0 ] && [ -n "${DIR:-}" ] || { echo "nothing was run: this script takes no argument and needs DIR" >&2; exit 2; }
# From here the folder is ".": the container could swap $DIR for a link to another folder of this user while an action runs.
cd -- "$DIR" && [ -w . ] || { echo "nothing was run: $DIR isn't a folder this user can write to" >&2; exit 2; }
[ "$(readlink /proc/self/cwd)" = "${DIR%/}" ] || { echo "nothing was run: $DIR goes through a link, give the real path" >&2; exit 2; }
MAX_AGE=120   # seconds: an older file is a leftover, or a press stuck behind an action that hung
TAKEN=${RUNTIME_DIRECTORY:-$(mktemp -d)}   # where the files go once read, systemd empties it when the service ends

# shellcheck disable=SC2329 # called through ACTION
pc_run() {
  [ -n "${PC:-}" ] || { echo "PC isn't set"; return 1; }
  timeout -k 5 60 ssh -o BatchMode=yes -o ConnectTimeout=10 "$PC" "$*"
}

# The whitelist. The name of the file picks a line, it never becomes part of a command.
pick() {
  case "$1" in
    test)            ACTION=(echo "the chain works") ;;
    server-reboot)   ACTION=(sudo -n systemctl reboot) ;;
    server-poweroff) ACTION=(sudo -n systemctl poweroff) ;;
    server-firmware) ACTION=(sudo -n systemctl reboot --firmware-setup) ;;
    pc-test)         ACTION=(pc_run hostname) ;;
    pc-shutdown)     ACTION=(pc_run shutdown /s /t 5) ;;
    pc-reboot)       ACTION=(pc_run shutdown /r /t 5) ;;
    pc-firmware)     ACTION=(pc_run shutdown /r /fw /t 5) ;;
    *) return 1 ;;
  esac
}

# The files waiting, oldest press first. One that isn't empty or can't be read isn't a press, and stays there.
waiting() { find . -maxdepth 1 -type f -empty -readable -printf '%T@ %p\0' | sort -zn | cut -zd' ' -f2-; }

failed=0; n=0
left=$(find . -maxdepth 1 -type f ! \( -empty -readable \) -printf x)
[ -z "$left" ] || { echo "LEFT THERE, not empty or not readable: ${#left}"; failed=1; }
# Look again after each round: systemd doesn't start the service for a press that comes in while it runs.
while mapfile -d '' -t FILES < <(waiting); [ "${#FILES[@]}" -gt 0 ]; do
  for FILE in "${FILES[@]}"; do
    n=$((n + 1))
    NAME=$(printf '%q' "${FILE##*/}")   # quoted, so that a name can't forge a line in the journal
    AGE=$(( $(date +%s) - $(stat -c %Y "$FILE" 2> /dev/null || echo 0) ))   # now, not when the script started
    mv -- "$FILE" "$TAKEN/$n" || exit 1   # before acting, so that a reboot can't replay it
    if [ "$AGE" -gt "$MAX_AGE" ]; then echo "IGNORED, ${AGE} s old: $NAME"; continue; fi
    pick "${FILE##*/}" || { echo "REFUSED, not in the list: $NAME"; continue; }
    echo "running: $NAME"
    sleep 5                             # the dashboard gets its answer before the power goes
    "${ACTION[@]}" || { echo "FAILED, exit $?: $NAME"; failed=1; }
  done
done
exit "$failed"
