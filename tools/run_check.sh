#!/usr/bin/env bash
#
# run_check.sh: check 2 of docs/design.md §14, and INV-1, over one protocol. It runs paila
# against `stall_server`, a test-only server on colibri's own loop, and holds each run's JSON to
# tools/run_check.py.
#
#   tools/run_check.sh <paila> <stall_server> <h11 | h2 | h11-tls | h2-tls | h3>
#
# `zig build <protocol>-check` builds both programs and runs this script. It needs bash and
# python3. Each server binds a port that the system chooses, so two runs on one machine do not
# collide. Over TLS the server holds the test-only identity of tools/testdata/tls/, and the
# script runs the checks of the trust in place of those that no protocol changes.
set -euo pipefail
# tools/run_check.py imports the files beside it: Python writes no cache of them into the tree.
export PYTHONDONTWRITEBYTECODE=1

readonly paila="$1"
readonly stall_server="$2"
readonly protocol="$3"
readonly here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
readonly check="$here/run_check.py"
# The ladder runs (decision 34), which read this script's functions and variables.
# shellcheck source=run_check_ladder.sh
source "$here/run_check_ladder.sh"
readonly identity="$here/testdata/tls/identity"
# The requests the script waits for, 0.1 s apart, before it gives up on a server.
readonly ready_tries=100
# The requests of one h2 connection in each run but the widest, and the most of a connection:
# streams of h2, or the depth of an h11 pipeline.
readonly streams=4
readonly streams_max=16
# The most bytes of a body that `-D` reads: `body_bytes_max` of src/constants.zig.
readonly body_bytes_max=1048576
# The connections of the run under `--cpus`: more than the one core it names, so the run shows
# that one worker serves them all.
readonly placed_connections=4
# The connections of the run that reads the kernel's UDP counters: a handshake each.
readonly datagram_connections=16
# The parts of 10 bytes in the path of the run that sends batches: a path of 900 bytes.
readonly long_path_parts=90

# The version each run speaks, the flag that names it, and the version of the other route.
case "$protocol" in
  h11 | h11-tls)
    spoken=h11
    other=h2
    version=()
    ;;
  h2 | h2-tls)
    spoken=h2
    other=h11
    version=(--http-version 2)
    ;;
  h3)
    spoken=h3
    other=h2
    version=(--http-version 3)
    ;;
  *)
    echo "run_check.sh: $protocol is no protocol of this check" >&2
    exit 2
    ;;
esac
# The scheme and the host of each URL, the trust of each run, and the server's flags. The
# identity names localhost, and a chain check matches a name alone.
case "$protocol" in
  *-tls | h3)
    over_tls=1
    origin="https://localhost"
    trust=(--cacert "$identity.bundle.pem")
    server_flags=(--tls)
    ;;
  *)
    over_tls=0
    origin="http://127.0.0.1"
    trust=()
    server_flags=()
    ;;
esac

scratch="$(mktemp -d)"
server_pid=""
cleanup() {
  if [ -n "$server_pid" ]; then kill "$server_pid" 2>/dev/null || true; fi
  rm -rf "$scratch"
}
trap cleanup EXIT

