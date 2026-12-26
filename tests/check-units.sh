#!/bin/bash
# Every published systemd unit has to load. A missing binary is fine, it isn't installed here.
# usage: check-units.sh [folder]
set -u
cd "$(dirname "$0")/.." || exit 1
command -v systemd-analyze > /dev/null || { echo "systemd-analyze is missing, nothing was checked"; exit 1; }

# What systemd says about one unit. Only systemd's own units are loaded next to it, not the ones of this machine.
problems() {
  SYSTEMD_UNIT_PATH=/usr/lib/systemd/system systemd-analyze verify --man=no "$1" 2>&1 |
    grep -vE 'is not executable: No such file or directory$'
}

# Broken on purpose: if this one passes, the check is worth nothing.
[ -n "$(problems tests/broken/broken.service)" ] || { echo "a broken unit goes unnoticed, nothing was checked"; exit 1; }

bad=0; n=0
while IFS= read -r unit; do
  n=$((n + 1))
  out=$(problems "$unit")
  if [ -n "$out" ]; then echo "$unit"; echo "$out"; bad=$((bad + 1)); fi
done < <(find "${1:-.}" \( -name '*.service' -o -name '*.path' \) -not -path './.git/*' -not -path './tests/broken/*')
echo "$n units read, $bad with a problem"
[ "$n" -gt 0 ] && [ "$bad" -eq 0 ]
