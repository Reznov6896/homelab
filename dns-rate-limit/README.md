# Random DNS drops from a rate limit shared by the whole network

Symptom: short, random "no internet" moments on every device of the network (a page hangs a few seconds, then loads), while the uplink stayed up.

Queries were being dropped by AdGuard Home's default rate limit, `ratelimit: 20` with `ratelimit_subnet_len_ipv4: 24`. The limit is counted per /24, not per client: on a flat home network every device shares one budget of 20 queries per second, the server included. Queries over the budget are dropped without any answer (no `REFUSED`), so the client waits for its own timeout before retrying. This probably explains the hangs, which haven't been counted since the fix.

## Evidence

- Per-second query counts of the whole LAN over 8 days: 270 seconds at exactly 20 q/s, 69 at 19, 5 at 21. The load piles up on the configured limit. The 5 seconds above it aren't explained.
- One client sent 90 % of the queries of the saturated seconds, and 55 % of its queries were for blocked domains. A blocked domain gets the null address, and this client asked for the same ones over and over. That used up the budget of the other devices.
- The uplink isn't the cause. From the last forced disconnection (13 Oct) to the fix (16 Oct), the uplink reconnect log shows none, apart from short scheduled reconnects, while the 20 q/s wall kept occurring. The same log does record the earlier disconnections.
- Bench. 60 simultaneous queries for a cached name, from a container on the host network: 20/60 answered before, 60/60 after (16 Oct 2026). Re-run a week later: 60/60. [`burst.sh`](burst.sh) does the same against any resolver, and [a test](../tests/test-dns-burst.sh) runs it against a throwaway AdGuard Home where only this setting changes: it fails unless fewer than 40 of 60 are answered with the limit and all 60 without it.

## Fix

`ratelimit: 0`. The resolver is not reachable from the internet (CGNAT, served on the LAN and the Tailscale address only), so there was no outside traffic to limit. A limit per device (`ratelimit_subnet_len_ipv4: 32`) would also spare the others, but the busy client would still lose its own queries. Checks after the change: a blocked domain still gets the null address, local names resolve, queries over TCP work, and tailnet clients get answers.

## If you check yours

- AdGuard is bound to explicit addresses (LAN and tailnet), not all interfaces: a probe on the loopback gets nothing and looks like an outage. The bench queries the LAN address.
- Nothing records a dropped query: no log line on the client, no failure counter on the resolver dashboard. It only showed in the per-second counts and in the burst.
- The burst is run again after any resolver change.
