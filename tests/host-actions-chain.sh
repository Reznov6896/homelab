#!/bin/bash
# The whole host-actions chain under a real systemd, in a throwaway container: an empty file created
# by root, as Home Assistant does, then the path unit, the service, the script and sudo.
# The last press is a real reboot, which ends the container. Needs Docker and internet access, takes a minute.
# usage: host-actions-chain.sh          (IMAGE=debian:13-slim for another system, RUN="docker run ..." to start it another way)
set -u
cd "$(dirname "$0")/.." || exit 1
NAME=${NAME:-host-actions-test}
read -ra RUN <<< "${RUN:-docker run --rm --name $NAME}"
ok=0; ko=0
is() { # is <label> <expected> <got>
  if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "ok    $1"
  else ko=$((ko + 1)); echo "FAIL  $1: expected '$2', got '$3'"; fi
}
in_it() { docker exec "$NAME" bash -c "$1"; }
wait_for() { # wait_for <seconds> <command run in the container>
  for _ in $(seq "$1"); do in_it "$2" > /dev/null 2>&1 && return 0; sleep 1; done; return 1
}

# shellcheck disable=SC2016 # expanded in the container
"${RUN[@]}" -d -v "$PWD/host-actions:/w:ro" -e container=docker --tmpfs /run --cap-add SYS_ADMIN \
  --security-opt writable-cgroups=true --security-opt seccomp=unconfined --security-opt apparmor=unconfined "${IMAGE:-ubuntu:26.04}" bash -c '
  apt-get -qq update && apt-get -qq install -y systemd sudo > /dev/null 2>&1
  D=/srv/homeassistant/config/commands
  useradd -m admin && mkdir -p "$D" && chown admin:admin "$D"
  install -m 755 /w/host-actions.sh /usr/local/bin/ && install -m 644 /w/host-actions.path /w/host-actions.service /etc/systemd/system/
  install -m 644 /w/host-actions.conf.example /etc/host-actions.conf && install -m 440 /w/sudoers.example /etc/sudoers.d/host-actions
  systemctl enable host-actions.path 2> /dev/null; exec /lib/systemd/systemd' > /dev/null || exit 1

D=/srv/homeassistant/config/commands
wait_for 120 'systemctl is-active host-actions.path' || { echo "systemd didn't start in the container, nothing was tested"; exit 1; }
said() { in_it 'journalctl -o cat -u host-actions.service'; }

is "sudoers.example is valid" 0 "$(in_it 'visudo -cf /etc/sudoers.d/host-actions > /dev/null; echo $?')"
for c in 'reboot' 'poweroff' 'reboot --firmware-setup'; do
  is "sudo allows systemctl $c" 0 "$(in_it "runuser -u admin -- sudo -n -l systemctl $c > /dev/null 2>&1; echo \$?")"
done
# Really run, and harmless if sudo let them through: `sudo -l` doesn't answer the same way in every sudo.
for c in 'status' 'is-system-running' 'reboot --help' ''; do
  is "sudo refuses systemctl $c" "nothing, exit 1" "$(in_it "runuser -u admin -- sudo -n systemctl $c 2> /dev/null | grep -c . | sed 's/^0$/nothing/' | tr -d '\n'; runuser -u admin -- sudo -n systemctl $c > /dev/null 2>&1; echo \", exit \$?\"")"
done

in_it "touch $D/test"
wait_for 20 "journalctl -o cat -u host-actions.service | grep -qx 'the chain works'"
is "a press goes through the whole chain" "the chain works" "$(said | grep -x 'the chain works')"
is "the file is gone" 0 "$(in_it "ls $D | wc -l")"

in_it "for i in 1 2 3 4 5 6 7 8; do touch $D/unknown-\$i; sleep 0.4; done; sleep 3"
is "8 presses in a row are all read" 8 "$(said | grep -c '^REFUSED')"
is "and the path unit is still active" active "$(in_it 'systemctl is-active host-actions.path')"

in_it "touch $D/server-reboot"
gone=no; for _ in $(seq 40); do docker inspect "$NAME" > /dev/null 2>&1 || { gone=yes; break; }; sleep 1; done
is "a reboot press reboots the machine" yes "$gone"

echo "$ok passed, $ko failed"
[ "$ko" -eq 0 ]
