#!/usr/bin/env bash
#
# compare.sh: runs paila and other HTTP load tools in turns against `stall_server`, over h11 in
# cleartext, and writes what report.py reads (bench/compare/README.md). It runs two measures:
#
# - accuracy: each open-loop tool at each rate of RATES, with each server stall of STALLS, while
#   tcpdump captures the loopback. pcap_latency.py gives the wire's latency of each request.
# - ceiling: each open-loop tool at each rate of CEILING_RATES with no capture, from the lowest,
#   until it completes under 99% of what it offers. A rate is held when the tool completes it and
#   its requests reach the servers on time (arrivals.py). A run that is on time and not complete
#   runs once more. The CPU time a request comes from these runs.
#   wrk, a closed loop, runs once a round at full speed beside them.
#
#   bench/compare/compare.sh <out-dir>
#
# Last, chart.py draws the charts of the run into <out-dir>/charts, each named with the version and
# the commit of paila that source.txt records.
#
# In the accuracy runs the server runs on SERVER_CORES, tcpdump on CAPTURE_CORE and each tool on
# TOOL_CORES. In the ceiling runs one server runs on each core of CEILING_SERVER_CORES, all on one
# port, and each tool on CEILING_TOOL_CORES, so the servers hold more than a tool offers. Each
# round runs the tools in turns, from a different tool each round. A tool whose program is not
# found is left out and named in <out-dir>/missing.txt, and so is the accuracy measure without
# tcpdump or root. It needs bash, python3, taskset, timeout and a machine of 4 cores at least.
set -u
# The Python scripts import each other, and a bytecode cache would land in this folder.
export PYTHONDONTWRITEBYTECODE=1

here="$(cd "$(dirname "$0")" && pwd)"
readonly here
# shellcheck source=bench/compare/source.sh
source "$here/source.sh"
readonly out="${1:?usage: compare.sh <out-dir>}"

PAILA="${PAILA:-zig-out/bin/paila}"
STALL_SERVER="${STALL_SERVER:-zig-out/bin/stall_server}"
OHA="${OHA:-oha}"
WRK2="${WRK2:-wrk2}"
K6="${K6:-k6}"
VEGETA="${VEGETA:-vegeta}"
H2LOAD="${H2LOAD:-h2load}"
WRK="${WRK:-wrk}"
TCPDUMP="${TCPDUMP:-tcpdump}"
# The open-loop tools, and wrk, the closed loop.
TOOLS="${TOOLS:-paila oha wrk2 k6 vegeta h2load wrk}"
MEASURES="${MEASURES:-accuracy ceiling}"
RATES="${RATES:-1000 10000 50000}"
# Each stall is `none`, or `<stall ms>/<period ms>` as stall_server takes them.
STALLS="${STALLS:-none 50/1000}"
# Close steps above 100,000 req/s: in Compare run 47449763088, paila, oha and h2load each held
# 100,000 and not 200,000. Steps of 10,000 req/s from 10,000 to 50,000: in run 47541681150, k6
# and vegeta reached 40,000 req/s at 50,000, and the ladder gave each 10,000.
# Steps at 2,000 and 5,000: in run 47553757233, k6 on one core reached 9,500 req/s at 10,000, and
# the ladder gave it 1,000. Steps of 10,000 req/s from 50,000 to 150,000: in that run paila and
# wrk2 on one core each held 125,000 and not 150,000, and four tools on x86-64 each held 75,000.
CEILING_RATES="${CEILING_RATES:-1000 2000 5000 10000 20000 30000 40000 50000 60000 70000 80000 90000 100000 110000 120000 130000 140000 150000 175000 200000 250000 275000 300000 325000 350000 400000}"
RUN_SECONDS="${RUN_SECONDS:-10}"
CONNECTIONS="${CONNECTIONS:-32}"
ROUNDS="${ROUNDS:-1}"
SERVER_CORES="${SERVER_CORES:-0}"
# One server fills its core near 160,000 req/s over h11. With two servers and a tool on two cores,
# the servers were over 90% busy at paila's and wrk2's first rate not held (run 47541681150), so
# the ladder found the servers' limit. Three servers and a tool on one core leave the servers
# room, and the ladder then finds the tool's limit, as a rate for one core. The ceiling runs have
# no capture, so the capture core is free for a server.
CEILING_SERVER_CORES="${CEILING_SERVER_CORES:-0,1,2}"
CEILING_TOOL_CORES="${CEILING_TOOL_CORES:-3}"
CAPTURE_CORE="${CAPTURE_CORE:-1}"
TOOL_CORES="${TOOL_CORES:-2,3}"
# 1 keeps each capture and each tool's file of requests, which take hundreds of MB.
KEEP_RAW="${KEEP_RAW:-0}"
# The fewest cores the layout needs: one for the server, one for the capture and two for the tool
# in the accuracy runs, and three for the servers and one for the tool in the ceiling runs.
readonly cores_min=4
# The bytes tcpdump keeps of each packet, and its buffer in KiB.
readonly snap_bytes=128
readonly capture_buffer_kib=131072
# The seconds past tcpdump's block timeout of 1 s before it stops (capture_stop).
readonly capture_settle_seconds=1.5
# The tries, 50 ms apart, for a server or tcpdump to say that it listens.
readonly listen_tries=200

