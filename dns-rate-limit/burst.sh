#!/bin/bash
# Sends N DNS queries at once and counts the ones that get an answer. Needs dig.
# usage: burst.sh <resolver address> [name] [N]
# Exit code: 0 all answered, 1 some were dropped or answered with an error, 2 nothing was measured (wrong argument, no answer, or a name that doesn't resolve).
set -u
RESOLVER="${1:-}"; NAME="${2:-example.com}"; N="${3:-60}"
[ -n "$RESOLVER" ] && [[ "$N" =~ ^[1-9][0-9]*$ ]] || { echo "usage: $0 <resolver address> [name] [N]" >&2; exit 2; }

command -v dig > /dev/null || { echo "dig not found, nothing was measured" >&2; exit 2; }

# Prints the status of the answer (NOERROR, NXDOMAIN...), nothing if there is none.
ask() { dig +time=3 +tries=1 "@$RESOLVER" "$NAME" A 2> /dev/null | sed -n 's/.*status: \([A-Z]*\).*/\1/p'; }

# One query first: it proves the resolver answers and puts the name in its cache.
FIRST=$(ask)
case "$FIRST" in
  NOERROR) ;;
  "") echo "$RESOLVER doesn't answer for $NAME, nothing was measured" >&2; exit 2 ;;
  *) echo "$RESOLVER answers $FIRST for $NAME, nothing was measured: use a name that resolves" >&2; exit 2 ;;
esac
sleep 2

got=$(for _ in $(seq "$N"); do ask & done)
answered=$(grep -c . <<< "$got")
errors=$(grep -vx NOERROR <<< "$got" | sort -u | paste -sd' ')
echo "$answered of $N queries answered${errors:+, some with $errors}"
[ "$answered" = "$N" ] && [ -z "$errors" ]
