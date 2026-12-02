#!/usr/bin/env bash
#
# run_check.sh: check 2 of docs/design.md §14, and INV-1, over one protocol in cleartext. It runs
# paila against `stall_server`, a test-only server on colibri's own loop, and holds each run's
# JSON to tools/run_check.py.
#
#   tools/run_check.sh <paila> <stall_server> <h11 | h2>
#
# `zig build h11-check` and `zig build h2-check` build both programs and run this script. It needs
# bash and python3. Each server binds a port that the system chooses, so two runs on one machine
# do not collide.
set -euo pipefail

readonly paila="$1"
readonly stall_server="$2"
readonly protocol="$3"
readonly check="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/run_check.py"
# The requests the script waits for, 0.1 s apart, before it gives up on a server.
readonly ready_tries=100
# The streams of one h2 connection in each run but the widest, and the most of a connection:
# streams of h2, or the depth of an h11 pipeline.
readonly streams=4
readonly streams_max=16

# Sets `shape` to the flags of a run that holds <window> requests at once, and `connections` to
# the connections it opens: over h11 one connection for each request, and over h2 up to `streams`
# requests on each. `version` holds the flag that names the protocol.
window() {
  case "$protocol" in
    h11)
      version=()
      connections=$1
      shape=(-c "$connections")
      ;;
    h2)
      version=(--http2)
      local each=$(($1 < streams ? $1 : streams))
      connections=$(($1 / each))
      shape=(--http2 -c "$connections" -p "$each")
      ;;
    *)
      echo "run_check.sh: $protocol is no protocol of this check" >&2
      exit 2
      ;;
  esac
}

scratch="$(mktemp -d)"
server_pid=""
cleanup() {
  if [ -n "$server_pid" ]; then kill "$server_pid" 2>/dev/null || true; fi
  rm -rf "$scratch"
}
trap cleanup EXIT

# Starts the server with <arguments>, and sets `port` once it says it listens.
start_server() {
  "$stall_server" "$@" >"$scratch/server.log" 2>&1 &
  server_pid=$!
  for _ in $(seq "$ready_tries"); do
    port="$(sed -n 's/^listening on port \([0-9]*\)$/\1/p' "$scratch/server.log")"
    if [ -n "$port" ]; then return 0; fi
    sleep 0.1
  done
  echo "run_check.sh: the server did not start" >&2
  cat "$scratch/server.log" >&2
  exit 1
}

stop_server() {
  kill "$server_pid" 2>/dev/null || true
  wait "$server_pid" 2>/dev/null || true
  server_pid=""
}

# A server that never stalls: each request gets 200, over one URL and over a file of two. The
# first URL answers 200 to the check's protocol alone, so the run shows which one it spoke.
start_server
window 8
"$paila" -q 2000 -z 2s "${shape[@]}" --output-format json "http://127.0.0.1:${port}/${protocol}" >"$scratch/plain.json"
python3 "$check" plain "$scratch/plain.json" 4000 "$connections" "$protocol"
printf 'http://127.0.0.1:%s/ok\n\nhttp://127.0.0.1:%s/ok\n' "$port" "$port" >"$scratch/urls.txt"
window 4
"$paila" --no-tui --urls-from-file "$scratch/urls.txt" -z 1s -q 1000 --latency-correction \
  --worker-threads 4 "${shape[@]}" --output-format json --progress >"$scratch/flags.json" 2>"$scratch/progress.txt"
python3 "$check" plain "$scratch/flags.json" 1000 "$connections" "$protocol"
if ! grep -q "req/s  lateness mean" "$scratch/progress.txt"; then
  echo "run_check.sh: --progress printed no line" >&2
  cat "$scratch/progress.txt" >&2
  exit 1
fi
# 64 requests at once, and as many workers asked as connections: one worker a core at most runs.
window 64
"$paila" -q 640 -z 1s "${shape[@]}" --worker-threads "$connections" --output-format json "http://127.0.0.1:${port}/ok" >"$scratch/workers.json"
python3 "$check" workers "$scratch/workers.json" 640 "$connections"
# The text summary names each part, and says which side was the limit.
window 2
"$paila" -q 500 -z 1s "${shape[@]}" "http://127.0.0.1:${port}/ok" >"$scratch/plain.txt"
for word in "offered    500 req/s for 1 s: 500 requests" "  status     200: 500" "  errors     none" "  limit      "; do
  if ! grep -qF -- "$word" "$scratch/plain.txt"; then
    echo "run_check.sh: the text summary lacks: $word" >&2
    cat "$scratch/plain.txt" >&2
    exit 1
  fi
