#!/bin/bash
# Tests for updates/update-with-rollback.sh, with a real Docker, a local registry
# and a small app that converts its data on start, the way real ones do.
# usage: test-update-with-rollback.sh [script to test]
# Needs docker with Compose v2, curl and flock. Meant for a throwaway machine:
# it leaves stopped containers, images and a temporary folder behind.
set -u
SCRIPT=$(realpath "${1:-$(dirname "$0")/../updates/update-with-rollback.sh}")
T=$(mktemp -d); P="uwr$$"; REG=127.0.0.1:15917; IMG=$REG/$P; URL=http://127.0.0.1:18917/
export STATE_DIR="$T/state" TRIES=5 DELAY=1 MARGIN_GB=0
ok=0; ko=0; skipped=0
# Whatever stops this script, nothing keeps running. "app" restarts by itself otherwise.
trap 'docker ps -q --filter "name=^$P-" | xargs -r docker stop > /dev/null 2>&1' EXIT
is() { # is <label> <expected> <got>
  if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "ok    $1"
  else ko=$((ko + 1)); echo "FAIL  $1: expected '$2', got '$3'"; sed 's/^/      /' "$T/out"; fi
}

# --- the app: "publish 2 good" pushes version 2 under the same tag ----------
mkdir -p "$T/image" "$T/app/data" "$T/helper"
cat > "$T/image/app.sh" << 'APP'
#!/bin/sh
version=$(cat /version); kind=$(cat /kind)
[ -e /data/db ] || { echo 1 > /data/db; chmod 600 /data/db; ln -s nowhere /data/dangling; echo 1 > /volume/cache; }
[ "$(cat /data/db)" -le "$version" ] || { echo "the database is too recent for version $version"; exit 1; }
echo "$version" > /data/db; echo "$version" > /volume/cache; touch "/data/made by $version"
[ "$kind" != crash ] || { echo "version $version crashes"; exit 1; }
exec nc -lk -p 8080 -e /answer.sh
APP
cat > "$T/image/answer.sh" << 'APP'
#!/bin/sh
while read -r line && [ "${#line}" -gt 1 ]; do :; done
if [ "$(cat /kind)" = error ]; then text="database error"; else text="fine, version $(cat /version)"; fi
printf 'HTTP/1.0 200 OK\r\n\r\n%s\n' "$text"
APP
cat > "$T/image/Dockerfile" << 'APP'
FROM alpine
ARG VERSION KIND
COPY --chmod=755 app.sh answer.sh /
RUN echo $VERSION > /version && echo $KIND > /kind
CMD ["/app.sh"]
APP
cat > "$T/app/compose.yaml" << APP
name: $P
services:
  app:
    image: $IMG:latest
    init: true
    restart: always
    stop_grace_period: 1s
    ports: ["127.0.0.1:18917:8080"]
    volumes: ["./data:/data", "volume:/volume"]
volumes: { volume: }
APP
container() { docker compose -f "$T/app/compose.yaml" ps -aq; }
publish() { # publish <version> <kind> [image]
  # Building moves the local tag too. On a server only the registry moves.
  local img=${3:-$IMG} old=
  if docker tag "$img:latest" "$img:now" 2> /dev/null; then old=1; fi
  if ! { docker build -q --build-arg "VERSION=$1" --build-arg "KIND=$2" -t "$img:latest" "$T/image" && docker push -q "$img:latest"; } > /dev/null; then
    echo "can't publish version $1"; exit 1
  fi
  [ -z "$old" ] || docker tag "$img:now" "$img:latest"
}
version() { curl -s "$URL"; }
data() { docker run --rm -v "$1":/d:ro alpine sh -c 'cd /d && cat db cache 2> /dev/null; ls | grep made' | paste -sd' '; }
image() { docker image inspect -f '{{.Id}}' "$1"; }
run() { bash "$SCRIPT" "${MODE:-run}" "${CONF:-$T/apps.conf}" > "$T/out" 2>&1; code=$?; last=$(tail -n 1 "$T/out"); }

