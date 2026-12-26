#!/bin/bash
# ============================================================================
#  run-and-report.sh - makes a silent cron job visible in Home Assistant
# ============================================================================
#  Usage:  run-and-report.sh <key> <command> [arguments...]
#
#  Runs the command, measures its duration, captures its exit code and the last
#  line of its output, then writes all of it to the state file read by Home Assistant.
#  The exit code is kept. stdout and stderr go back where they were headed, but
#  only once the job has ended. The last output of each job stays in
#  <state folder>/output, and the next run replaces it.
#
#  Why a wrapper rather than a line appended to each script:
#    - one file to maintain;
#    - it sees the exit code even when the script dies halfway;
#    - it also works for any third-party binary, and for root's crontab with a
#      state folder of its own.
# ============================================================================
set -u

KEY="${1:-}"
if [ -z "$KEY" ]; then echo "usage: $0 <key> <command...>" >&2; exit 64; fi
shift
if [ $# -eq 0 ]; then echo "usage: $0 <key> <command...>" >&2; exit 64; fi

# shellcheck source=monitoring/lib-job-state.sh
. "$(dirname "$(realpath "$0")")/lib-job-state.sh" || { echo "lib-job-state.sh must be next to this script. $KEY runs, nothing is recorded" >&2; exec "$@"; }

OUT="$STATE_DIR/output/$KEY.out"
ERR="$STATE_DIR/output/$KEY.err"

# Can the output be captured? No if the folder is missing or full, or if the same job is still running.
can_capture() {
  own_state_dir || return 1
  # -p: on the first run, another job may create it at the same moment.
  [ -d "$STATE_DIR/output" ] || (umask 077; mkdir -p "$STATE_DIR/output") || return 1
  exec 8>> "$OUT" || return 1
  flock -n 8 && echo test > "$OUT" && : > "$ERR"
}

# Last non-empty line, without terminal colours: each job ends with its verdict.
# A carriage return ends a line too, or a progress bar would hide the error after it.
last_line() {
  tail -c 4000 "$1" | sed 's/\x1b\[[0-9;]*[A-Za-z]//g' | tr '\r\t' '\n ' | grep -av '^[[:space:]]*$' | tail -n 1 | tr -s ' ' | sed 's/^ //;s/ $//' | cut -c1-200
}

START=$(date +%s)

if ! can_capture 2> /dev/null; then
  # No capture: the job still runs.
  "$@"
  CODE=$?
  MSG="output not captured (state folder can't be written, or same job still running)"
elif [ /dev/fd/1 -ef /dev/fd/2 ]; then
  # Both streams have the same destination (>> log 2>&1): one file keeps their order.
  "$@" > "$OUT" 2>&1 8>&-
  CODE=$?
  cat "$OUT"
  MSG=$(last_line "$OUT")
else
  "$@" > "$OUT" 2> "$ERR" 8>&-
  CODE=$?
  cat "$OUT"
  cat "$ERR" >&2
  MSG=$(last_line "$OUT")
  # The reason of a failure is on stderr.
  if [ -z "$MSG" ] || [ "$(job_state "$KEY" "$CODE")" = failed ]; then
    REASON=$(last_line "$ERR")
    MSG="${REASON:-$MSG}"
  fi
fi

# If the state can't be written, write_state says it on stderr.
write_state "$KEY" "$CODE" "$(( $(date +%s) - START ))" "$MSG"

exit "$CODE"