mkdir -p "$out/runs" || exit 1
: >"$out/missing.txt"
clock_ticks="$(getconf CLK_TCK)"
present=()
server_pids=()
capture_pid=""
capture_file=""
port=""
verdict=""

# Runs a command as root: directly for root, and through `sudo -n` otherwise.
as_root() {
  if [ "$(id -u)" = 0 ]; then "$@"; else sudo -n "$@"; fi
}

program_of() {
  case "$1" in
    paila) echo "$PAILA" ;; oha) echo "$OHA" ;; wrk2) echo "$WRK2" ;; k6) echo "$K6" ;;
    vegeta) echo "$VEGETA" ;; h2load) echo "$H2LOAD" ;; wrk) echo "$WRK" ;;
  esac
}

# Prints the version line of a tool.
version_of() {
  local program
  program="$(program_of "$1")"
  case "$1" in
    paila | oha) "$program" --version 2>&1 | head -1 ;;
    wrk2 | wrk) "$program" -v 2>&1 | head -1 ;;
    k6) "$program" version 2>&1 | head -1 ;;
    vegeta) "$program" -version 2>&1 | tr '\n' ' ' ;;
    h2load) "$program" --version 2>&1 | head -1 ;;
  esac
}

# The CPUs that share each physical core: "0,2 1,3" with two threads a core, "0 1 2 3" with one.
core_threads() {
  local threads
  threads="$(cat /sys/devices/system/cpu/cpu[0-9]*/topology/thread_siblings_list 2>/dev/null | sort -u | tr '\n' ' ' || true)"
  threads="${threads% }"
  echo "${threads:-unknown}"
}

# What runs this machine: a hypervisor's name, or `none` on hardware.
virtualization() {
  local name
  name="$(systemd-detect-virt 2>/dev/null)"
  echo "${name:-unknown}"
}

