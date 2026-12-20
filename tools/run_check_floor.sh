# run_check_floor.sh: the run of tools/run_check.sh that holds the floor of a response's time from
# its send instant, which the script sources. It reads the script's `run`, `here`, `scratch`,
# `origin`, `port`, `spoken`, `start_server` and `stop_server`.

# The run's rate and connections, and the requests of each connection over h2 and h3. A tick then
# hands the kernel the sends of many requests in one system call. In a ReleaseSafe build in a
# container of 4 cores, each of three rounds over h11, h2 and h3 read 7 to 1,318 responses that
# came back inside that call (measured on 2026-12-20).
readonly floor_rate=64000
readonly floor_connections=64
readonly floor_streams=4

# A server that never stalls, under 64,000 req/s for 2 s. tools/run_check_floor.py holds each
# response's time from its send to 1 µs or more.
floor_run() {
  local per_connection=()
  if [ "$spoken" != h11 ]; then per_connection=(-s "$floor_streams"); fi
  start_server
  run -r "$floor_rate" -d 2s -c "$floor_connections" "${per_connection[@]}" --format json "$origin:$port/ok" >"$scratch/floor.json"
  stop_server
  python3 "$here/run_check_floor.py" "$scratch/floor.json" "$spoken"
}
