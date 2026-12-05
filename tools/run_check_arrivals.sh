# run_check_arrivals.sh: the run of tools/run_check.sh that holds `stall_server --arrivals`, which
# the script sources. It reads the script's `run`, `scratch`, `origin`, `port`, `here`,
# `start_server` and `server_pid`. bench/compare reads a server's arrivals for how late a tool
# sends.

# A server that keeps its arrivals, under 500 req/s for 2 s on 4 connections. SIGTERM ends it
# with status 0, and its file then holds each request of the run and of the preamble.
arrivals_run() {
  local status=0
  start_server --arrivals "$scratch/arrivals.bin"
  run -r 500 -d 2s -c 4 --format json "$origin:$port/ok" >"$scratch/arrivals.json"
  kill "$server_pid"
  wait "$server_pid" || status=$?
  server_pid=""
  if [ "$status" -ne 0 ]; then
    echo "run_check.sh: a server with --arrivals ended with status $status at SIGTERM, and not 0" >&2
    exit 1
  fi
  python3 "$here/run_check_arrivals.py" "$scratch/arrivals.json" "$scratch/arrivals.bin" 1000 4 2
}