record_machine() {
  local model
  model="$(sed -n 's/^model name[[:space:]]*:[[:space:]]*//p' /proc/cpuinfo | head -1)"
  [ -n "$model" ] || model="$(lscpu 2>/dev/null | sed -n 's/^Model name:[[:space:]]*//p' | head -1)"
  {
    echo "system: $(uname -srm)"
    echo "kernel: $(uname -v)"
    echo "cpu: ${model:-unknown}"
    echo "cores: $(nproc)"
    echo "threads of each core: $(core_threads)"
    echo "virtualization: $(virtualization)"
    echo "host: ${RUNNER_LABEL:-$(uname -n)}"
    echo "date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } >"$out/machine.txt"
  paila_source "$here" >"$out/source.txt"
  {
    for name in TOOLS MEASURES RATES STALLS CEILING_RATES RUN_SECONDS CONNECTIONS ROUNDS \
      SERVER_CORES CEILING_SERVER_CORES CAPTURE_CORE TOOL_CORES CEILING_TOOL_CORES; do
      echo "$name=${!name}"
    done
  } >"$out/settings.env"
}

find_tools() {
  : >"$out/versions.txt"
  for tool in $TOOLS; do
    if command -v "$(program_of "$tool")" >/dev/null 2>&1; then
      present+=("$tool")
      echo "$tool: $(version_of "$tool")" >>"$out/versions.txt"
    else
      echo "$tool: no program at $(program_of "$tool")" >>"$out/missing.txt"
    fi
  done
  if [[ " $MEASURES " == *" accuracy "* ]]; then
    if ! command -v "$TCPDUMP" >/dev/null 2>&1; then
      echo "accuracy: no tcpdump at $TCPDUMP" >>"$out/missing.txt"
      MEASURES="${MEASURES//accuracy/}"
    elif ! as_root true 2>/dev/null; then
      echo "accuracy: tcpdump needs root or sudo -n" >>"$out/missing.txt"
      MEASURES="${MEASURES//accuracy/}"
    else
      echo "tcpdump: $("$TCPDUMP" --version 2>&1 | head -1)" >>"$out/versions.txt"
    fi
  fi
}

# Waits for `listening on port <port>` or tcpdump's `listening on` in a log.
wait_for_line() {
  for _ in $(seq "$listen_tries"); do
    grep -q "$2" "$1" 2>/dev/null && return 0
    sleep 0.05
  done
  echo "compare.sh: no line '$2' in $1" >&2
  return 1
}

# Starts one server on each core of a list, all on one port, with a stall or none. With a folder
# as the third argument, each server keeps its arrivals in `arrivals-<index>.bin` there, and
# writes them when servers_stop ends it.
servers_start() {
  local stall="$1" folder="${3:-}" cores index stall_arguments=() kept=()
  [ "$stall" = none ] || stall_arguments=("${stall%/*}" "${stall#*/}")
  IFS=, read -r -a cores <<<"$2"
  server_pids=()
  [ -z "$folder" ] || kept=(--arrivals "$folder/arrivals-0.bin")
  taskset -c "${cores[0]}" "$STALL_SERVER" "${kept[@]}" "${stall_arguments[@]}" >"$work/server-0.log" 2>&1 &
  server_pids+=($!)
  wait_for_line "$work/server-0.log" "listening on port" || return 1
  port="$(sed -n 's/.*listening on port \([0-9]*\).*/\1/p' "$work/server-0.log" | head -1)"
  for ((index = 1; index < ${#cores[@]}; index++)); do
    [ -z "$folder" ] || kept=(--arrivals "$folder/arrivals-$index.bin")
    taskset -c "${cores[index]}" "$STALL_SERVER" --port "$port" "${kept[@]}" "${stall_arguments[@]}" \
      >"$work/server-$index.log" 2>&1 &
    server_pids+=($!)
    wait_for_line "$work/server-$index.log" "listening on port" || return 1
  done
}

servers_stop() {
  kill "${server_pids[@]}" 2>/dev/null
  wait "${server_pids[@]}" 2>/dev/null
  server_pids=()
}

# The CPU time of the servers so far, in clock ticks.
server_ticks() {
  local total=0 pid
  for pid in "${server_pids[@]}"; do
    total=$((total + $(awk '{print $14 + $15}' "/proc/$pid/stat")))
  done
  echo "$total"
}

# The CPU time that the hypervisor kept from this machine's CPUs so far, in clock ticks: the
# eighth time of the `cpu` line of /proc/stat (proc_stat(5), steal).
steal_ticks() {
  awk '$1 == "cpu" { print $9; exit }' /proc/stat
}

# Starts tcpdump on the capture core. As root it runs directly, and otherwise through `sudo -n`,
# and then capture_stop finds it by the file it writes.
capture_start() {
  local arguments=(taskset -c "$CAPTURE_CORE" "$TCPDUMP" -i lo -nn -s "$snap_bytes"
    -B "$capture_buffer_kib" --time-stamp-precision nano -Z root -w "$1" "tcp port $port")
  capture_file="$1"
  if [ "$(id -u)" = 0 ]; then "${arguments[@]}" 2>"$2" & else sudo -n "${arguments[@]}" 2>"$2" & fi
  capture_pid=$!
  wait_for_line "$2" "listening on"
}

# Stops tcpdump with SIGINT. tcpdump loses the packets of the kernel's block that it has not
# taken yet, and the kernel hands a block over after 1 s at most, so it waits that long first.
capture_stop() {
  sleep "$capture_settle_seconds"
  if [ "$(id -u)" = 0 ]; then
    kill -INT "$capture_pid" 2>/dev/null
  else
    sudo -n pkill -INT -f -- "-w $capture_file" 2>/dev/null
  fi
  wait "$capture_pid" 2>/dev/null
  capture_pid=""
}

# The rate of each connection, for h2load's --rps.
per_connection_rate() {
  awk -v rate="$1" -v connections="$CONNECTIONS" 'BEGIN { printf "%.6f", rate / connections }'
}

# Sets `command` to the tool's command line at a rate, against the server's port. The tool runs
# on `tool_cores`, with one thread or one worker on each where the tool takes that count.
tool_command() {
  local tool="$1" rate="$2" dir="$3" url="http://127.0.0.1:$port/ok" program
  program="$(program_of "$tool")"
  case "$tool" in
    paila) command=("$program" -r "$rate" -d "${RUN_SECONDS}s" -c "$CONNECTIONS" --cpus "$tool_cores"
      --format json "$url") ;;
    oha) command=("$program" --no-tui -z "${RUN_SECONDS}s" -q "$rate" --latency-correction
      -c "$CONNECTIONS" --output-format json "$url") ;;
    wrk2) command=("$program" -t "$tool_threads" -c "$CONNECTIONS" -d "${RUN_SECONDS}s" -R "$rate"
      --latency "$url") ;;
    k6) command=("$program" run --quiet --no-color --no-usage-report -e "URL=$url" -e "RATE=$rate"
      -e "SECONDS=$RUN_SECONDS" -e "CONNECTIONS=$CONNECTIONS" -e "SUMMARY=$dir/k6-summary.json"
      "$here/k6_constant_rate.js") ;;
    vegeta)
      printf 'GET %s\n' "$url" >"$dir/targets.txt"
      command=("$program" attack -targets="$dir/targets.txt" -rate="${rate}/1s"
        -duration="${RUN_SECONDS}s" -connections="$CONNECTIONS" -max-connections="$CONNECTIONS"
        -output="$dir/results.bin") ;;
    h2load) command=("$program" --h1 -c "$CONNECTIONS" -t "$tool_threads" -D "$RUN_SECONDS"
      --rps="$(per_connection_rate "$rate")" --log-file="$dir/h2load.tsv" "$url") ;;
    wrk) command=("$program" -t "$tool_threads" -c "$CONNECTIONS" -d "${RUN_SECONDS}s" --latency "$url") ;;
  esac
}