done
# Two URLs, one of a route and one of no route: the requests ask for them in turn, half each.
printf 'http://127.0.0.1:%s/ok\nhttp://127.0.0.1:%s/none\n' "$port" "$port" >"$scratch/two.txt"
window 4
"$paila" --urls-from-file "$scratch/two.txt" -q 1000 -z 1s "${shape[@]}" --output-format json >"$scratch/two.json"
python3 "$check" halves "$scratch/two.json" 1000 404
# A rate far past one request at a time: the queue fills and refuses, and the drain ends with
# requests left. Each one has its cause, and INV-1 holds.
window 1
"$paila" -q 2000000 -z 1s "${shape[@]}" --output-format json "http://127.0.0.1:${port}/ok" >"$scratch/overload.json"
python3 "$check" overload "$scratch/overload.json" 2000000 1
# A route the server does not have answers 404: each request ends answered, with that status.
window 2
"$paila" -q 200 -z 1s "${shape[@]}" --output-format json "http://127.0.0.1:${port}/none" >"$scratch/missing.json"
python3 "$check" status "$scratch/missing.json" 200 404
# The route of the other version answers 505: the server tells the two apart.
case "$protocol" in h11) other=h2 ;; *) other=h11 ;; esac
"$paila" -q 200 -z 1s "${shape[@]}" --output-format json "http://127.0.0.1:${port}/${other}" >"$scratch/other.json"
python3 "$check" status "$scratch/other.json" 200 505
# The most requests of a connection: 16 at once on each of 4, streams of h2 or a pipeline of h11.
"$paila" -q 4000 -z 1s "${version[@]}" -c 4 -p "$streams_max" --output-format json "http://127.0.0.1:${port}/ok" >"$scratch/wide.json"
python3 "$check" plain "$scratch/wide.json" 4000 4 "$protocol"
stop_server

# A port with no server: no connection passes its preamble, and the plan does not start.
status=0
window 2
"$paila" -q 100 -z 1s "${shape[@]}" --output-format json "http://127.0.0.1:${port}/ok" >"$scratch/closed.json" 2>"$scratch/closed.txt" || status=$?
if [ "$status" -ne 1 ] || ! grep -q "no connection passed its preamble" "$scratch/closed.txt" || [ -s "$scratch/closed.json" ]; then
  echo "run_check.sh: a run with no server ended with status $status" >&2
  cat "$scratch/closed.txt" >&2
  exit 1
fi

# A server that ends in the middle of a run: each request after it fails or is refused, each
# cause has a name, and INV-1 still holds.
start_server
window 4
"$paila" -q 1000 -z 2s "${shape[@]}" --output-format json "http://127.0.0.1:${port}/ok" >"$scratch/dies.json" &
paila_pid=$!
sleep 0.7
stop_server
wait "$paila_pid"
python3 "$check" dies "$scratch/dies.json" 2000 "$connections"

# Check 2: a server that stops for 50 ms once a second, under 2,000 req/s with 2 requests at once.
start_server 50 1000
window 2
"$paila" -q 2000 -z 3s "${shape[@]}" --output-format json "http://127.0.0.1:${port}/ok" >"$scratch/stall.json"
python3 "$check" stall "$scratch/stall.json" 6000 "$connections"
stop_server

# One connection holds its 16 requests at once: each stall leaves 16 requests in flight, so the
# p99.9 from the send holds the stall, and the p99 does not.
start_server 50 1000
"$paila" -q 2000 -z 3s "${version[@]}" -c 1 -p "$streams_max" --output-format json "http://127.0.0.1:${port}/ok" >"$scratch/streams.json"
python3 "$check" streams "$scratch/streams.json" 6000 1
stop_server
echo "run_check.sh: each check passed over $protocol"
