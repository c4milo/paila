#!/usr/bin/env bash
#
# ceiling.sh: one paila run against several `stall_server` processes on one port, so that the
# server is not the limit (docs/performance.md, "The tool's ceiling"). colibri's listener shares
# its port, and the kernel gives each connection to one server. The servers run on cores 0 and
# 1, and paila on cores 2 and 3. Its numbers are the filter's: no document publishes them as the
# judge's.
#
#   bench/ceiling.sh <paila> <stall_server> <servers> <rate> <connections> [<seconds> [<flags>]]
#
# It needs bash, python3 and taskset.
set -u

readonly paila="$1" server="$2" servers="$3" rate="$4" connections="$5"
readonly seconds="${6:-4}" flags="${7:-}"
# A port in the range that no system service takes.
readonly port=$((20000 + RANDOM % 20000))
work="$(mktemp -d)"
pids=()
for index in $(seq 0 $((servers - 1))); do
  taskset -c $((index % 2)) "$server" --port "$port" >/dev/null 2>&1 &
  pids+=($!)
done
sleep 0.5
# The CPU time of each server so far, in clock ticks.
ticks() {
  local total=0 pid
  for pid in "${pids[@]}"; do total=$((total + $(awk '{print $14+$15}' "/proc/$pid/stat"))); done
  echo "$total"
}
before="$(ticks)"
start="$(date +%s.%N)"
# shellcheck disable=SC2086 # The flags are words.
taskset -c 2,3 "$paila" -q "$rate" -z "${seconds}s" -c "$connections" $flags --output-format json \
  "http://127.0.0.1:$port/ok" >"$work/out.json" 2>/dev/null
end="$(date +%s.%N)"
after="$(ticks)"
for pid in "${pids[@]}"; do kill "$pid" 2>/dev/null; done
wait 2>/dev/null
python3 - "$work/out.json" "$rate" "$before" "$after" "$start" "$end" "$servers" <<'PY'
import json
import sys

path, rate, before, after, start, end, servers = sys.argv[1:]
data = json.load(open(path))
own = data["paila"]
requests = own["requests"]
fresh = own["sendLatenessNotQueuedPercentiles"]
latency = data["latencyPercentiles"]
cores = (float(after) - float(before)) / 100.0 / (float(end) - float(start))
print(
    f"servers {servers} rate {int(rate):8d} reached {data['summary']['requestsPerSec']:9.0f}"
    f"  queued {requests['queued'] / max(requests['planned'], 1):5.1%}"
    f"  lateness of the requests not queued p50 {fresh['p50'] * 1e6:7.1f} p99 {fresh['p99'] * 1e6:8.1f} us"
    f"  latency p50 {latency['p50'] * 1e6:8.1f} p99 {latency['p99'] * 1e6:9.1f} us"
    f"  server cores {cores:.2f}  refused {requests['refused']}"
)
PY
rm -rf "$work"
