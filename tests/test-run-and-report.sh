#!/bin/bash
# Tests for monitoring/run-and-report.sh and lib-job-state.sh. Needs jq and flock.
# usage: test-run-and-report.sh [folder of the scripts]
# Works in a new temporary folder and leaves it there.
set -u
SRC=$(cd "${1:-$(dirname "$0")/../monitoring}" && pwd)
export STATE_DIR; STATE_DIR=$(mktemp -d)
echo '{"jobs":{}}' > "$STATE_DIR/state.json"
RUN="$SRC/run-and-report.sh"
ok=0; ko=0

is() { # is <label> <expected> <got>
  if [ "$2" = "$3" ]; then ok=$((ok + 1)); echo "ok    $1"
  else ko=$((ko + 1)); echo "FAIL  $1: expected '$2', got '$3'"; fi
}
field() { jq -r --arg k "$1" ".jobs[\$k].$2" "$STATE_DIR/state.json"; }

bash "$RUN" job-ok sh -c 'echo first; echo "all good"; echo' > /dev/null; is "exit 0 is kept" 0 $?
is "exit 0 is ok" ok "$(field job-ok state)"
is "message is the last non-empty line" "all good" "$(field job-ok message)"

bash "$RUN" job-ko sh -c 'echo boom >&2; exit 7' > /dev/null; is "exit 7 is kept" 7 $?
is "exit 7 is failed" failed "$(field job-ko state)"
is "stderr is captured" boom "$(field job-ko message)"

bash "$RUN" disk-watch sh -c 'exit 3' > /dev/null
is "exit 3 is a failure as long as no job is declared" failed "$(field disk-watch state)"
export WARNING_KEYS=disk-watch
bash "$RUN" disk-watch sh -c 'exit 3' > /dev/null
is "exit 3 is a warning for a declared job" warning "$(field disk-watch state)"
bash "$RUN" other-job sh -c 'exit 3' > /dev/null
is "exit 3 is a failure for any other job" failed "$(field other-job state)"
WARNING_KEYS="one other-job" bash "$RUN" other-job sh -c 'exit 3' > /dev/null
is "exit 3 is a warning for a job of your own list" warning "$(field other-job state)"
bash "$RUN" other-job sh -c 'echo "3 disks read"; echo "disk 4 unreadable" >&2; exit 3' > /dev/null 2> "$STATE_DIR/stderr"
is "and its message is the error" "disk 4 unreadable" "$(field other-job message)"
bash "$RUN" disk-watch sh -c 'echo "1 disk is hot"; echo note >&2; exit 3' > /dev/null 2> "$STATE_DIR/stderr"
is "a warning keeps the message of stdout" "1 disk is hot" "$(field disk-watch message)"

bash "$RUN" job-bar sh -c 'for i in $(seq 100); do printf "\r%s %% copied" "$i"; done; printf "\rdisk full\r\n"; exit 1' > /dev/null
is "the error after a progress bar is kept" "disk full" "$(field job-bar message)"

is "output is passed through" "a b" "$(bash "$RUN" job-out printf 'a b')"

bash "$RUN" job-dies sh -c 'echo started; kill -9 $$' > /dev/null 2>&1
is "a job killed halfway is failed" failed "$(field job-dies state)"

for i in $(seq 1 20); do bash "$RUN" "par-$i" true > /dev/null & done; wait
is "20 jobs at once, none lost" 20 "$(jq '[.jobs | keys[] | select(startswith("par-"))] | length' "$STATE_DIR/state.json")"

bash "$RUN" > /dev/null 2>&1; is "no argument is refused" 64 $?

# --- streams ---
is "stderr survives > /dev/null" bad "$(bash "$RUN" job-err sh -c 'echo out; echo bad >&2; exit 1' 2>&1 > /dev/null)"
is "stdout stays free of stderr" out "$(bash "$RUN" job-err sh -c 'echo out; echo bad >&2; exit 1' 2> /dev/null)"
bash "$RUN" job-order sh -c 'echo 1; echo 2 >&2; echo 3' > "$STATE_DIR/log" 2>&1
is "one log for both streams keeps the order" "1 2 3" "$(xargs < "$STATE_DIR/log")"