echo "app|$T/app/compose.yaml|$URL|200|$T/app/data,${P}_volume|fine" > "$T/apps.conf"; : > "$T/out"
docker run -d --name "$P-registry" -p "$REG:5000" registry:2 > /dev/null || exit 1
sleep 2; publish 1 good
docker compose -f "$T/app/compose.yaml" up -d 2> /dev/null; sleep 2
is "the app of the test runs" "fine, version 1" "$(version)"

# curl before 7.75 prints nothing for %{exitcode}
mkdir "$T/old"
# shellcheck disable=SC2016
printf '#!/bin/sh\nfor a; do case $a in *exitcode*) exit 0 ;; esac; done\nexec %s "$@"\n' "$(command -v curl)" > "$T/old/curl"
chmod +x "$T/old/curl"
PATH="$T/old:$PATH" run
is "an old curl is refused, nothing is run" "1 curl 7.75 or later is needed. Nothing was run" "$code $last"

# --- nothing to do, dry run -------------------------------------------------
before=$(container)
run; is "same image: up to date" "0 0 updated, 1 already up to date" "$code $last"
MODE=probe run; is "probe" "0 1 answering" "$code $last"
publish 2 crash
MODE=dry-run run; is "dry run: says it" "0 1 to update, 0 up to date" "$code $last"
is "dry run: the app wasn't touched" "$before fine, version 1" "$(container) $(version)"

# --- a new version that crashes after it converted the data -----------------
run; is "crash: not updated" "3 0 updated, 0 already up to date, not updated: app" "$code $last"
is "crash: the reason is in the output" yes "$(grep -q 'version 2 crashes' "$T/out" && echo yes)"
is "crash: the old version answers" "fine, version 1" "$(version)"
is "crash: the old data is back, folder" "1 made by 1" "$(data "$T/app/data")"
is "crash: the old data is back, volume" "1" "$(data "${P}_volume")"
is "crash: what version 2 wrote is kept aside" "2 made by 1 made by 2" "$(data "$(echo "$STATE_DIR"/data/app-*/1-refused)")"
before=$(container)
run; is "same refused version: left alone" "3 $before" "$code $(container)"
is "same refused version: said" 1 "$(grep -c 'already failed' "$T/out")"

# --- a good version, then one that answers 200 with an error ----------------
publish 3 good
run; is "good version: updated" "0 1 updated, 0 already up to date" "$code $last"
is "good version: it answers, data converted" "fine, version 3 3 made by 1 made by 3" "$(version) $(data "$T/app/data")"

# --- the image from before the last update keeps its name -------------------
rescue=$(image update-rollback/app:1)
run; is "nothing new: the rollback image is still the one from before the update" "0 $rescue" "$code $(image update-rollback/app:1)"
publish 4 error
MODE=dry-run run; is "dry run: the rollback image is still the one from before the update" "0 $rescue" "$code $(image update-rollback/app:1)"
is "dry run: the image that runs has a name of its own" "$(docker inspect -f '{{.Image}}' "$(container)")" "$(image update-rollback/app:running-1)"
run; is "200 with an error: rolled back" "3 fine, version 3 3 made by 1 made by 3" "$code $(version) $(data "$T/app/data")"

# --- no safety net, no update -----------------------------------------------
publish 5 good; before=$(container)
MARGIN_GB=9999999 run; is "disk too full: not stopped" "3 $before fine, version 3" "$code $(container) $(version)"
printf '#!/bin/sh\nexit 1\n' > "$T/helper/cp"
# shellcheck disable=SC2016 # expanded by the image
printf 'FROM alpine\nCOPY --chmod=755 cp /fake/cp\nENV PATH=/fake:$PATH\n' > "$T/helper/Dockerfile"
docker build -q -t "$P-helper" "$T/helper" > /dev/null
HELPER="$P-helper" run; is "data can't be copied: started again, old version" "3 fine, version 3" "$code $(version)"
echo "app|$T/app/compose.yaml|$URL|200|-|no such text" > "$T/wrong.conf"; before=$(container)
CONF="$T/wrong.conf" run; is "check that fails before the update: left alone" "1 0 updated, 0 already up to date, DOWN: app $before" "$code $last $(container)"

