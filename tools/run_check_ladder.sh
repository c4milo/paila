# run_check_ladder.sh: the ladder runs of tools/run_check.sh (decision 34), which sources this
# file. They read the script's `run`, `window`, `check`, `scratch`, `origin`, `port`, `shape` and
# `connections`.
#
# A ladder of rates runs on the connections of the preamble. `/slow` holds the server's loop for
# 200 µs a request, so the server answers 5,000 req/s at most: 1k and 2k hold, and 8k answers too
# few of its requests in its time. The ladder then plans no request at 16k.
ladder_runs() {
  local slow="$origin:$port/slow"
  window 8
  run -r 1k,2k,8k,16k --bound p99=10ms -d 1s "${shape[@]}" --format json "$slow" >"$scratch/ladder.json"
  python3 "$check" laddered "$scratch/ladder.json" 1000,2000,8000,16000 held,held,requests "$connections"
  # Each request takes 200 µs or more, so the first step passes a p50 of 100 µs, and none held.
  run -r 500,1k --bound p50=100us -d 1s "${shape[@]}" --format json "$slow" >"$scratch/ladder_bound.json"
  python3 "$check" laddered "$scratch/ladder_bound.json" 500,1000 bound "$connections"
  # Each step holds, and the output reports the last. The warm-up runs once, at the first rate.
  run -r 500,1k,2k --bound p99.9=1s -d 1s --warmup 1s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/ladder_last.json"
  python3 "$check" laddered "$scratch/ladder_last.json" 500,1000,2000 held,held,held "$connections"
  # With no bound, each step runs, and no step is judged. A Debug build's verdict names the tool
  # at the first step, so this run's warm-up shows in any build that `started` follows it.
  run -r 500,1k -d 1s --warmup 1s "${shape[@]}" --format json "$origin:$port/ok" >"$scratch/ladder_free.json"
  python3 "$check" laddered "$scratch/ladder_free.json" 500,1000 -,- "$connections"
}