# Runs a tool on a list of cores, timed, with a limit of three times its seconds and 30 s more.
run_tool() {
  local tool="$1" rate="$2" dir="$3" tool_cores="$4" tool_threads command=()
  tool_threads="$(awk -F, '{print NF}' <<<"$tool_cores")"
  tool_command "$tool" "$rate" "$dir"
  python3 "$here/run_timed.py" "$dir/cpu.json" timeout -k 5 $((RUN_SECONDS * 3 + 30)) \
    taskset -c "$tool_cores" "${command[@]}" >"$dir/tool.out" 2>"$dir/tool.err"
  if [ "$tool" = vegeta ] && [ -f "$dir/results.bin" ]; then
    "$VEGETA" encode -to csv "$dir/results.bin" >"$dir/results.csv"
    rm -f "$dir/results.bin"
  fi
}

write_run_json() {
  local measure="$1" tool="$2" rate="$3" stall="$4" round="$5" dir="$6" ticks="$7" server_cores="$8"
  local tool_cores="$9" steal="${10}" server_seconds steal_seconds
  server_seconds="$(awk -v ticks="$ticks" -v per="$clock_ticks" 'BEGIN { printf "%.3f", ticks / per }')"
  steal_seconds="$(awk -v ticks="$steal" -v per="$clock_ticks" 'BEGIN { printf "%.3f", ticks / per }')"
  printf '{"measure": "%s", "tool": "%s", "rate": %s, "stall": "%s", "round": %s, "seconds": %s,' \
    "$measure" "$tool" "$rate" "$stall" "$round" "$RUN_SECONDS" >"$dir/run.json"
  printf ' "connections": %s, "toolCores": "%s", "serverCores": "%s", "captureCore": %s,' \
    "$CONNECTIONS" "$tool_cores" "$server_cores" "$([ "$measure" = accuracy ] && echo "$CAPTURE_CORE" || echo null)" >>"$dir/run.json"
  printf ' "serverSeconds": %s, "stealSeconds": %s, "port": %s}\n' "$server_seconds" "$steal_seconds" \
    "$port" >>"$dir/run.json"
}

