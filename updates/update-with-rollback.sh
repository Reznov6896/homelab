#!/bin/bash
# ============================================================================
#  update-with-rollback.sh - update Docker Compose apps, and go back to the old
#  image AND the old data when the new version doesn't answer.
# ============================================================================
#  usage:  update-with-rollback.sh run|dry-run|probe <apps.conf>
#
#    run      update the apps of the file, one at a time
#    dry-run  download the new images and say what would change, stop nothing
#    probe    check that each app answers and can be updated, change nothing
#
#  The apps, their health check and their data are listed in a file, see
#  apps.example.conf. Settings (environment):
#    STATE_DIR     data copies and list of refused versions  (~/app-updates)
#    MARGIN_GB     room to leave on the disks                           (10)
#    TRIES, DELAY  health check: number of tries, seconds between them  (15, 10)
#    HELPER        image used to copy the data as root              (alpine)
#
#  An app is left alone, and the reason printed, when Compose would not start it
#  again the way it runs now (other compose files, changed settings), when it
#  writes somewhere its data list doesn't mention, or when a service is stopped.
#
#  Nothing is deleted. The image from before the last update stays under the name
#  update-rollback/<app>, and the data copies pile up in STATE_DIR/data until you
#  remove them.
#
#  Exit codes: 0 all good - 1 an app is down, or the run could not start -
#  2 wrong usage - 3 every app runs, but at least one was not updated, or Ctrl-C.
#  The last line printed is the verdict.
#
#  Needs bash 4.4 or later, docker with Compose v2, curl 7.75 or later, flock
#  and setsid.
# ============================================================================
set -u

if ((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1] < 404)); then
  echo "bash 4.4 or later is needed, this is $BASH_VERSION. Nothing was run" >&2; exit 1
fi
# an older curl has no %{exitcode}: every app would be reported down
if ! curl -s -o /dev/null -w '%{exitcode}' file:///dev/null 2> /dev/null | grep -qx 0; then
  echo "curl 7.75 or later is needed. Nothing was run" >&2; exit 1
