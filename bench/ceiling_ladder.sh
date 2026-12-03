#!/usr/bin/env bash
#
# ceiling_ladder.sh: check 4 of docs/design.md §14, paila's ceiling, measured with servers that are
# not the limit. Step 10 measured it against one server core, and colibri's h11 and h3 servers
# filled that core first (design §13, step 10). For each protocol this script starts several
# `stall_server` processes on one port, one on each core of SERVER_CORES. colibri's listeners share
# their port over TCP and over UDP, and the kernel gives each connection to one server. paila then
# loads them at each rate of RATES, in each round, with the shapes of step 10: 128 connections over
# h11, and 32 connections of 16 streams over h2, h2 over TLS and h3. A short load at the first rate
# warms each protocol up first, and the report does not count it.
#
#   bench/ceiling_ladder.sh <out-dir>
#
# The output folder holds `machine.txt`, `settings.env`, and for each load
# `<protocol>/<round>/<rate>.json`, paila's JSON, with `<rate>.servers` beside it: the servers'
# CPU seconds and the load's wall seconds. bench/ceiling_ladder_report.py writes the report from
# them. It needs bash, python3, taskset and a machine of 4 cores at least.
set -euo pipefail

readonly out="$1"
here="$(cd "$(dirname "$0")/.." && pwd)"
readonly here
readonly paila="${PAILA:-$here/zig-out/bin/paila}"
readonly stall_server="${STALL_SERVER:-$here/zig-out/bin/stall_server}"
readonly protocols="${PROTOCOLS:-h11 h2 h2-tls h3}"
readonly rates="${RATES:-20000 40000 60000 80000 100000 120000 140000 160000 200000 240000 280000 320000 360000 400000}"
readonly rounds="${ROUNDS:-3}"
readonly seconds="${RUN_SECONDS:-5}"
readonly warmup_seconds="${WARMUP_SECONDS:-2}"
readonly server_cores="${SERVER_CORES:-0 1}"
readonly tool_cores="${TOOL_CORES:-2,3}"
# The shapes of step 10, which colibri's bench/run_latency_paila.sh gives paila.
readonly h11_connections=128
readonly connections=32
readonly streams=16
# The tries, 0.1 s apart, that a server has to print the line that names its port.
readonly ready_tries=100
pin="$(cat "$here/tools/testdata/tls/identity.pin")"
readonly pin
clock_ticks="$(getconf CLK_TCK)"
readonly clock_ticks

mkdir -p "$out"
{
  echo "system: $(uname -srm)"
  echo "cpu: $(lscpu | sed -n 's/^Model name: *//p' | head -1)"
  echo "cores: $(nproc)"
  echo "host: ${RUNNER_LABEL:-$(hostname)}"
  echo "date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "paila: $("$paila" --version)"
} >"$out/machine.txt"
cat >"$out/settings.env" <<EOF
PROTOCOLS="$protocols"
RATES="$rates"
ROUNDS=$rounds
RUN_SECONDS=$seconds
SERVER_CORES="$server_cores"
TOOL_CORES=$tool_cores
EOF

server_pids=()
port=""

# Each server's CPU seconds so far, summed.
server_seconds() {
  local ticks=0 pid
  for pid in "${server_pids[@]}"; do ticks=$((ticks + $(awk '{print $14 + $15}' "/proc/$pid/stat"))); done
  python3 -c "print($ticks / $clock_ticks)"
}

# The line `listening on port <port>` in <log>, waited for.
listening_port() {  # listening_port <log>
  local try
  for try in $(seq "$ready_tries"); do
    if grep -q "listening on port" "$1" 2>/dev/null; then
      sed -n 's/.*listening on port \([0-9]*\).*/\1/p' "$1" | head -1
      return 0
    fi
    sleep 0.1
  done
  echo "ceiling_ladder.sh: no server started: $(cat "$1")" >&2
  exit 1
}

# One server on each core of SERVER_CORES, on one port: the first takes a port the system chooses.
start_servers() {  # start_servers <protocol>
  local flags=() core index=0
  if [ "$1" = h2-tls ] || [ "$1" = h3 ]; then flags=(--tls); fi
  server_pids=()
  port=""
  for core in $server_cores; do
    local log="$out/server-$1-$index.log"
    taskset -c "$core" "$stall_server" "${flags[@]}" ${port:+--port "$port"} >"$log" 2>&1 &
    server_pids+=($!)
    port="$(listening_port "$log")"
    index=$((index + 1))
  done
}

stop_servers() {
  kill "${server_pids[@]}" 2>/dev/null || true
  wait "${server_pids[@]}" 2>/dev/null || true
  server_pids=()
}
trap stop_servers EXIT

# One load of paila at <rate> for <seconds>, into <out.json>, with the servers' CPU seconds and the
# wall seconds in <out>.servers. A status other than 0 is named in the log, and the run goes on.
load() {  # load <protocol> <rate> <seconds> <out.json>
  local shape=(-c "$h11_connections") trust=() scheme=http
  case "$1" in
    h2 | h2-tls) shape=(--http-version 2 -c "$connections" -s "$streams") ;;
    h3) shape=(--http-version 3 -c "$connections" -s "$streams") ;;
  esac
  if [ "$1" = h2-tls ] || [ "$1" = h3 ]; then
    trust=(--pin-only --pin "$pin")
    scheme=https
  fi
  mkdir -p "$(dirname "$4")"
  local before start end status=0
  before="$(server_seconds)"
  start="$(date +%s.%N)"
  taskset -c "$tool_cores" "$paila" -r "$2" -d "${3}s" --cpus "$tool_cores" "${shape[@]}" "${trust[@]}" \
    --format json "${scheme}://127.0.0.1:${port}/ok" >"$4" 2>"${4%.json}.stderr" || status=$?
  end="$(date +%s.%N)"
  echo "servers_seconds $(python3 -c "print($(server_seconds) - $before)") wall_seconds $(python3 -c "print($end - $start)") status $status" >"${4%.json}.servers"
  if [ "$status" -ne 0 ]; then echo "ceiling_ladder.sh: paila ended with status $status at $2 req/s over $1" >&2; fi
}

for protocol in $protocols; do
  start_servers "$protocol"
  echo "ceiling_ladder.sh: $protocol on port $port, servers on cores $server_cores" >&2
  read -r first_rate _ <<<"$rates"
  load "$protocol" "$first_rate" "$warmup_seconds" "$out/warmup/$protocol.json"
  for round in $(seq 1 "$rounds"); do
    for rate in $rates; do
      load "$protocol" "$rate" "$seconds" "$out/$protocol/$round/$rate.json"
    done
  done
  stop_servers
done
