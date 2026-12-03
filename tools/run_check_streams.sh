# run_check_streams.sh: the runs of tools/run_check.sh that fill a connection's window, which the
# script sources. They read the script's `run`, `check`, `scratch`, `origin`, `port`, `spoken`,
# `over_tls`, `start_server` and `stop_server`.
#
# A connection holds 16 requests over h11, the depth of colibri's pipeline, and 100 over h2 and
# h3, what one client connection of colibri holds (decision 2 as amended).
readonly pipeline_max=16
readonly streams_max=100

# The widest window of the protocol that the check speaks.
widest() {
  if [ "$spoken" = h11 ]; then echo "$pipeline_max"; else echo "$streams_max"; fi
}

# A server that stops for 50 ms once a second, under 4,000 req/s.
window_runs() {
  start_server 50 1000
  # The most requests of a connection, at once on each of 4. One worker holds the 4, so their
  # slots share its memory. A stall plans 200 requests, more than the window of one connection
  # holds, so each connection fills its own slots.
  run -r 4000 -d 2s -c 4 -s "$(widest)" --workers 1 --format json "$origin:$port/ok" >"$scratch/wide.json"
  python3 "$check" plain "$scratch/wide.json" 8000 4 "$spoken"
  # One connection. Over TLS the 16 requests run no check, since no protocol changes it.
  if [ "$over_tls" = 0 ]; then
    # 16 requests at once: each stall leaves 16 in flight, so the p99.9 from the send holds the
    # stall, and the p99 does not. A plan that starts inside the server's first stall sees four
    # stalls, 64 requests: at 4,000 req/s that is 0.53% of them, and three stalls are 0.4%. At
    # 2,000 req/s four stalls passed 1% and the p99 held one.
    run -r 4000 -d 3s -c 1 -s "$pipeline_max" --format json "$origin:$port/ok" >"$scratch/streams.json"
    python3 "$check" streams "$scratch/streams.json" 12000 1
  fi
  if [ "$spoken" != h11 ]; then
    # 100 streams at once: each stall leaves about 100 requests in flight for 25 ms or more, and
    # the plan sees two stalls at least, 1.7% of its requests. So the p99 from the send holds a
    # stall, which 16 streams cannot do.
    run -r 4000 -d 3s -c 1 -s "$streams_max" --format json "$origin:$port/ok" >"$scratch/wide_stall.json"
    python3 "$check" wide "$scratch/wide_stall.json" 12000 1
  fi
  stop_server
}