fi
MODE="${1:-}"; CONF="${2:-}"
case "$MODE" in run | dry-run | probe) ;; *) MODE= ;; esac
if [ $# -ne 2 ] || [ -z "$MODE" ] || [ ! -r "$CONF" ]; then
  echo "usage: $0 run|dry-run|probe <apps.conf>, nothing was run" >&2; exit 2
fi

STATE_DIR="${STATE_DIR:-$HOME/app-updates}"
MARGIN_GB="${MARGIN_GB:-10}"; TRIES="${TRIES:-15}"; DELAY="${DELAY:-10}"; HELPER="${HELPER:-alpine}"
[[ "$MARGIN_GB $TRIES $DELAY" =~ ^(0|[1-9][0-9]*)\ ([2-9]|[1-9][0-9]+)\ [0-9]+(\.[0-9]+)?$ ]] ||
  { echo "MARGIN_GB, TRIES (2 or more) and DELAY must be plain numbers, not '$MARGIN_GB', '$TRIES', '$DELAY'. Nothing was run" >&2; exit 2; }
STAMP=$(date +%Y%m%d-%H%M%S)
NET=update-rollback   # local name given to the images kept for a rollback

updated=0; same=0; kept=""; down=""; cut=""; hold=""
say() { echo "$(date '+%F %T')  $*"; }
keep() { say "$name keeps its version: $1"; kept="$kept $name"; }
broken() { say "$name IS DOWN: $1"; down="$down $name"; }
# shellcheck disable=SC2032 # xargs only reads
docker() { # a Ctrl-C reaches every command started from the terminal. Not these, while an app is stopped
  if [ -n "$hold" ]; then setsid docker "$@"; else command docker "$@"; fi
}
dc() { # docker compose, with the files of the list in the same order
  local files f args=()
  IFS=, read -ra files <<< "$file"
  for f in "${files[@]}"; do args+=(-f "$f"); done
  docker compose --project-directory "$(dirname "${files[0]}")" "${args[@]}" "$@"
}

# --- the list of apps, read and checked before anything is touched ----------
APPS=(); seen=" "; n=0
bad() { echo "$CONF, line $n: $1. Nothing was run" >&2; exit 2; }
while IFS= read -r line || [ -n "$line" ]; do
  n=$((n + 1))
  case "$line" in "" | "#"*) continue ;; esac
  IFS='|' read -r name file url codes data text <<< "$line"
  [[ "$name" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || bad "the name '$name' needs lowercase letters, digits, - or _"
  case "$seen" in *" $name "*) bad "$name is there twice" ;; esac
  seen="$seen$name "
  IFS=, read -ra files <<< "$file"
  [ ${#files[@]} -gt 0 ] || bad "no compose file given"
  for f in "${files[@]}"; do [ -f "$f" ] || bad "no compose file at '$f'"; done
  [[ "$url" =~ ^https?:// ]] || bad "'$url' is not a URL"
  [[ "$codes" =~ ^[0-9]{3}(,[0-9]{3})*$ ]] || bad "'$codes' is not a list of HTTP codes"
  [ -n "$data" ] || bad "no data given, write - if $name has none"
  if [ "$data" != - ]; then
    IFS=, read -ra sources <<< "$data"
    for s in "${sources[@]}"; do
      case "$s" in
        "!"/*)   # not copied, on purpose. Inside a folder of the list, it would be
          for f in "${sources[@]}"; do
            [[ "$f" != /* || "$(realpath -m -- "${s#!}")/" != "$(realpath -m -- "$f")/"* ]] || bad "'$s' is inside '$f', which is copied whole"
          done ;;
        "!"?*) ;;
        /*) [ -d "$s" ] || bad "no folder at '$s'" ;;
        *) docker volume inspect "$s" > /dev/null 2>&1 || bad "'$s' is neither a full path nor a Docker volume" ;;
      esac
    done
  fi
  APPS+=("$line")
done < "$CONF"
[ ${#APPS[@]} -gt 0 ] || { echo "$CONF lists no app. Nothing was run" >&2; exit 2; }

# --- health -----------------------------------------------------------------
# One try: HTTP code (redirects followed) and, if given, a text in the answer.
# -k: the certificate isn't checked, many apps at home have their own.
answers() {
  local out last
  out=$(curl -skL -m 8 -w '\n%{http_code} %{exitcode}' "$url" | tr -d '\0'); last=${out##*$'\n'}
  # An answer cut halfway has a good code too: curl must have ended well.
  [ "${last#* }" = 0 ] && [[ ",$codes," == *",${last% *},"* && "${out%$'\n'*}" == *"$text"* ]]
}
services() { dc ps --services --status running 2> /dev/null | sort; }
# shellcheck disable=SC2033
restarts() { dc ps -aq | xargs -r docker inspect -f '{{.RestartCount}}' | paste -sd' '; }

# Two good tries in a row, with every service up and no restart in between:
# an app that crashes in a loop can answer once between two crashes.
healthy() {
  local good=0 before='' now i
  for i in $(seq "$TRIES"); do
    [ "$i" = 1 ] || sleep "$DELAY"
    now=$(restarts)
    if [ "$now" != "$before" ]; then good=0; before=$now; fi
    if [ -z "$(comm -23 <(echo "$wanted") <(services))" ] && answers; then good=$((good + 1)); else good=0; fi
    [ "$good" -lt 2 ] || return 0
  done
  return 1
}

# --- data -------------------------------------------------------------------
# copy <from> <to> [aside]: folders or volumes, as root in a container. What <to>
# holds is moved to [aside] first. Then both sides are listed (owner, mode,
# checksum) and compared.
copy() {
  docker run --rm -i -v "$1":/from:ro -v "$2":/to -v "${3:-$2}":/aside "$HELPER" sh -s << 'IN_CONTAINER'
    list() { cd "$1" && find . -exec stat -c '%n %u %g %a %F' {} + | sort && find . -type f -exec sha256sum {} + | sort; }
    if [ -n "$(ls -A /to)" ]; then
      find /to -mindepth 1 -maxdepth 1 -exec mv {} /aside/ \; && [ -z "$(ls -A /to)" ] || exit 1
    fi
    cp -a /from/. /to/ || exit 1
    list /from > /tmp/a && list /to > /tmp/b && [ -s /tmp/a ] && cmp /tmp/a /tmp/b
IN_CONTAINER
}
# room <folder or volume>...: twice the size of all of them must be free, because
# a rollback also puts aside what the new version wrote.
room() {
  local s n=0 mounts=()
  for s in "$@"; do
    [[ "$s" != "!"* ]] || continue
    n=$((n + 1)); mounts+=(-v "$s:/from/$n:ro")
  done
  [ "$n" -gt 0 ] || return 0
  docker run --rm -i "${mounts[@]}" -v "$COPY":/to:ro -e MARGIN_KB=$((MARGIN_GB * 1048576)) "$HELPER" sh -s << 'IN_CONTAINER'
    need=$(($(du -sk /from | cut -f1) * 2)); free=$(df -Pk /to | awk 'NR==2 {print $4}')
    [ "$free" -gt $((need + MARGIN_KB)) ] || { echo "$((need / 1024)) MB needed, $((free / 1024)) MB free" >&2; exit 1; }
IN_CONTAINER
}
data_do() { # data_do save|restore
  local i=0 s
  [ "$data" != - ] || return 0
  IFS=, read -ra sources <<< "$data"
  if [ "$1" = save ]; then room "${sources[@]}" || return 1; fi
  for s in "${sources[@]}"; do
    [[ "$s" != "!"* ]] || continue
    i=$((i + 1))
    if [ "$1" = save ]; then mkdir -p "$COPY/$i" && copy "$s" "$COPY/$i" && echo "data $i = $s" >> "$COPY/contents.txt" || return 1
    else mkdir -p "$COPY/$i-refused" && copy "$COPY/$i" "$s" "$COPY/$i-refused" || return 1; fi
  done
}

# --- images -----------------------------------------------------------------
# OLD[reference] = image that runs now. A rollback gives it its name back.
declare -A OLD
refs() { printf '%s\n' "${!OLD[@]}" | sort; }
images_kept() {
  local ref i=0
  for ref in $(refs); do i=$((i + 1)); [[ "$ref" == *@* ]] || echo "image $NET/$name:$i = $ref"; done
}
set_aside() { # set_aside <prefix of the tag>. Fixed names, so the next run replaces them.
  local ref i=0
  for ref in $(refs); do i=$((i + 1)); docker tag "${OLD[$ref]}" "$NET/$name:$1$i" || return 1; done
}
old_images_back() {
  local ref
  for ref in "${!OLD[@]}"; do
    [[ "$ref" == *@* ]] || docker tag "${OLD[$ref]}" "$ref" || return 1   # a digest never moves
  done
}
# Stopped by name: without names, Compose forgets the services of a profile. Then
# Docker is asked, because a copy made while something still writes is worthless.
stop_app() {
  local left
  dc stop "${SERVICES[@]}" && left=$(docker ps --filter "label=com.docker.compose.project=$project" --format '{{.Names}}') || return 1
  [ -z "$left" ] || { say "$name: still running after the stop: ${left//$'\n'/ }"; return 1; }
}
start_app() { dc up -d --pull never --no-deps "${SERVICES[@]}"; }   # no service that wasn't there before
image_room() { # room for the download? Unknown counts as no.
  local free need=0 size ref
  free=$(df -Pk "$(docker info -f '{{.DockerRootDir}}')" 2> /dev/null | awk 'NR==2 {print $4}')
  for ref in "${!OLD[@]}"; do
    size=$(docker image inspect -f '{{.Size}}' "${OLD[$ref]}") || return 1
    need=$((need + size / 1024))
  done
  [ -n "$free" ] && [ "$free" -gt $((need + MARGIN_GB * 1048576)) ]
}

# --- can this app be updated safely? ----------------------------------------
label() { docker inspect -f "{{index .Config.Labels \"com.docker.compose.$2\"}}" "$1"; }
paths() { tr , '\n' | grep . | while IFS= read -r f; do realpath -m -- "$f"; done; }
running() { # sets wanted, the services that run now
  wanted=$(services)
  [ -z "$wanted" ] || return 0
  docker ps --format '{{.Label "com.docker.compose.project.config_files"}}' | paths | grep -qxF -- "$(paths <<< "${file%%,*}")" || return 1
  keep "it runs under another project name than the one in its compose file"; return 2
}
listed() { # listed <folder or volume>: is it in the data list, or inside a folder of the list?
  local s
  [ ! -S "$1" ] || return 0   # a socket holds no data
  IFS=, read -ra sources <<< "$data"
  for s in "${sources[@]}"; do
    s=${s#!}
    [ "$s" != "$1" ] || return 0
    [[ "$1" != /* || "$s" != /* || "$(realpath -m -- "$1")/" != "$(realpath -m -- "$s")/"* ]] || return 0
  done
  return 1
}
# Fills SERVICES with what to update and start, OLD with the images. Stopped
# containers count too: "up" would start them again, in their new version.
updatable() {
  local c s files hashes volumes ref id from at config jobs stopped="" missing=""
  SERVICES=(); OLD=()
  hashes=$(dc config --hash '*') || { keep "its compose file can't be read"; return 1; }
  config=$(dc config)
  volumes=$(sed -n '/^volumes:/,/^[^ ]/s/^    name: //p' <<< "$config")
  # The jobs: services that another one waits for until they have finished.
  jobs=$(grep -B1 'condition: service_completed_successfully' <<< "$config" | sed -n 's/^ *\([^ ]*\):$/\1/p')
  for c in $(dc ps -aq); do
    [ "$(label "$c" oneoff)" != True ] || continue   # left by "docker compose run"
    files=$(label "$c" project.config_files); s=$(label "$c" service)
    # Fewer files is fine: Compose doesn't touch a container that a new file leaves unchanged.
    ! paths <<< "$files" | grep -qvxF -- "$(paths <<< "$file")" ||
      { keep "it was started with other compose files than those of the list: $files"; return 1; }
    # Compose recreates a container when this hash changes: volumes, ports, variables...
    # With "network_mode: service:x" it always differs here, so ask Compose itself.
    grep -qxF -- "$s $(label "$c" config-hash)" <<< "$hashes" ||
      dc --dry-run up -d --pull never --no-deps "$s" 2>&1 | grep -q ' Running' ||
      { keep "$s doesn't run with the settings of its compose file, run docker compose up -d by hand first"; return 1; }
    project=$(label "$c" project)
    ref=$(docker inspect -f '{{.Config.Image}}' "$c"); id=$(docker inspect -f '{{.Image}}' "$c")
    [ "${OLD[$ref]:-$id}" = "$id" ] || { keep "it has containers from two versions of $ref"; return 1; }
    OLD[$ref]=$id
    [[ " ${SERVICES[*]} " == *" $s "* ]] || SERVICES+=("$s")
    [ "$(docker inspect -f '{{.State.Running}}' "$c")" = true ] || stopped="$stopped $s"
    while IFS='|' read -r from at; do
      [[ "$from" == /* || "$from" =~ ^([0-9a-f]{64})?$ ]] || grep -qxF -- "$from" <<< "$volumes" ||
        { keep "$s uses the volume $from, which its compose file doesn't name any more"; return 1; }
      [ -z "$from" ] || listed "$from" || [[ "$missing, " == *" $from ("* ]] || missing="$missing, $from ($at in $s)"
    done < <(docker inspect -f '{{range .Mounts}}{{if .RW}}{{or .Name .Source}}|{{.Destination}}{{println}}{{end}}{{end}}' "$c")
  done
  [ ${#SERVICES[@]} -gt 0 ] || { keep "its containers can't be listed"; return 1; }
  for s in $stopped; do
    # A stopped job has done its work. For the rest, nobody can tell.
    grep -qxF -- "$s" <<< "$jobs" || { keep "its service $s is stopped, and an update would start it"; return 1; }
  done
  [ -z "$missing" ] || { keep "it can write in places its data list doesn't mention: ${missing#, }"; return 1; }
  # What must run after the update: not the jobs, nor what "docker compose run" left.
  wanted=$(printf '%s\n' "${SERVICES[@]}" | grep -vxF -- "${jobs:- }" | sort)
}

update() {
  local ref id new=""
  running || { [ $? = 2 ] || broken "it wasn't running before the update. Left alone"; return; }
  # A check that already fails says nothing about the update, and would undo it.
  healthy || { broken "no valid answer from $url before the update, or the check is wrong. Left alone"; return; }

  updatable || return
  image_room || { keep "not enough room for the images"; return; }
  # Named before the download: it takes their name, and Docker may then lose an
  # image that still runs. Not the name of the rollback image yet: if there is no
  # update, that one stays with the version from before the last update.
  # Ctrl-C stops the download, but the old image must get its name back first.
  trap 'cut=1; say "stopping"' INT TERM
  set_aside running- || { keep "its image can't be set aside"; return; }
  local why="the download failed"
  if ! dc pull -q "${SERVICES[@]}" || [ -n "$cut" ]; then
    [ -z "$cut" ] || why="the download was stopped"
    old_images_back; keep "$why"; return
  fi

  for ref in $(refs); do
    id=$(docker image inspect -f '{{.Id}}' "$ref")
    [ "$id" = "${OLD[$ref]}" ] || new="$new $id"
  done
  [ -n "$new" ] || { say "$name is up to date"; same=$((same + 1)); return; }
  if [ "$new" = "$(cat "$STATE_DIR/refused/$name" 2> /dev/null)" ]; then
    old_images_back; keep "the version published is the one that already failed"; return
  fi
  if [ "$MODE" = dry-run ]; then
    old_images_back; say "$name would be updated"; updated=$((updated + 1)); return
  fi

  set_aside "" || { old_images_back; keep "its image can't be set aside"; return; }
  # From here the app is stopped. Ctrl-C waits until it runs again. If the run is
  # cut all the same, the file "interrupted" says where things stand.
  hold=1; trap 'cut=1; say "stopping once $name is done"' INT TERM
  COPY="$STATE_DIR/data/$name-$STAMP"
  if ! { mkdir -p "$COPY" && images_kept > "$COPY/contents.txt" && echo "$name was being updated, its data copy is $COPY" > "$STATE_DIR/interrupted"; }; then
    old_images_back; keep "can't write in $STATE_DIR"; return
  fi
  if ! stop_app || ! data_do save; then
    old_images_back; start_app
    if healthy; then keep "its data couldn't be copied"; else broken "stopped for the copy, and it didn't come back"; fi
  elif start_app && healthy; then
    say "$name updated"; updated=$((updated + 1))
  else
    say "$name doesn't answer after the update, going back"
    dc logs --tail 20 --no-color 2>&1 | sed 's/^/    /'
    echo "$new" > "$STATE_DIR/refused/$name"
    if stop_app && data_do restore && old_images_back && start_app && healthy; then
      keep "rolled back, image and data"
    else
      broken "the rollback failed too. Data copy: $COPY, old images: $NET/$name. See 'Going back by hand' in updates/README.md"
    fi
  fi
  : > "$STATE_DIR/interrupted"
}

if [ "$MODE" != probe ]; then
  trap '' HUP   # a closed SSH session must not leave an app stopped halfway
  if ! { mkdir -p "$STATE_DIR/data" "$STATE_DIR/refused" && chmod 700 "$STATE_DIR/data" && : >> "$STATE_DIR/.lock"; }; then
    echo "can't write in $STATE_DIR, nothing was run" >&2; exit 1
  fi
  exec 9>> "$STATE_DIR/.lock"
  flock -n 9 || { echo "another run is in progress, nothing was run" >&2; exit 1; }
  if [ -s "$STATE_DIR/interrupted" ]; then
    echo "The last run was cut: $(cat "$STATE_DIR/interrupted"). Check the app, then empty $STATE_DIR/interrupted" >&2; exit 1
  fi
  docker image inspect "$HELPER" > /dev/null 2>&1 || docker pull -q "$HELPER" || { echo "no $HELPER image, nothing was run" >&2; exit 1; }
  # From here the output goes through a reader that Ctrl-C doesn't reach. With
  # "| tee", tee dies first, and Compose gives up halfway when nobody reads it.
  exec > >(trap '' HUP INT TERM PIPE; exec 9>&-; while IFS= read -r row; do printf '%s\n' "$row"; done 2> /dev/null) 2>&1
  reader=$!; trap 'exec > /dev/null 2>&1; wait "$reader"' EXIT
fi

for line in "${APPS[@]}"; do
  IFS='|' read -r name file url codes data text <<< "$line"
  if [ "$MODE" != probe ]; then
    # Another user has another STATE_DIR, so the app has its own lock. Exit code 1 means taken, the others that this disk has no locks.
    exec {lock}< "${file%%,*}"; flock -n "$lock"
    if [ $? = 1 ]; then keep "another run is working on it"; else update < /dev/null; fi
    exec {lock}<&-
    hold=""; trap - INT TERM
    [ -z "$cut" ] || break
  elif ! running; then [[ " $kept " == *" $name "* ]] || broken "it isn't running"
  elif answers; then say "$name answers"; same=$((same + 1)); updatable
  else broken "no valid answer from $url"; fi
done

case "$MODE" in
  run) verdict="$updated updated, $same already up to date" ;;
  dry-run) verdict="$updated to update, $same up to date" ;;
  probe) verdict="$same answering"; not="can't be updated" ;;
esac
echo "$verdict${kept:+, ${not:-not updated}:$kept}${down:+, DOWN:$down}${cut:+, stopped before the end of the list}"
[ -z "$down" ] || exit 1
[ -z "$kept$cut" ] || exit 3