# Removes the files of requests that the record no longer needs.
drop_raw() {
  [ "$KEEP_RAW" = 1 ] && return 0
  rm -f "$1/wire.pcap" "$1/results.csv" "$1/h2load.tsv" "$1"/arrivals-*.bin
}

run_accuracy() {
  local tool="$1" rate="$2" stall="$3" round="$4" dir before steal skip kept=""
  dir="$out/runs/accuracy-$tool-$rate-${stall//\//-}-r$round"
  mkdir -p "$dir"
  # A stall holds each request before its route, so the server's instants are right with none alone.
  [ "$stall" = none ] && kept="$dir"
  servers_start "$stall" "$SERVER_CORES" "$kept" || { servers_stop; return 1; }
  if ! capture_start "$dir/wire.pcap" "$dir/capture.err"; then
    capture_stop
    servers_stop
    return 1
  fi
  before="$(server_ticks)"
  steal="$(steal_ticks)"
  run_tool "$tool" "$rate" "$dir" "$TOOL_CORES"
  write_run_json accuracy "$tool" "$rate" "$stall" "$round" "$dir" $(($(server_ticks) - before)) \
    "$SERVER_CORES" "$TOOL_CORES" $(($(steal_ticks) - steal))
  capture_stop
  servers_stop
  skip="$(python3 "$here/tool_output.py" skip "$dir")"
  python3 "$here/pcap_latency.py" "$dir/wire.pcap" --port "$port" --rate "$rate" --skip "$skip" \
    --output "$dir/wire.json" 2>"$dir/wire.err"
  [ -z "$kept" ] || python3 "$here/arrivals.py" "$dir" --rate "$rate" --skip "$skip" 2>"$dir/arrivals.err"
  python3 "$here/tool_output.py" result "$dir"
  drop_raw "$dir"
}

