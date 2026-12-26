#!/bin/bash
# Runs host-actions.sh on a temporary folder, with sudo, ssh, timeout, sleep and date replaced by small scripts.
# usage: test-host-actions.sh [script to test]
# Works in a new temporary folder and leaves it there.
set -u
HERE=$(cd "$(dirname "$0")/../host-actions" && pwd)
SCRIPT="${1:-$HERE/host-actions.sh}"
T=$(mktemp -d); export T DIR="$T/commands"; mkdir "$DIR" "$T/bin" "$T/run"
ok=0; ko=0

is() { # is <label> <expected> <got>
  if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "ok    $1"
  else ko=$((ko + 1)); echo "FAIL  $1: expected '$2', got '$3'"; fi
}
fake() { { echo '#!/bin/bash'; cat; } > "$T/bin/$1"; chmod +x "$T/bin/$1"; }

# shellcheck disable=SC2016 # written as is, expanded when the small scripts run
{
  fake sudo <<< 'echo "RUN sudo $*"; [ -z "${BROKEN:-}" ]'
  fake timeout <<< 'shift 3; exec "$@"'
  # BLOCKS=1: ssh hangs for ten minutes, and a power-off is pressed when it starts.
  fake ssh <<< 'echo "RUN ssh ${*: -2}"; [ -z "${BLOCKS:-}" ] || [ -e "$T/late" ] || { touch "$DIR/server-poweroff"; echo 600 > "$T/late"; }'
  fake date <<< 'echo $(( $(/bin/date +%s) + $(cat "$T/late" 2> /dev/null || echo 0) ))'
  # LATE=name: a second press arrives during the first pause.
  fake sleep <<< '[ -z "${LATE:-}" ] || [ -e "$T/pressed" ] || { touch "$T/pressed" "$DIR/$LATE"; }'
}
run() { env RUNTIME_DIRECTORY="$T/run" PC=admin@pc "$@" PATH="$T/bin:$PATH" /usr/bin/timeout 20 bash "$SCRIPT" 2>&1; }
ran() { grep RUN | xargs; }

is "an empty folder does nothing" "" "$(run)"

touch "$DIR/server-reboot"
is "a known name runs" "RUN sudo -n systemctl reboot" "$(run | ran)"
is "and the file is gone" 0 "$(find "$DIR" -type f | wc -l)"

touch "$DIR/format-disk"
is "an unknown name is refused" "REFUSED, not in the list: format-disk" "$(run)"

# shellcheck disable=SC2016 # this is the name of the file, nothing should run it
touch "$DIR/"'$(touch pwned); reboot' "$DIR/"$'x\nrunning: server-reboot'
is "a name with a command or a new line in it runs nothing and stays on one line" "2 lines, 2 refused, 0 pwned" \
  "$(cd "$T" && run > out; echo "$(wc -l < out) lines, $(grep -c ^REFUSED out) refused, $(find . -name pwned | wc -l) pwned")"

touch -d '10 minutes ago' "$DIR/server-poweroff"
is "an old press is ignored" "IGNORED," "$(run | cut -d' ' -f1)"

touch "$DIR/server-reboot"
is "a press during an action runs too" "RUN sudo -n systemctl reboot RUN ssh admin@pc hostname" "$(run LATE=pc-test | ran)"

touch -d '3 seconds ago' "$DIR/server-reboot"; touch "$DIR/pc-test"
is "the oldest press runs first" "RUN sudo -n systemctl reboot RUN ssh admin@pc hostname" "$(run | ran)"

mkdir "$DIR/aaa"; touch "$DIR/server-reboot"
is "a folder dropped there doesn't stop the buttons" "RUN sudo -n systemctl reboot" "$(run | ran)"

touch "$DIR/pc-test"
is "a power-off pressed ten minutes ago, behind a blocked action, is ignored" "RUN ssh admin@pc hostname" "$(run BLOCKS=1 | ran)"
mv "$T/late" "$T/late.done"

touch "$DIR/server-reboot"
is "an action that fails is reported" "FAILED, exit 1: server-reboot, exit 1" "$(run BROKEN=1 > "$T/out"; c=$?; echo "$(tail -n 1 "$T/out"), exit $c")"

# The container owns the parent folder: during the pause of "test" it swaps the folder for a link to another one.
mkdir "$T/home"; echo key > "$T/home/authorized_keys"; touch -d '3 seconds ago' "$DIR/test"; touch "$DIR/authorized_keys"
cp "$T/bin/sleep" "$T/sleep.before"
# shellcheck disable=SC2016 # expanded when the small script runs
fake sleep <<< '[ -L "$DIR" ] || { mv "$DIR" "$DIR.moved"; ln -s "$T/home" "$DIR"; }'
run > /dev/null
is "a folder swapped for a link: the files behind the link stay" key "$(cat "$T/home/authorized_keys")"
is "a folder that is a link from the start is refused" 2 "$(run > /dev/null; echo $?)"
mv "$DIR" "$T/link"; mv "$DIR.moved" "$DIR"; cp "$T/sleep.before" "$T/bin/sleep"

touch -d '3 seconds ago' "$DIR/pc-test"; chmod 000 "$DIR/pc-test"; echo text > "$DIR/pc-reboot"; touch "$DIR/server-reboot"
[ "$(id -u)" = 0 ] || is "a file that can't be read or isn't empty doesn't stop the buttons" "RUN sudo -n systemctl reboot" "$(run | ran)"
mv "$DIR/pc-test" "$DIR/pc-reboot" "$DIR/server-reboot" "$T/" 2> /dev/null

touch "$DIR/pc-test"
is "a PC action without PC fails" 1 "$(run PC= > /dev/null; echo $?)"
is "no folder given, nothing runs" 2 "$(run DIR= > /dev/null; echo $?)"

# What is published around the script has to match it.
names() { grep -oE '^    [a-z-]+\)' "$SCRIPT" | tr -d ' )' | sort; }
is "each button of home-assistant.yaml is in the list, and the other way round" "$(names)" \
  "$(grep -oE 'commands/[a-z-]+' "$HERE/home-assistant.yaml" | cut -d/ -f2 | sort)"
is "each command run with sudo is in sudoers.example, and no other" "$(grep -oE 'sudo -n systemctl [a-z -]+' "$SCRIPT" | cut -d' ' -f3- | sort -u)" \
  "$(grep -v '^#' "$HERE/sudoers.example" | grep -oE 'systemctl [a-z -]+' | sort -u)"
is "the path unit watches the folder of the settings" "$(sed -n 's/^DIR=//p' "$HERE/host-actions.conf.example")" \
  "$(sed -n 's/^PathChanged=//p' "$HERE/host-actions.path")"
is "the service has no start limit" 1 "$(grep -c '^StartLimitIntervalSec=0$' "$HERE/host-actions.service")"

echo "$ok passed, $ko failed"
[ "$ko" -eq 0 ]