# --- a rollback that fails is an error, and the data copy is still there ----
publish 6 crash
# this cp works, except when there is something in /aside: only a rollback has
# shellcheck disable=SC2016 # expanded by the helper, not here
printf '#!/bin/sh\n[ -z "$(ls -A /aside)" ] && exec /bin/busybox cp "$@"\nexit 1\n' > "$T/helper/cp"
docker build -q -t "$P-helper" "$T/helper" > /dev/null
HELPER="$P-helper" run; is "rollback fails: the app is reported down" "1 0 updated, 0 already up to date, DOWN: app" "$code $last"
copy=$(sed -n 's/.*Data copy: \([^,]*\),.*/\1/p' "$T/out")
is "rollback fails: the copy named in the message has the data" "3 made by 1 made by 3" "$(data "${copy:-/nonexistent}/1")"

# --- "Going back by hand", with the commands of the page itself -------------
awk '/^## /{on = /Going back by hand/} on && /^```/{code = !code; next} on && code && !/^(image|data) /' "$(dirname "$0")/../updates/README.md" |
  sed -e "s|^copy=.*|copy=$copy|" -e "s|/srv/photos/compose.yaml|$T/app/compose.yaml|" -e "s|/srv/photos/db|$T/app/data|" \
    -e "s|photos_model-cache|${P}_volume|" -e "s|update-rollback/photos:|update-rollback/app:|" -e "s|ghcr.io/owner/photos:latest|$IMG:latest|" > "$T/by-hand.sh"
bash -eu "$T/by-hand.sh" > "$T/out" 2>&1; sleep 2
is "by hand: contents.txt says what goes where" "image update-rollback/app:1 = $IMG:latest data 1 = $T/app/data data 2 = ${P}_volume" "$(paste -sd' ' "$copy/contents.txt")"
is "by hand: the old version is back with its data" "fine, version 3 3 made by 1 made by 3 3" "$(version) $(data "$T/app/data") $(data "${P}_volume")"
run; is "by hand: the bad version isn't tried again" "3 1" "$code $(grep -c 'already failed' "$T/out")"

# --- the SSH session closes in the middle -----------------------------------
publish 7 good; : > "$STATE_DIR/interrupted"
bash "$SCRIPT" run "$T/apps.conf" > "$T/out" 2>&1 & pid=$!
for _ in $(seq 100); do [ ! -s "$STATE_DIR/interrupted" ] || break; sleep 0.1; done
kill -HUP "$pid"; wait "$pid"; code=$?
is "session closed: the update goes to its end" "0 fine, version 7" "$code $(version)"
: > "$STATE_DIR/interrupted"

# --- Ctrl-C while the app is stopped: the whole process group gets it, three times
publish 8 good; sed "s/^app|/second|/" "$T/apps.conf" | cat "$T/apps.conf" - > "$T/two.conf"
setsid env --default-signal=INT bash "$SCRIPT" run "$T/two.conf" > "$T/out" 2>&1 & pid=$!
for _ in $(seq 100); do [ ! -s "$STATE_DIR/interrupted" ] || break; sleep 0.1; done
for _ in 1 2 3; do kill -INT -- "-$pid"; sleep 0.2; done; wait "$pid"; code=$?
is "Ctrl-C: the app is finished, the next one isn't started" "3 fine, version 8 1 updated, 0 already up to date, stopped before the end of the list" "$code $(version) $(tail -1 "$T/out")"
is "Ctrl-C: nothing left to check" "" "$(cat "$STATE_DIR/interrupted")"
: > "$STATE_DIR/interrupted"