# Runs a tool at one rate with no capture, and sets `verdict` to `held`, `late`, `short` or
# `not-held`.
ceiling_run() {
  local tool="$1" rate="$2" round="$3" measure="${4:-ceiling}" dir before steal kept=""
  verdict=not-held
  dir="$out/runs/$measure-$tool-$rate-none-r$round"
  mkdir -p "$dir"
  # A closed loop has no plan, so its run keeps no arrivals.
  [ "$measure" = ceiling ] && kept="$dir"
  servers_start none "$CEILING_SERVER_CORES" "$kept" || { servers_stop; return 1; }
  before="$(server_ticks)"
  steal="$(steal_ticks)"
  run_tool "$tool" "$rate" "$dir" "$CEILING_TOOL_CORES"
  write_run_json "$measure" "$tool" "$rate" none "$round" "$dir" $(($(server_ticks) - before)) \
    "$CEILING_SERVER_CORES" "$CEILING_TOOL_CORES" $(($(steal_ticks) - steal))
  servers_stop
  [ -z "$kept" ] || python3 "$here/arrivals.py" "$dir" --rate "$rate" \
    --skip "$(python3 "$here/tool_output.py" skip "$dir")" 2>"$dir/arrivals.err"
  python3 "$here/tool_output.py" result "$dir"
  drop_raw "$dir"
  verdict="$(python3 "$here/tool_output.py" verdict "$dir")"
}

# Runs a tool at one rate of the ceiling, and sets `verdict` to `held`, `late` or `not-held`. A run
# that is on time and not complete sent for a part of its seconds, as wrk2 does when its loop waits
# 1 s at its start. Such a run stays as the measure `short`, and the rate runs once more.
run_ceiling() {
  local tool="$1" rate="$2" round="$3" measure="${4:-ceiling}" dir
  ceiling_run "$@"
  [ "$verdict" = short ] || return 0
  dir="$out/runs/$measure-$tool-$rate-none-r$round"
  python3 "$here/tool_output.py" short "$dir"
  mv "$dir" "$out/runs/short-$tool-$rate-none-r$round"
  ceiling_run "$@"
  [ "$verdict" != short ] || verdict=not-held
}

# Prints the open-loop tools that are present, from the round's own first tool.
tools_in_turn() {
  local round="$1" open=() tool index
  for tool in "${present[@]}"; do [ "$tool" = wrk ] || open+=("$tool"); done
  [ ${#open[@]} -gt 0 ] || return 0
  for ((index = 0; index < ${#open[@]}; index++)); do
    echo "${open[(index + round - 1) % ${#open[@]}]}"
  done
}

accuracy_round() {
  local round="$1" stall rate tool
  for stall in $STALLS; do
    for rate in $RATES; do
      for tool in $(tools_in_turn "$round"); do
        run_accuracy "$tool" "$rate" "$stall" "$round"
      done
    done
  done
}

ceiling_round() {
  local round="$1" rate tool active=()
  mapfile -t active < <(tools_in_turn "$round")
  for rate in $CEILING_RATES; do
    [ ${#active[@]} -gt 0 ] || break
    local next=()
    for tool in "${active[@]}"; do
      run_ceiling "$tool" "$rate" "$round"
      # A late run is complete, and a tool's lateness need not rise with its rate.
      case "$verdict" in held | late) next+=("$tool") ;; esac
    done
    active=("${next[@]+"${next[@]}"}")
  done
  if [[ " ${present[*]} " == *" wrk "* ]]; then
    run_ceiling wrk 0 "$round" closed
  fi
}

if [ "$(nproc)" -lt "$cores_min" ]; then
  echo "compare.sh: the layout needs $cores_min cores, and this machine has $(nproc)" >&2
  exit 1
fi
work="$(mktemp -d)"
trap 'servers_stop; [ -z "$capture_pid" ] || capture_stop; rm -rf "$work"' EXIT
record_machine
find_tools
for round in $(seq "$ROUNDS"); do
  [[ " $MEASURES " == *" accuracy "* ]] && accuracy_round "$round"
  [[ " $MEASURES " == *" ceiling "* ]] && ceiling_round "$round"
done
python3 "$here/report.py" "$out" "$out/report.md"
python3 "$here/chart.py" "$out" "$out/charts"
