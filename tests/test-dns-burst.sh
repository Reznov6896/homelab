#!/bin/bash
# Runs dns-rate-limit/burst.sh against AdGuard Home with and without its default rate limit.
# The name is answered by AdGuard itself, no query leaves. Needs docker and internet access for the image.
# The containers remove themselves. --no-docker stops after the checks that use a fake dig.
set -u
cd "$(dirname "$0")/.." || exit 1

# --- arguments and answers, with a fake dig ---
T=$(mktemp -d); bad=0
fake() { # fake <status> <arguments of burst.sh...>: prints its exit code and its output
  printf '#!/bin/sh\necho ";; ->>HEADER<<- opcode: QUERY, status: %s, id: 1"\n' "$1" > "$T/dig"; chmod +x "$T/dig"; shift
  local out; out=$(PATH="$T:$PATH" bash dns-rate-limit/burst.sh "$@" 2>&1); echo "$? $out"
}
expect() { # expect <start of the line> <got>
  case "$2" in "$1"*) echo "ok    $2" ;; *) echo "FAIL  expected '$1', got '$2'"; bad=1 ;; esac
}
expect "0 5 of 5 queries answered" "$(fake NOERROR resolver name.test 5)"
expect "2 resolver answers NXDOMAIN" "$(fake NXDOMAIN resolver typo.test 5)"
expect "2 resolver answers REFUSED" "$(fake REFUSED resolver name.test 5)"
expect "2 usage" "$(fake NOERROR resolver name.test 0)"
expect "2 usage" "$(fake NOERROR resolver name.test many)"
# an answer that is an error isn't a dropped query
# shellcheck disable=SC2016 # expanded by the fake dig, not here
printf '#!/bin/sh\n[ -e "%s/asked" ] && s=SERVFAIL || s=NOERROR\n: > "%s/asked"\necho "status: $s,"\n' "$T" "$T" > "$T/dig"
mixed=$(PATH="$T:$PATH" bash dns-rate-limit/burst.sh resolver name.test 5 2>&1); expect "1 5 of 5 queries answered, some with SERVFAIL" "$? $mixed"
printf '#!/bin/sh\nexit 9\n' > "$T/dig"
silent=$(PATH="$T:$PATH" bash dns-rate-limit/burst.sh resolver 2>&1); expect "2 resolver doesn't answer" "$? $silent"
nodig=$(PATH=/nonexistent "$BASH" dns-rate-limit/burst.sh resolver 2>&1); expect "2 dig not found" "$? $nodig"
[ "${1:-}" != --no-docker ] || exit "$bad"

# --- the real thing ---
run() { # run <ratelimit>: starts AdGuard Home with that limit and fires the burst at it
  docker run --rm -i --entrypoint sh -e "LIMIT=$1" -v "$PWD/dns-rate-limit:/bench:ro" adguard/adguardhome:latest <<'EOF'
apk add -q bash bind-tools || exit 9
cat > /tmp/AdGuardHome.yaml <<YAML
http: {address: 0.0.0.0:18053}
users: []
dns:
  bind_hosts: [0.0.0.0]
  port: 53
  ratelimit: $LIMIT
  ratelimit_subnet_len_ipv4: 24
  upstream_dns: [127.0.0.1:1]
filtering:
  filtering_enabled: true
  rewrites: [{domain: burst.test, answer: 9.9.9.9, enabled: true}]
schema_version: 29
YAML
/opt/adguardhome/AdGuardHome -c /tmp/AdGuardHome.yaml -w /tmp --no-check-update > /tmp/log 2>&1 &
sleep 5
bash /bench/burst.sh "$(hostname -i)" burst.test 60 || [ $? = 1 ] || { cat /tmp/log; exit 9; }
EOF
}

limited=$(run 20) || { echo "$limited"; exit 1; }
free=$(run 0) || { echo "$free"; exit 1; }
echo "ratelimit 20: $limited"
echo "ratelimit 0:  $free"
[ "$bad" = 0 ] && [ "${limited%% *}" -lt 40 ] && [ "${free%% *}" = 60 ]