# --- Ctrl-C right after the download: the tag goes back to the version that runs
publish 9 good; mkdir "$T/bin"; real=$(command -v docker)
cat > "$T/bin/docker" << EOF
#!/bin/bash
"$real" "\$@"; code=\$?
if [[ " \$* " == *" pull -q "* && ! -e "$T/bin/done" ]]; then touch "$T/bin/done"; kill -INT -- -\$(cut -d' ' -f5 /proc/\$\$/stat); sleep 1; fi
exit \$code
EOF
chmod +x "$T/bin/docker"
PATH="$T/bin:$PATH" setsid env --default-signal=INT bash "$SCRIPT" run "$T/two.conf" > "$T/out" 2>&1; code=$?
is "Ctrl-C during the download: not updated, stops there" "3 fine, version 8 1" "$code $(version) $(grep -c 'download was stopped' "$T/out")"
docker compose -f "$T/app/compose.yaml" up -d 2> /dev/null; sleep 2
is "Ctrl-C during the download: compose up keeps the old version" "fine, version 8" "$(version)"

# --- the same Ctrl-C with `| tee`: it dies first, and the script writes to nobody
publish 9 crash
# shellcheck disable=SC2016 # expanded by the inner bash
setsid env --default-signal=INT bash -c 'bash "$0" run "$1" 2>&1 | tee "$2" > /dev/null' "$SCRIPT" "$T/apps.conf" "$T/out" & pid=$!
for _ in $(seq 100); do [ ! -s "$STATE_DIR/interrupted" ] || break; sleep 0.1; done
sleep 0.3   # sooner, Compose hasn't written anything yet and the bug doesn't show
kill -INT -- "-$pid"; wait "$pid"; flock "$STATE_DIR/.lock" true
is "Ctrl-C with tee: rolled back, nothing left to check" "fine, version 8 " "$(version) $(cat "$STATE_DIR/interrupted")"
: > "$STATE_DIR/interrupted"; docker compose -f "$T/app/compose.yaml" up -d 2> /dev/null; sleep 2

# --- the SSH session closes, with `| tee`: the log is cut, the update isn't
publish 9 crash; rm -f "$STATE_DIR/refused/app"
# shellcheck disable=SC2016 # expanded by the inner bash
setsid bash -c 'bash "$0" run "$1" 2>&1 | tee "$2" > /dev/null' "$SCRIPT" "$T/apps.conf" "$T/out" & pid=$!
for _ in $(seq 100); do [ ! -s "$STATE_DIR/interrupted" ] || break; sleep 0.1; done
sleep 0.3; kill -HUP -- "-$pid"; wait "$pid"; flock "$STATE_DIR/.lock" true
is "session closed with tee: rolled back, nothing left to check" "fine, version 8 1 " "$(version) $(cat "$STATE_DIR/refused/app" | wc -w) $(cat "$STATE_DIR/interrupted")"
: > "$STATE_DIR/interrupted"; docker compose -f "$T/app/compose.yaml" up -d 2> /dev/null; sleep 2

# --- two data sources that fit one by one, not together ---------------------
publish 9 good; root=(); [ "$(id -u)" = 0 ] || root=(sudo -n)
if mkdir "$T/small" && "${root[@]}" mount -t tmpfs -o size=200m,mode=777 tmpfs "$T/small" 2> /dev/null; then
  docker run --rm -v "$T/app/data":/a -v "${P}_volume":/b alpine sh -c 'for d in a b; do dd if=/dev/zero of=/$d/ballast bs=1M count=60 2> /dev/null; done'
  STATE_DIR="$T/small" run
  is "not enough room for all the data: not updated" "3 fine, version 8 1" "$code $(version) $(grep -c 'MB needed' "$T/out")"
  "${root[@]}" umount "$T/small"
else
  skipped=1; echo "skip  not enough room for all the data: mounting a small disk needs root or sudo without a password"
fi

# --- same settings, but the volume got another name in the compose file ------
publish 9 good; before=$(container); cp "$T/app/compose.yaml" "$T/compose.before"
sed -i "s/^volumes: .*/volumes: { volume: { name: $P-renamed } }/" "$T/app/compose.yaml"
docker volume create "$P-renamed" > /dev/null
run; is "volume renamed: left alone" "3 $before 1" "$code $(container) $(grep -c "uses the volume ${P}_volume" "$T/out")"
cp "$T/compose.before" "$T/app/compose.yaml"

