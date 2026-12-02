#!/usr/bin/env bash
#
# h3_full.sh: one paila run over h3 at a rate far past the server's, with a path of 900 bytes,
# so that each request fills most of a datagram and a connection's turn has several to send
# (docs/performance.md, "What the UDP adapter's batches change"). The server runs on core 1 and
# paila on cores 2 and 3. It prints the requests answered a second, the server's share of its
# core, and the kernel's counts of UDP datagrams and of packets that carried ECT(0). Its numbers
# are the filter's: no document publishes them as the judge's.
#
#   bench/h3_full.sh <paila> <stall_server> <connections> <streams> [<seconds>]
#
# It needs bash, python3 and taskset, and Linux for the counters.
set -u

readonly paila="$1" server="$2" connections="$3" streams="$4" seconds="${5:-3}"
here="$(cd "$(dirname "$0")" && pwd)"
readonly pin="$(cat "$here/../tools/testdata/tls/identity.pin")"
# A port in the range that no system service takes, and a path of 900 bytes.
readonly port=$((20000 + RANDOM % 20000))
path="$(printf 'a1b2c3d4e5%.0s' $(seq 90))"
work="$(mktemp -d)"

# The UDP datagrams that the kernel delivered and sent, and the IP packets that carried ECT(0).
counts() {
  awk '/^Udp: [A-Z]/ { for (i = 2; i <= NF; i++) { if ($i == "InDatagrams") into = i; if ($i == "OutDatagrams") out = i } }
       /^Udp: [0-9]/ { printf "%s %s ", $into, $out }' /proc/net/snmp
  awk '/^IpExt: [A-Z]/ { for (i = 2; i <= NF; i++) if ($i == "InECT0Pkts") marked = i }
       /^IpExt: [0-9]/ { print $marked }' /proc/net/netstat
}
# The CPU time of the server so far, in clock ticks.
ticks() { awk '{print $14+$15}' "/proc/$1/stat"; }

taskset -c 1 "$server" --tls --port "$port" >/dev/null 2>&1 &
server_pid=$!
sleep 0.5
before="$(counts)"
ticks_before="$(ticks "$server_pid")"
start="$(date +%s.%N)"
taskset -c 2,3 "$paila" --http-version 3 --insecure --pin "$pin" -q 2000000 -z "${seconds}s" \
  -c "$connections" -p "$streams" --worker-threads 2 --output-format json \
  "https://127.0.0.1:$port/$path" >"$work/run.json" 2>/dev/null
after="$(counts)"
ticks_after="$(ticks "$server_pid")"
end="$(date +%s.%N)"
kill "$server_pid" 2>/dev/null
wait "$server_pid" 2>/dev/null

python3 - "$work/run.json" "$before" "$after" "$ticks_before" "$ticks_after" "$start" "$end" "$connections" "$streams" <<'PY'
import json
import sys

path, before, after, ticks_before, ticks_after, start, end, connections, streams = sys.argv[1:]
data = json.load(open(path))
requests = data["paila"]["requests"]
delivered, sent, marked = (int(later) - int(earlier) for earlier, later in zip(before.split(), after.split()))
core = (float(ticks_after) - float(ticks_before)) / 100.0 / (float(end) - float(start))
rate = requests["answered"] / data["summary"]["total"]
print(f"{connections} x {streams}: {rate:9.0f} req/s answered | server's core {core:.2f} | "
      f"datagrams delivered {delivered}, sent {sent} | packets with ECT(0) {marked}")
PY
rm -rf "$work"
