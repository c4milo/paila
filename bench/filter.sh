#!/usr/bin/env bash
#
# filter.sh: one paila run against `stall_server` on cores of their own, and one line of what it
# cost (docs/performance.md, "The filter"). The server runs on core 1 and paila on cores 2 and 3.
# Its numbers order candidates on any Linux machine. No document publishes them as the judge's.
#
#   bench/filter.sh <paila> <stall_server> <rate> <connections> [<seconds> [<label> [<flags>]]]
#
# SERVER_FLAGS holds the server's flags, such as --tls, and URL_PREFIX the scheme and the host,
# http://127.0.0.1 by default. It needs bash, python3 and taskset.
set -u

readonly paila="$1" server="$2" rate="$3" connections="$4"
readonly seconds="${5:-4}" label="${6:-}" flags="${7:-}"
work="$(mktemp -d)"
# shellcheck disable=SC2086 # The flags are words.
taskset -c 1 "$server" ${SERVER_FLAGS:-} >"$work/server.log" 2>&1 &
server_pid=$!
for _ in $(seq 100); do
  grep -q "listening on port" "$work/server.log" && break
  sleep 0.05
done
port="$(sed -n 's/.*listening on port \([0-9]*\).*/\1/p' "$work/server.log" | head -1)"
# The server's CPU time so far, in clock ticks.
ticks() { awk '{print $14+$15}' "/proc/$1/stat"; }
before="$(ticks "$server_pid")"
start="$(date +%s.%N)"
# shellcheck disable=SC2086
taskset -c 2,3 "$paila" -q "$rate" -z "${seconds}s" -c "$connections" $flags --output-format json \
  "${URL_PREFIX:-http://127.0.0.1}:$port/ok" >"$work/out.json" 2>"$work/err.txt"
end="$(date +%s.%N)"
after="$(ticks "$server_pid")"
kill "$server_pid" 2>/dev/null
wait "$server_pid" 2>/dev/null
python3 - "$work/out.json" "$rate" "$connections" "$before" "$after" "$start" "$end" "$label" <<'PY'
import json
import sys

path, rate, connections, before, after, start, end, label = sys.argv[1:]
data = json.load(open(path))
own = data["paila"]
requests = own["requests"]
cpu = sum(worker["seconds"] for worker in own["workerCpu"])
lateness = own["sendLatenessPercentiles"]
latency = data["latencyPercentiles"]
server = (float(after) - float(before)) / 100.0 / (float(end) - float(start))
print(
    f"{label:12s} rate {int(rate):7d} c {int(connections):3d} reached {data['summary']['requestsPerSec']:9.0f}"
    f"  cpu/request {cpu * 1e9 / max(requests['answered'], 1):7.0f} ns"
    f"  lateness p50 {lateness['p50'] * 1e6:8.1f} p99 {lateness['p99'] * 1e6:9.1f} us"
    f"  latency p50 {latency['p50'] * 1e6:8.1f} p99 {latency['p99'] * 1e6:9.1f} us"
    f"  server {server:.2f}  refused {requests['refused']} unanswered {requests['unanswered']}"
)
PY
rm -rf "$work"
