# ============================================================================
#  lib-job-state.sh - the only place that writes the state of the jobs.
#  Source it:  . lib-job-state.sh
#  Lock + atomic write: several jobs can finish at the same second.
# ============================================================================
STATE_DIR="${STATE_DIR:-$HOME/job-state}"
STATE_FILE="$STATE_DIR/state.json"
STATE_LOCK="$STATE_DIR/.lock"
LOCK_WAIT="${LOCK_WAIT:-15}"

# Jobs that exit 3 when they found something. For any other job 3 is a failure.
# WARNING_KEYS lists them, separated by spaces, e.g. "disk-watch backup-coverage".
CODE_WARNING=3
WARNING_KEYS="${WARNING_KEYS:-}"

# job_state <key> <exit_code>: prints ok, warning or failed.
job_state() {
  # shellcheck disable=SC2086 # WARNING_KEYS is a list, it has to split
  if [ "$2" = 0 ]; then echo ok
  elif [ "$2" = "$CODE_WARNING" ] && printf '%s\n' $WARNING_KEYS | grep -qxF -- "$1"; then echo warning
  else echo failed; fi
}

# The state folder must belong to whoever runs the job. Root writing in a folder
# that another user controls can be sent to any file through a symlink.
own_state_dir() {
  [ -d "$STATE_DIR" ] && [ -O "$STATE_DIR" ] || return 1
  [ "$(id -u)" != 0 ] || [ -z "$(find -H "$STATE_DIR" -maxdepth 0 -perm /022)" ]
}

# write_state <key> <exit_code> <duration_seconds> <message>
# Returns 1, with the reason on stderr, when the state was not written.
write_state() {
  local key="$1" code="$2" duration="$3" msg="$4"
  local ts state why new
  ts=$(date --iso-8601=seconds)
  state=$(job_state "$key" "$code")
  new="$STATE_FILE.new"   # one fixed name is enough: the lock lets one job at a time write

  if [ ! -f "$STATE_FILE" ]; then
    echo "state of $key NOT recorded: $STATE_FILE does not exist" >&2
    return 1
  fi
  if ! own_state_dir; then
    echo "state of $key NOT recorded: $STATE_DIR must belong to the user who runs the job, and root's folder must be writable by root only" >&2
    return 1
  fi
  if ! { : >> "$STATE_LOCK"; } 2> /dev/null; then
    echo "state of $key NOT recorded: can't open $STATE_LOCK" >&2
    return 1
  fi
  (
    flock -w "$LOCK_WAIT" 9 || exit 99   # jq has its own codes, 2 included
    jq \
      --arg k "$key" --arg h "$ts" --arg m "$msg" --arg e "$state" \
      --argjson c "$code" --argjson d "$duration" \
      '.updated = $h
       | .jobs[$k] = ( (.jobs[$k] // {}) + {
           state: $e,
           code: $c,
           duration: $d,
           timestamp: $h,
           message: $m
         } )' \
      "$STATE_FILE" > "$new" \
      && [ -s "$new" ] \
      && chmod 664 "$new" \
      && mv -f "$new" "$STATE_FILE"
  ) 9>> "$STATE_LOCK"
  case $? in
    0) return 0 ;;
    99) why="lock still held after $LOCK_WAIT s" ;;
    *) why="jq or the write failed, is $STATE_FILE valid JSON?" ;;
  esac
  echo "state of $key NOT recorded: $why" >&2
  return 1
}