# --- nowhere to write ---
out=$(STATE_DIR=/nonexistent bash "$RUN" job-none sh -c 'echo done; exit 7' 2> /dev/null); code=$?
is "no state folder: the job still runs" "done 7" "$out $code"
bash "$RUN" job-twice sleep 2 > /dev/null & sleep 0.5
is "same job still running: the second one runs too" second "$(bash "$RUN" job-twice echo second)"; wait
bash "$RUN" job-daemon sh -c 'sleep 30 &' > /dev/null
is "a job that leaves something running can be captured again" again "$(bash "$RUN" job-daemon echo again > /dev/null; field job-daemon message)"

# --- first run: another job creates the output folder at the same moment ---
FIRST=$(mktemp -d); echo '{"jobs":{}}' > "$FIRST/state.json"; mkdir "$FIRST/bin"; MKDIR=$(command -v mkdir)
printf '#!/bin/sh\n"%s" -p "%s/output"\nexec "%s" "$@"\n' "$MKDIR" "$FIRST" "$MKDIR" > "$FIRST/bin/mkdir"; chmod +x "$FIRST/bin/mkdir"
is "first run, folder created by another job meanwhile" captured "$(PATH="$FIRST/bin:$PATH" STATE_DIR="$FIRST" bash "$RUN" job-first echo captured > /dev/null; jq -r '.jobs["job-first"].message' "$FIRST/state.json")"

# --- root never writes in a folder that another user controls ---
if [ "$(id -u)" = 0 ]; then
  EVIL=$(mktemp -d); echo '{"jobs":{}}' > "$EVIL/state.json"; mkdir "$EVIL/output"
  SAFE=$(mktemp -d); echo secret > "$SAFE/victim"; chmod 600 "$SAFE/victim"
  # the names that would be written to, each pointed somewhere else
  ln -s "$SAFE/victim" "$EVIL/state.json.new.0"; ln -s "$SAFE/victim" "$EVIL/state.json.new"
  ln -s "$SAFE/victim" "$EVIL/output/root-job.out"; ln -s "$SAFE/created" "$EVIL/.lock"
  chown -R -h nobody "$EVIL"; chmod 755 "$EVIL"
  STATE_DIR="$EVIL" bash "$RUN" root-job echo finished > "$SAFE/stdout" 2> "$SAFE/stderr"
  is "planted link: the target keeps its content, mode and owner" "secret 600 0" "$(cat "$SAFE/victim") $(stat -c '%a %u' "$SAFE/victim")"
  is "and no file is created through the lock" no "$([ -e "$SAFE/created" ] && echo yes || echo no)"
  is "the job still runs" finished "$(cat "$SAFE/stdout")"
  is "and stderr says why nothing was recorded" 1 "$(grep -c 'NOT recorded: .* must belong to the user' "$SAFE/stderr")"
  chown root "$EVIL"; chmod 777 "$EVIL"
  is "a folder of root that others can write is refused too" 1 "$(STATE_DIR="$EVIL" bash "$RUN" root-job true 2>&1 | grep -c 'NOT recorded: .* must belong')"
else
  echo "skip  root and a user's folder (run this file as root too)"
fi

# --- a state that was not recorded is said on stderr ---
NOLOCK=$(mktemp -d); echo '{"jobs":{}}' > "$NOLOCK/state.json"; ln -s /nonexistent/lock "$NOLOCK/.lock"
is "a lock that can't be opened is named" 1 "$(STATE_DIR="$NOLOCK" bash "$RUN" job-lost true 2>&1 | grep -c "NOT recorded: can't open")"
( flock 9; sleep 3 ) 9> "$STATE_DIR/.lock" & sleep 0.5
is "lock held by something else" "lock still held after 1 s" "$(LOCK_WAIT=1 bash "$RUN" job-lost true 2>&1 | grep -o 'lock still held.*')"; wait
echo '{broken' > "$STATE_DIR/state.json"
is "state file that isn't JSON" 1 "$(bash "$RUN" job-lost true 2>&1 | grep -c 'NOT recorded: jq')"
bash "$RUN" job-lost sh -c 'exit 7' > /dev/null 2>&1; is "and the exit code is still kept" 7 $?
is "the last output can be read afterwards" "out bad" "$(cat "$STATE_DIR/output/job-err.out" "$STATE_DIR/output/job-err.err" | xargs)"

echo "$ok passed, $ko failed"
[ "$ko" -eq 0 ]
