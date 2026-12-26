#!/bin/bash
# Runs updates/update-with-rollback.sh on four real apps, from an old published
# version to the current one, and checks that their data went through.
# Uptime Kuma goes from 1 to 2, which converts its database. Its health check
# asks for something only version 1 has, so that one has to be rolled back.
# usage: real-apps.sh
# Run by hand, it downloads about 1 GB. Needs docker with Compose v2, curl, jq.
# Meant for a throwaway machine, like test-update-with-rollback.sh.
set -u
SCRIPT=$(realpath "$(dirname "$0")/../updates/update-with-rollback.sh")
T=$(mktemp -d); H=http://127.0.0.1
export STATE_DIR="$T/state" TRIES=30 DELAY=3 MARGIN_GB=1
ok=0; ko=0
is() { # is <label> <expected> <got>
  if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "ok    $1"
  else ko=$((ko + 1)); echo "FAIL  $1: expected '$2', got '$3'"; fi
}
wait_for() { for _ in $(seq 60); do ! curl -sf -o /dev/null "$1" || return 0; sleep 2; done; echo "no answer from $1"; exit 1; }
version() { docker inspect -f '{{.Image}}' "real-$1"; }

# app <name> <image> <old tag> <tag it follows> <ports> <volumes> [environment]
app() {
  mkdir -p "$T/$1/data"
  cat > "$T/$1/compose.yaml" << APP
name: real-$1
services:
  $1:
    image: $2:$4
    container_name: real-$1
    ports: ["127.0.0.1:$5"]
    volumes: [$6]
    environment: {${7:-}}
APP
  # On a server the old image has the name of the tag, until the next pull.
  { docker pull -q "$2:$3" && docker tag "$2:$3" "$2:$4"; } > /dev/null || { echo "no image $2:$3"; exit 1; }
  docker compose -f "$T/$1/compose.yaml" up -d --pull never 2> /dev/null || exit 1
}

# --- old versions, each with something in it ---------------------------------
mkdir -p "$T/adguard/data"
cat > "$T/adguard/data/AdGuardHome.yaml" << 'APP'
http: {address: 0.0.0.0:18053}
users: []
dns: {bind_hosts: [127.0.0.1], port: 53, upstream_dns: [127.0.0.1:1], bootstrap_dns: [127.0.0.1:1]}
filtering: {rewrites: [{domain: kept.test, answer: 9.9.9.9}]}
schema_version: 28
APP
app adguard adguard/adguardhome v0.107.52 latest 18931:18053 ./data:/opt/adguardhome/conf
app flatnotes dullage/flatnotes v5.0.0 latest 18932:8080 ./data:/data 'FLATNOTES_AUTH_TYPE: none'
# Its image makes a nameless volume for /music when nothing is mounted there, and the script would leave it alone.
app navidrome deluan/navidrome 0.53.3 latest 18933:4533 './data:/data, ./music:/music:ro' 'ND_DEVAUTOCREATEADMINPASSWORD: throwaway, ND_SCANSCHEDULE: "0"'
app kuma louislam/uptime-kuma 1.23.16 2-slim 18934:3001 ./data:/app/data

wait_for $H:18931/control/status; wait_for $H:18932/health; wait_for $H:18933/ping; wait_for $H:18934/
curl -sf -o /dev/null -H 'Content-Type: application/json' -d '{"title":"kept","content":"still here"}' $H:18932/api/notes
login() { curl -s -H 'Content-Type: application/json' -d '{"username":"admin","password":"throwaway"}' $H:18933/auth/login | jq -r .token; }
curl -sf -o /dev/null -H 'Content-Type: application/json' -H "x-nd-authorization: Bearer $(login)" -d '{"name":"kept"}' $H:18933/api/playlist
sleep 5
declare -A before
for a in adguard flatnotes navidrome kuma; do before[$a]=$(version "$a"); done

# --- the update --------------------------------------------------------------
cat > "$T/apps.conf" << APP
adguard|$T/adguard/compose.yaml|$H:18931/control/status|200|$T/adguard/data|"version"
flatnotes|$T/flatnotes/compose.yaml|$H:18932/health|200|$T/flatnotes/data|OK
navidrome|$T/navidrome/compose.yaml|$H:18933/ping|200|$T/navidrome/data|
kuma|$T/kuma/compose.yaml|$H:18934/|200|$T/kuma/data|index-B_z9mVlf.js
APP
bash "$SCRIPT" run "$T/apps.conf"; code=$?

is "the run says that an app kept its version" 3 "$code"
for a in adguard flatnotes navidrome; do
  if [ "$(version $a)" != "${before[$a]}" ]; then now=new; else now=old; fi
  is "$a runs its new version" new "$now"
done
is "AdGuard Home kept its rewrite" 9.9.9.9 "$(curl -s $H:18931/control/rewrite/list | jq -r '.[] | select(.domain == "kept.test").answer')"
is "Flatnotes kept its note" "still here" "$(curl -s $H:18932/api/notes/kept | jq -r .content)"
is "Navidrome kept its user and its playlist" kept "$(curl -s -H "x-nd-authorization: Bearer $(login)" $H:18933/api/playlist | jq -r '.[].name')"
is "Uptime Kuma runs its old version again" "${before[kuma]}" "$(version kuma)"
# Version 2 leaves its own table in the database it converts.
is "version 2 had converted the database" 1 "$(cat "$STATE_DIR"/data/kuma-*/1-refused/kuma.db* | grep -c -m1 -a knex_migrations)"
is "and the database of version 1 is back" 0 "$(cat "$T"/kuma/data/kuma.db* | grep -c -m1 -a knex_migrations)"
is "Uptime Kuma answers" 200 "$(curl -sL -o /dev/null -w '%{http_code}' $H:18934/)"

echo "$ok passed, $ko failed"
[ "$ko" -eq 0 ]