# --- something of the project still runs after the stop ---------------------
left=$(docker compose -f "$T/app/compose.yaml" run -d app sleep 9999 2> /dev/null)
run; is "a container is left after the stop: not updated, started again" "3 fine, version 8 1" "$code $(version) $(grep -c 'still running after the stop' "$T/out")"
is "a container is left after the stop: nothing was copied" 0 "$(grep -c '^data' "$(find "$STATE_DIR"/data/app-*/contents.txt | tail -n 1)")"
docker stop -t 1 "$left" > /dev/null
run; is "once it's stopped: updated" "0 fine, version 9" "$code $(version)"

# --- an app with several services, a second compose file, unlisted data -----
mkdir -p "$T/two/data" "$T/two/cache" "$T/two/more"; URL2=http://127.0.0.1:18918/
cat > "$T/two/compose.yaml" << APP
name: $P-two
services:
  job:
    image: $IMG-job:latest
    command: sh -c 'echo "\$\$(cat /version)" >> /data/jobs'
    volumes: ["./data:/data"]
  web:
    image: $IMG-web:latest
    init: true
    environment: { SETTING: "\${SETTING:-none}" }
    ports: ["127.0.0.1:18918:8080"]
    volumes: ["./data:/data", "./cache:/volume", "/etc/hostname:/etc/machine:ro"]
    depends_on: { job: { condition: service_completed_successfully } }
  side:
    image: $IMG-job:latest
    init: true
    command: sleep 9999
    network_mode: service:web
  extra:
    image: $IMG-extra:latest
    init: true
    command: sleep 9999
APP
two() { docker compose --project-directory "$T/two" -f "$T/two/compose.yaml" "$@" 2> /dev/null; }
state() { two ps -a --format '{{.Service}} {{.ID}} {{.State}}' | sort | paste -sd' '; }
publish2() { publish "$1" "$2" "$IMG-web"; publish "$1" good "$IMG-job"; publish "$1" good "$IMG-extra"; }
list() { echo "two|${2:-$T/two/compose.yaml}|$URL2|200|$1|fine" > "$T/two.conf"; }
run2() { CONF="$T/two.conf" run; }
publish2 1 good; two up -d web side; sleep 2; publish2 2 crash

list "$T/two/data"; before=$(state)
run2; is "folder not in the data list: left alone" "3 $before" "$code $(state)"
is "folder not in the data list: named" 1 "$(grep -c "doesn't mention: $T/two/cache (/volume in web)\$" "$T/out")"
MODE=probe run2; is "folder not in the data list: probe says it too" "3 1 answering, can't be updated: two" "$code $last"
list -; run2; is "no data declared, but the app writes some: left alone" "3 $before" "$code $(state)"

list "$T/two/data,!$T/two/cache"
run2; is "finished job: rolled back with the app" "3 0 updated, 0 already up to date, not updated: two" "$code $last"
is "finished job: runs again in its old version, on the old data" "1 1" "$(paste -sd' ' "$T/two/data/jobs")"
publish2 3 good
run2; is "folder declared as not copied: updated" "0 1 updated, 0 already up to date fine, version 3" "$code $last $(curl -s "$URL2")"
is "folder declared as not copied: only the other one is in the copy" 1 "$(grep -c '^data' "$(find "$STATE_DIR"/data/two-*/contents.txt | tail -n 1)")"
is "a service never started isn't started" "job side web" "$(two ps -a --format '{{.Service}}' | sort | paste -sd' ')"

two up -d extra; two stop extra; publish2 4 good; before=$(state)
run2; is "service stopped on purpose: left alone" "3 $before 1" "$code $(state) $(grep -c 'its service extra is stopped' "$T/out")"
two up -d --no-deps extra

SETTING=other two up -d --no-deps web side; before=$(state)
run2; is "started with other settings: left alone" "3 $before 1" "$code $(state) $(grep -c "web doesn't run with the settings" "$T/out")"