# Starts the server with <arguments>, and sets `port` once it says it listens.
start_server() {
  "$stall_server" "${server_flags[@]}" "$@" >"$scratch/server.log" 2>&1 &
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

# Stops the server, and waits until its port refuses a connection. A server's io_uring ring
# outlives its process for a moment, and its listening socket then completes a handshake and
# drops it: a run would name the cause `closed`, and not `refused`.
stop_server() {
  kill "$server_pid" 2>/dev/null || true
  wait "$server_pid" 2>/dev/null || true
  server_pid=""
  for _ in $(seq "$ready_tries"); do
    if ! (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null; then return 0; fi
    sleep 0.1
  done
  echo "run_check.sh: port $port still takes connections after its server stopped" >&2
  exit 1
}

# Sets `shape` to the flags of a run that holds <window> requests at once, and `connections` to
# the connections it opens: over h11 one connection for each request, and over h2 up to `streams`
# requests on each.
window() {
  if [ "$spoken" = h11 ]; then
    connections=$1
    shape=(-c "$connections")
  else
    local each=$(($1 < streams ? $1 : streams))
    connections=$(($1 / each))
    shape=(-c "$connections" -s "$each")
  fi
}

# Runs paila over the check's version, with the check's trust.
run() {
  "$paila" "${version[@]}" "${trust[@]}" "$@"
}

# Runs paila with <arguments>, which must end with <status>, print <message> to stderr and
# print no result.
refused() {
  local expected="$1" message="$2" status=0
  shift 2
  "$paila" "${version[@]}" "$@" >"$scratch/refused.json" 2>"$scratch/refused.txt" || status=$?
  if [ "$status" -ne "$expected" ] || ! grep -qF -- "$message" "$scratch/refused.txt" || [ -s "$scratch/refused.json" ]; then
    echo "run_check.sh: a run that must end with status $expected and '$message' ended with $status:" >&2
    cat "$scratch/refused.txt" >&2
    exit 1
  fi
}

# A run under `--cpus` (decision 22), on Linux: while it runs, one thread of the program may run
# on the named core alone. The core is the last one that this script may run on.
placed_run() {
  if [ ! -r /proc/self/status ]; then return 0; fi
  local core held="" pid
  core="$(python3 -c 'import os; print(max(os.sched_getaffinity(0)))')"
  # The program itself in the background, and no function around it: `$!` is then its id.
  "$paila" "${version[@]}" "${trust[@]}" -r 100 -d 2s -c "$placed_connections" --cpus "$core" --format json "$origin:$port/ok" >"$scratch/placed.json" &
  pid=$!
  sleep 1
  held="$(cat /proc/"$pid"/task/*/status 2>/dev/null | sed -n 's/^Cpus_allowed_list:[[:space:]]*//p' | tr '\n' ' ')"
  wait "$pid"
  python3 "$check" placed "$scratch/placed.json" 200 "$core" "$held"
}

# A server that closes each connection after 50 responses (decision 26), over h11: the clients
# open their connections again, and the output counts them.
reconnect_run() {
  local closing_pid closing_port status=0
  python3 "$here/closing_server.py" >"$scratch/closing.log" 2>&1 &
  closing_pid=$!
  for _ in $(seq "$ready_tries"); do
    closing_port="$(sed -n 's/^listening on port \([0-9]*\)$/\1/p' "$scratch/closing.log")"
    if [ -n "$closing_port" ]; then break; fi
    sleep 0.1
  done
  run -r 400 -d 1s -c 2 --format json "$origin:$closing_port/ok" >"$scratch/reconnect.json"
  kill "$closing_pid" 2>/dev/null || true
  wait "$closing_pid" 2>/dev/null || true
  python3 "$check" reconnected "$scratch/reconnect.json" 400 2
  # A server that answers the preamble alone (decision 27): each request times out, the report
  # is written, and the run exits with 3.
  python3 "$here/closing_server.py" --silent >"$scratch/silent.log" 2>&1 &
  closing_pid=$!
  closing_port=""
  for _ in $(seq "$ready_tries"); do
    closing_port="$(sed -n 's/^listening on port \([0-9]*\)$/\1/p' "$scratch/silent.log")"
    if [ -n "$closing_port" ]; then break; fi
    sleep 0.1
  done
  run -r 50 -d 1s -t 100ms -c 1 --format json "$origin:$closing_port/ok" >"$scratch/silent.json" || status=$?
  kill "$closing_pid" 2>/dev/null || true
  wait "$closing_pid" 2>/dev/null || true
  if [ "$status" -ne 3 ]; then
    echo "run_check.sh: a run with no response ended with status $status, not 3" >&2
    exit 1
  fi
  python3 "$check" unanswered "$scratch/silent.json" 50 0
}

# A low rate (decision 28): the sends leave on time, and only --busy-poll holds a core. The
# polled run's warm-up counts in no CPU share (decision 23).
woke_runs() {
  window 2
  run -r 200 -d 2s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/woke.json"
  python3 "$check" woke "$scratch/woke.json" 400 0
  run -r 50 -d 1s --warmup 1s -c 1 --busy-poll --format json "$origin:$port/ok" >"$scratch/polled.json"
  python3 "$check" woke "$scratch/polled.json" 50 1
}

# A terminal (decision 29): color and the live line, and each way to turn them off. Each run
# names its environment, whatever the caller's holds.
painted_runs() {
  local url="$origin:$port/ok" flags=(-r 200 -d 1s -c 2)
  local tty=(env -u NO_COLOR TERM=xterm-256color python3 "$here/tty_run.py" "$scratch/tty.out")
  "${tty[@]}" "$paila" "${flags[@]}" --progress live "$url"
  python3 "$check" painted "$scratch/tty.out" 1 live
  NO_COLOR=1 TERM=xterm-256color python3 "$here/tty_run.py" "$scratch/tty.out" "$paila" "${flags[@]}" --progress live "$url"
  python3 "$check" painted "$scratch/tty.out" 0 lines
  # https://no-color.org: an empty NO_COLOR asks for nothing.
  NO_COLOR= TERM=xterm-256color python3 "$here/tty_run.py" "$scratch/tty.out" "$paila" "${flags[@]}" --progress live "$url"
  python3 "$check" painted "$scratch/tty.out" 1 live
  env -u NO_COLOR TERM=dumb python3 "$here/tty_run.py" "$scratch/tty.out" "$paila" "${flags[@]}" --progress live "$url"
  python3 "$check" painted "$scratch/tty.out" 0 lines
  "${tty[@]}" "$paila" "${flags[@]}" --progress live --color never "$url"
  python3 "$check" painted "$scratch/tty.out" 0 lines
  "${tty[@]}" "$paila" "${flags[@]}" --progress lines "$url"
  python3 "$check" painted "$scratch/tty.out" 1 lines
  # Decision 32: with no --progress, a terminal shows the live line, or one line a second where it
  # takes none, and --progress none shows nothing.
  "${tty[@]}" "$paila" "${flags[@]}" "$url"
  python3 "$check" painted "$scratch/tty.out" 1 live
  NO_COLOR=1 TERM=xterm-256color python3 "$here/tty_run.py" "$scratch/tty.out" "$paila" "${flags[@]}" "$url"
  python3 "$check" painted "$scratch/tty.out" 0 lines
  "${tty[@]}" "$paila" "${flags[@]}" --progress none "$url"
  python3 "$check" painted "$scratch/tty.out" 1 none
  # A pipe gets the plain text, and --color always colors it there, NO_COLOR or not. With no
  # --progress it gets no progress, as a script read before decision 32.
  env -u NO_COLOR "$paila" "${flags[@]}" --progress live "$url" >"$scratch/piped.out" 2>&1
  python3 "$check" painted "$scratch/piped.out" 0 lines
  NO_COLOR=1 "$paila" "${flags[@]}" --progress live --color always "$url" >"$scratch/piped.out" 2>&1
  python3 "$check" painted "$scratch/piped.out" 1 lines
  env -u NO_COLOR "$paila" "${flags[@]}" "$url" >"$scratch/piped.out" 2>&1
  python3 "$check" painted "$scratch/piped.out" 0 none
  # Decision 33: with no argument, the program prints its help and exits 0, painted in a
  # terminal and plain through a pipe.
  "${tty[@]}" "$paila"
  python3 "$check" helped "$scratch/tty.out" 1
  env -u NO_COLOR "$paila" >"$scratch/help.out"
  python3 "$check" helped "$scratch/help.out" 0
}

# What each request carries (decision 24). The server's `/post` answers 200 to a POST or a PUT
# with the header, the content type and the body of the check, and 400 to another.
posted_runs() {
  local carried=(-H "X-Paila: a check" --content-type text/plain) body="the body of the check"
  window 2
  run -r 200 -d 1s "${shape[@]}" "${carried[@]}" --body "$body" --format json "$origin:$port/post" >"$scratch/post.json"
  python3 "$check" posted "$scratch/post.json" 200 200 POST
  # The body from a file, under another method.
  printf '%s' "$body" >"$scratch/body.txt"
  run -r 200 -d 1s "${shape[@]}" "${carried[@]}" -X PUT --body-file "$scratch/body.txt" --format json "$origin:$port/post" >"$scratch/put.json"
  python3 "$check" posted "$scratch/put.json" 200 200 PUT
  # Another body, and another header's value: the route answers 400 to each.
  run -r 200 -d 1s "${shape[@]}" "${carried[@]}" --body "another body, 21 long" --format json "$origin:$port/post" >"$scratch/body.json"
  python3 "$check" posted "$scratch/body.json" 200 400 POST
  run -r 200 -d 1s "${shape[@]}" -H "x-paila: other" --content-type text/plain --body "$body" --format json "$origin:$port/post" >"$scratch/header.json"
  python3 "$check" posted "$scratch/header.json" 200 400 POST
  # A header that the client writes itself, and a file past a body's bytes, stop the run.
  refused 2 "the client writes this header itself" -H "Host: other" -r 200 -d 1s "${shape[@]}" "$origin:$port/ok"
  head -c $((body_bytes_max + 1)) /dev/zero >"$scratch/long.bin"
  refused 2 "the file holds over $body_bytes_max bytes" "${trust[@]}" --body-file "$scratch/long.bin" -r 200 -d 1s "${shape[@]}" "$origin:$port/post"
}

# gRPC calls (decision 31): over h2 and h3, each response's grpc-status counts, from its trailers
# or from its head alone. Over h11 the tool refuses --grpc.
grpc_runs() {
  window 2
  if [ "$spoken" = h11 ]; then
    refused 2 "gRPC runs over h2 or h3" --grpc --http-version 1.1 -r 200 -d 1s "${shape[@]}" "$origin:$port/grpc"
    return
  fi
  run -r 200 -d 1s "${shape[@]}" --grpc --body "a gRPC message" --format json "$origin:$port/grpc" >"$scratch/grpc.json"
  python3 "$check" grpc "$scratch/grpc.json" 200 0
  # A warm-up's calls count in no status (decision 23).
  run -r 200 -d 1s --warmup 1s "${shape[@]}" --grpc --format json "$origin:$port/grpc-unavailable" >"$scratch/grpc_head.json"
  python3 "$check" grpc "$scratch/grpc_head.json" 200 14
  # A server that answers no gRPC status: `/post` answers 400 to the call.
  run -r 200 -d 1s "${shape[@]}" --grpc --format json "$origin:$port/post" >"$scratch/grpc_none.json"
  python3 "$check" grpc "$scratch/grpc_none.json" 200 none
}

# The patterns of a plan's instants (decision 25). Each run's rows hold the requests that the
# pattern planned in each second.
pattern_runs() {
  window 8
  # A burst of 100 each 500 ms: 200 requests in each second.
  run --bursts 100/500ms -d 2s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/bursts.json"
  python3 "$check" patterned "$scratch/bursts.json" bursts 200,200
  # A line from 100 to 500 req/s over 2 s: 200 in the first second and 400 in the second.
  run -r 100 --ramp-to 500 -d 2s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/ramp.json"
  python3 "$check" patterned "$scratch/ramp.json" ramp 200,400
  # Random instants at 1,000 req/s, twice with one seed: each second near 1,000, and both
  # runs alike.
  run -r 1000 --arrivals random --seed 7 -d 2s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/random.json"
  python3 "$check" patterned "$scratch/random.json" random/7 1000,1000
  run -r 1000 --arrivals random --seed 7 -d 2s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/random_again.json"
  python3 "$check" same-plan "$scratch/random.json" "$scratch/random_again.json"
}

# The runs that no trust changes, which the check makes in cleartext alone.
# Decision 32: a server whose first answers take 1.5 s. A terminal shows the connections while
# their preambles run, and --progress lines through a pipe shows them once a second.
connecting_runs() {
  local flags=(-r 200 -d 1s -c 2)
  start_server 1500 4000
  env -u NO_COLOR TERM=xterm-256color python3 "$here/tty_run.py" "$scratch/tty.out" "$paila" "${flags[@]}" "$origin:$port/ok"
  python3 "$check" connecting "$scratch/tty.out" live
  stop_server
  start_server 1500 4000
  "$paila" "${flags[@]}" --progress lines "$origin:$port/ok" >/dev/null 2>"$scratch/connecting.txt"
  python3 "$check" connecting "$scratch/connecting.txt" lines
  stop_server
}

cleartext_runs() {
  if [ "$spoken" = h11 ]; then placed_run; fi
  if [ "$spoken" = h11 ]; then reconnect_run; fi
  if [ "$spoken" = h11 ]; then woke_runs; fi
  if [ "$spoken" = h11 ]; then painted_runs; fi
  # One URL from a file, with the flags of a load that a script runs.
  printf '%s:%s/ok\n\n%s:%s/ok\n' "$origin" "$port" "$origin" "$port" >"$scratch/urls.txt"
  window 4
  run --progress lines --urls "$scratch/urls.txt" -d 1s -r 1000 \
    --workers 4 "${shape[@]}" --format json >"$scratch/flags.json" 2>"$scratch/progress.txt"
  python3 "$check" plain "$scratch/flags.json" 1000 "$connections" "$spoken"
  if ! grep -r "req/s  lateness mean" "$scratch/progress.txt"; then
    echo "run_check.sh: --progress lines printed no line" >&2
    cat "$scratch/progress.txt" >&2
    exit 1
  fi
  # A URL file longer than the tool reads: the tool stops, and cuts no file silently.
  { cat "$scratch/urls.txt"; head -c 9000000 /dev/zero | tr '\0' '\n'; } >"$scratch/long.txt"
  window 4
  refused 2 "the file holds over" --urls "$scratch/long.txt" -r 100 -d 1s "${shape[@]}" --format json
  # 64 requests at once, and as many workers asked as connections: one worker a core at most.
  window 64
  run -r 640 -d 1s "${shape[@]}" --workers "$connections" --format json "$origin:$port/ok" >"$scratch/workers.json"
  python3 "$check" workers "$scratch/workers.json" 640 "$connections"
  # The text summary names each part, and says which side was the limit.
  window 2
  run -r 500 -d 1s "${shape[@]}" "$origin:$port/ok" >"$scratch/plain.txt"
  for word in "offered    500 req/s for 1 s: 500 requests" "  status     200: 500" "  errors     none" "  limit      "; do
    if ! grep -qF -- "$word" "$scratch/plain.txt"; then
      echo "run_check.sh: the text summary lacks: $word" >&2
      cat "$scratch/plain.txt" >&2
      exit 1
    fi
  done
  # Two URLs, one of a route and one of no route: the requests ask for them in turn, half each.
  printf '%s:%s/ok\n%s:%s/none\n' "$origin" "$port" "$origin" "$port" >"$scratch/two.txt"
  window 4
  run --urls "$scratch/two.txt" -r 1000 -d 1s "${shape[@]}" --format json >"$scratch/two.json"
  python3 "$check" halves "$scratch/two.json" 1000 404
  # A rate far past one request at a time: the queue fills and refuses, and the drain ends with
  # requests left. Each one has its cause, and INV-1 holds.
  window 1
  run -r 2000000 -d 1s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/overload.json"
  python3 "$check" overload "$scratch/overload.json" 2000000 1
  # A route the server does not have answers 404: each request ends answered, with that status.
  window 2
  run -r 200 -d 1s "${shape[@]}" --format json "$origin:$port/none" >"$scratch/missing.json"
  python3 "$check" status "$scratch/missing.json" 200 404
  # The route of the other version answers 505: the server tells the two apart.
  run -r 200 -d 1s "${shape[@]}" --format json "$origin:$port/$other" >"$scratch/other.json"
  python3 "$check" status "$scratch/other.json" 200 505
}

# The runs of the trust (decision 9), against a server whose identity no system trusts.
trust_runs() {
  local pin wrong_pin
  pin="$(cat "$identity.pin")"
  wrong_pin="00${pin:2}"
  window 2
  # The server's key alone, under --pin-only: no chain, date or name is judged, so an address
  # serves as the host.
  "$paila" "${version[@]}" --pin-only --pin "$pin" -r 200 -d 1s "${shape[@]}" --format json "https://127.0.0.1:$port/$spoken" >"$scratch/pinned.json"
  python3 "$check" plain "$scratch/pinned.json" 200 "$connections" "$spoken"
  refused 1 "no connection passed its preamble" --pin-only --pin "$wrong_pin" -r 200 -d 1s "${shape[@]}" --format json "https://127.0.0.1:$port/ok"
  # The anchors and a pin: the chain must also carry the pinned key.
  run --pin "$pin" -r 200 -d 1s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/both.json"
  python3 "$check" plain "$scratch/both.json" 200 "$connections" "$spoken"
  refused 1 "no connection passed its preamble" "${trust[@]}" --pin "$wrong_pin" -r 200 -d 1s "${shape[@]}" --format json "$origin:$port/ok"
  # The system's trust store does not hold the test CA, and neither does a bundle of another.
  (
    unset SSL_CERT_FILE
    refused 1 "no connection passed its preamble" -r 200 -d 1s "${shape[@]}" --format json "$origin:$port/ok"
  )
  # A chain check matches a name alone, a bundle must be one, and a named file must exist.
  refused 2 "needs --pin-only --pin" "${trust[@]}" -r 200 -d 1s "${shape[@]}" --format json "https://127.0.0.1:$port/ok"
  refused 2 "no CA bundle in PEM" --cacert "$identity.key.pem" -r 200 -d 1s "${shape[@]}" --format json "$origin:$port/ok"
  refused 2 "cannot be read" --cacert "$scratch/none.pem" -r 200 -d 1s "${shape[@]}" --format json "$origin:$port/ok"
}

# The UDP datagrams that the kernel delivered and sent, and the IP packets that carried ECT(0).
datagram_counts() {
  awk '/^Udp: [A-Z]/ { for (i = 2; i <= NF; i++) { if ($i == "InDatagrams") into = i; if ($i == "OutDatagrams") out = i } }
       /^Udp: [0-9]/ { printf "%s %s ", $into, $out }' /proc/net/snmp
  awk '/^IpExt: [A-Z]/ { for (i = 2; i <= NF; i++) if ($i == "InECT0Pkts") marked = i }
       /^IpExt: [0-9]/ { print $marked }' /proc/net/netstat
}

# The UDP sockets of h3 (decision 20), by the kernel's counters, which Linux alone has: each
# datagram carries ECT(0), and the sockets coalesce what the server sends as one batch.
datagram_runs() {
  if [ ! -r /proc/net/snmp ] || [ ! -r /proc/net/netstat ]; then return 0; fi
  local before after
  before="$(datagram_counts)"
  run -r 1000 -d 1s -c "$datagram_connections" --format json "$origin:$port/ok" >"$scratch/datagrams.json"
  after="$(datagram_counts)"
  python3 "$check" datagrams "$scratch/datagrams.json" 1000 "$datagram_connections" "$before" "$after"
  # A rate far past the server's, with a path that fills most of a datagram: each turn of the
  # one connection has several datagrams to send, and they go out as one batch of segments.
  local path
  path="$(printf 'a1b2c3d4e5%.0s' $(seq "$long_path_parts"))"
  before="$(datagram_counts)"
  run -r 2000000 -d 1s -c 1 -s "$streams_max" --format json "$origin:$port/$path" >"$scratch/batches.json"
  after="$(datagram_counts)"
  python3 "$check" batches "$scratch/batches.json" 2000000 404 "$before" "$after"
}

# A server that never stalls. The first URL answers 200 to the check's version alone, so the
# run shows which version it spoke.
start_server
window 8
run -r 2000 -d 2s "${shape[@]}" --format json "$origin:$port/$spoken" >"$scratch/plain.json" 2>"$scratch/plain.txt"
# The run's stderr holds the build's line when the build is no release (decision 22).
PAILA_STDERR="$scratch/plain.txt" python3 "$check" plain "$scratch/plain.json" 4000 "$connections" "$spoken"
# A warm-up of 1 s before 2 measured seconds (decision 23): its 1,000 requests count in their
# row and in the warm-up alone.
window 4
run -r 1000 -d 2s --warmup 1s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/warmed.json"
python3 "$check" warmed "$scratch/warmed.json" 2000 1000
posted_runs
grpc_runs
pattern_runs
ladder_runs
if [ "$over_tls" = 1 ]; then trust_runs; else cleartext_runs; fi
# The most requests of a connection: 16 at once on each of 4, streams of h2 or a pipeline of h11.
run -r 4000 -d 1s -c 4 -s "$streams_max" --format json "$origin:$port/ok" >"$scratch/wide.json"
python3 "$check" plain "$scratch/wide.json" 4000 4 "$spoken"
if [ "$spoken" = h3 ]; then datagram_runs; fi
stop_server

if [ "$over_tls" = 0 ]; then
  # A port with no server: no connection passes its preamble, and the plan does not start.
  window 2
  # The message names the cause of each preamble's failure (decision 27).
  refused 1 "so the plan did not start: refused: $connections" -r 100 -d 1s "${shape[@]}" --format json "$origin:$port/ok"

  # A server that ends in the middle of a run: each request after it fails or is refused, each
  # cause has a name, and INV-1 still holds.
  start_server
  window 4
  run -r 1000 -d 2s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/dies.json" &
  paila_pid=$!
  sleep 0.7
  stop_server
  wait "$paila_pid"
  python3 "$check" dies "$scratch/dies.json" 2000 "$connections"
fi

# Check 2: a server that stops for 50 ms once a second, under 2,000 req/s with 2 requests at once.
start_server 50 1000
window 2
run -r 2000 -d 3s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/stall.json"
python3 "$check" stall "$scratch/stall.json" 6000 "$connections"
stop_server

if [ "$spoken" = h11 ] && [ "$over_tls" = 0 ]; then connecting_runs; fi

# A timeout of 100 ms against a server that stops for 300 ms each second (decision 26).
start_server 300 1000
window 2
run -r 1000 -d 2s -t 100ms "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/timeout.json"
python3 "$check" timed-out "$scratch/timeout.json" 2000 0.1
stop_server

if [ "$over_tls" = 0 ]; then
  # One connection holds its 16 requests at once: each stall leaves 16 requests in flight, so
  # the p99.9 from the send holds the stall, and the p99 does not. A plan that starts inside the
  # server's first stall sees four stalls, 64 requests: at 4,000 req/s that is 0.53% of them, and
  # three stalls are 0.4%. At 2,000 req/s four stalls passed 1% and the p99 held one.
  start_server 50 1000
  run -r 4000 -d 3s -c 1 -s "$streams_max" --format json "$origin:$port/ok" >"$scratch/streams.json"
  python3 "$check" streams "$scratch/streams.json" 12000 1
  stop_server
fi
echo "run_check.sh: each check passed over $protocol"