printf 'services: { web: { volumes: ["./more:/more"] } }\n' > "$T/two/compose.override.yaml"
(cd "$T/two" && docker compose up -d --no-deps web side 2> /dev/null); before=$(state)
run2; is "override file not in the list: left alone" "3 $before 1" "$code $(state) $(grep -c 'started with other compose files' "$T/out")"
list "$T/two/data,$T/two/more,!$T/two/cache" "$T/two/compose.yaml,$T/two/compose.override.yaml"
run2; is "override file in the list: updated" "0 1 updated, 0 already up to date fine, version 4" "$code $last $(curl -s "$URL2")"
is "override file in the list: its folder is still mounted" 1 "$(docker inspect -f '{{range .Mounts}}{{println .Destination}}{{end}}' "$(two ps -q web)" | grep -c '^/more$')"

two stop; two -p "$P-other" up -d web; sleep 2; list "$T/two/data,!$T/two/cache"
run2; is "other project name: left alone, and said" "3 1" "$code $(grep -c 'another project name' "$T/out")"
two -p "$P-other" stop

# --- a database started with --profile, that never stops writing -----------
mkdir -p "$T/base/data" "$T/base/db"
cat > "$T/base/compose.yaml" << APP
name: $P-base
services:
  web:
    image: $IMG-front:latest
    init: true
    ports: ["127.0.0.1:18919:8080"]
    volumes: ["./data:/data", "./data:/volume"]
  db:
    image: $IMG-db:latest
    init: true
    profiles: [base]
    command: sh -c 'v=\$\$(cat /version); [ "\$\$(cat /data/db || echo 0)" -le \$\$v ] || touch "/data/too recent for \$\$v"; while sleep 0.1; do echo \$\$v > /data/db; done'
    volumes: ["./db:/data"]
APP
echo "base|$T/base/compose.yaml|http://127.0.0.1:18919/|200|$T/base/data,$T/base/db|fine" > "$T/base.conf"
publish 1 good "$IMG-front"; publish 1 good "$IMG-db"
docker compose -f "$T/base/compose.yaml" --profile base up -d 2> /dev/null; sleep 2
publish 2 crash "$IMG-front"; publish 2 good "$IMG-db"
CONF="$T/base.conf" run; is "service of a profile: rolled back" "3 1" "$code $(grep -c 'rolled back, image and data' "$T/out")"
is "service of a profile: the old version finds its own database" "db" "$(ls "$T/base/db")"

# --- refusals ---------------------------------------------------------------
echo "app was being updated" > "$STATE_DIR/interrupted"
run; is "after a run that was cut: refused" "1 1" "$code $(grep -c 'last run was cut' "$T/out")"
: > "$STATE_DIR/interrupted"
( flock 9; sleep 3 ) 9>> "$STATE_DIR/.lock" & sleep 1
run; is "another run in progress: refused" "1 1" "$code $(grep -c 'another run' "$T/out")"; wait
MODE=--help run; is "unknown mode: refused" 2 "$code"
for line in "app|/nonexistent|$URL|200|-|" "app|$T/app/compose.yaml|$URL|OK|-|" "app|$T/app/compose.yaml|$URL|200||" \
  "app|$T/app/compose.yaml|$URL|200|$T/nonexistent|" "app|$T/app/compose.yaml,/nonexistent|$URL|200|-|" "app|$T/app/compose.yaml|$URL|200|!|" "app|$T/app/compose.yaml|$URL|200|no_such_volume|" "" ; do
  echo "$line" > "$T/bad.conf"; CONF="$T/bad.conf" run; is "bad list refused: ${line#app|"$T"}" "2 1" "$code $(grep -c 'Nothing was run' "$T/out")"
done
is "the example file has six fields on every line" 0 "$(grep -v '^#' "$(dirname "$0")/../updates/apps.example.conf" | grep -v '^$' | awk -F'|' 'NF != 6' | wc -l)"

docker compose -f "$T/app/compose.yaml" stop 2> /dev/null
run; is "app already stopped: reported down" "1 0 updated, 0 already up to date, DOWN: app" "$code $last"
is "bash too old: said, nothing run" "1 1" "$(docker run --rm -v "$SCRIPT":/s:ro bash:4.3 bash /s run /s > "$T/out" 2>&1; echo $?) $(grep -c '^bash 4.4 or later is needed' "$T/out")"

docker stop "$P-registry" > /dev/null
echo "$ok passed, $ko failed, $skipped skipped"
[ "$ko" -eq 0 ]
