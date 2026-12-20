# paila design

paila is an open-loop HTTP load generator in Zig 0.16, on colibri's client and Rotor's loop.
It exists for colibri's latency benchmark. The name is Colombian: "¡paila!" is what a person says
when something is over and nothing more can be done, as for a server past its limit. The owner
chose the name on 2026-12-01.

Each section says what the tool does, and [docs/decisions.md](decisions.md) says what each choice
beat. [§13](#13-build-plan) records each step's check as the step meets it. A sentence that
states a speed is a prior to measure, and says so.

## 1. Thesis and scope

colibri's latency chart loads each server at fixed rates with `oha --latency-correction`
(colibri design §8 step 13f). colibri's step 13 records what that load cannot measure:

- On the judge, oha on 2 cores reaches about 166,000 req/s over h2, while colibri's server uses
  30% of its core. The top rates measure oha.
- A third core for oha moved that limit about 20%, to near 200,000 req/s, with colibri's core at
  35% (colibri design §8 step 13f.8, "A third core for oha"). So more cores do not remove the
  limit.
- oha sends nothing for 2 ms to 58 ms at each power of two of its request count, and plans no
  request in that time (run
  [42932463587](https://github.com/c4milo/colibri/actions/runs/42932463587)). Its p99.9 measures
  those stops.
- oha waits about 33 ms after each TCP connect before its ClientHello (run
  [42857194699](https://github.com/c4milo/colibri/actions/runs/42857194699)). A 5 s load over TLS
  measures that start.
- h2load is about 6 times faster, but it times each request from its send and not from a plan.

The thesis: below the rate where a server's core fills, the tool is never the limit, and when the
tool is the limit, its output says so.

In scope for version one:

- Requests on a plan, open loop, over h11, h2 in cleartext, h2 over TLS 1.3 and h3: at a fixed
  rate, in a pattern of decision 25, which step 11d brought into scope, or in a ladder of rates
  on the same connections, which step 12 brought into scope (decision 34). Each
  is a GET, or carries the method, the headers and the body of the command line (step 11c).
- The flags and the JSON fields that colibri's `bench/run_latency.sh` and
  `bench/report_latency.py` use.
- A text summary for a person, and a `--progress` line each second.

Out of scope for version one:

- The downloads of `bench/run_bulk.sh`, and a live terminal UI. Step 11c brought the methods
  other than GET into scope.
- A closed loop, where the next request waits for the last response.
- More than one origin in a run, and a name looked up more than once. The tool resolves the
  host of its URLs once, at the start (decision 19).
- A response body of more than `response_body_bytes_max` bytes ([§12](#12-named-limits)).

## 2. Terms

Each term below has one meaning in this project, and the code uses the same word.

- **The plan.** The instants at which the tool intends to send. Request `i` has the planned
  instant `start_ns + i * 1_000_000_000 / rate`, in integer arithmetic, for `i` from 0 to
  `rate * seconds - 1`. The plan depends on `start_ns`, the rate and the seconds alone. No event
  of the run moves it.
- **The start.** `start_ns`, an instant on the workers' clock after the preamble ends.
- **The preamble.** Before the start, each connection sends one request, as the plan's are
  (decision 24), and waits for its response. So each connection is open, and its TLS handshake is complete, before the plan runs. The
  preamble's requests enter no histogram.
- **The window.** The requests that the tool may have in flight at once: `-s` for each
  connection, 1 when absent. Over h2 and h3 they are streams. Over h11 they are a pipeline: the
  connection sends them one after another before the first response (RFC 9112 §9.3.2,
  decision 18).
- **The queue.** A request whose planned instant came while its worker's window was full waits in
  that worker's queue, oldest first. The queue holds `queue_requests_max` requests.
- **The send instant.** The reading of the loop's clock at the start of the tick that hands the
  request's bytes to the kernel ([§7](#7-a-workers-cycle)).
- **Send lateness.** The send instant minus the planned instant. It holds the time in the queue.
- **Latency.** The instant the response ends minus the planned instant. It holds the send
  lateness. The response ends at the clock read after the tick that returned its last bytes
  ([§7](#7-a-workers-cycle), decision 36).
- **The drain.** After the last planned instant, the tool waits for the requests in flight and in
  the queue, for `drain_ns_max` at most.

Each planned request ends in exactly one of four ways, and the tool counts each:

| End | Meaning | Where the output counts it |
| --- | --- | --- |
| answered | A response arrived whole. | `statusCodeDistribution`, the latency histogram |
| failed | colibri ended the exchange with no response. | `errorDistribution`, by colibri's result |
| refused | The queue was full at the planned instant. | `errorDistribution`, as `queue full` |
| unanswered | No response came before the drain ended. | `errorDistribution`, as `no response` |

**INV-1.** `planned == answered + failed + refused + unanswered`, for each worker and for the
run. The report halts when it does not hold.

## 3. What the tool takes from colibri and Rotor

The tool imports colibri's one module, `colibri`, from a release by URL and hash: v0.26.5, commit
`38871322`. It imports nothing of colibri's source tree. It depends on stdx at the commit that
colibri pins, with the options that colibri passes, so the build holds one stdx. For its own loop
it depends on Rotor at the commit that colibri v0.26.5 pins, `02004e5`, the Rotor that colibri's
own hosts run on. It resolves a host name with cocuyo v0.9.1, commit `cac6df3`: the library, and
its engine over Rotor, into which the build binds that same Rotor (decision 19). As a dependency
cocuyo fetches nothing else.

- **One `colibri.Client(capacity, .hosted)` for each connection.** A hosted client does no I/O. It
  writes operations, and the tool's Rotor adapter does each one and gives back its completion
  (colibri decision 159). A worker holds its share of the connections, each a client of its own.
  An h2 pool opens one connection (RFC 9113 §9.1), and a pool holds one QUIC connection, so one
  client is one connection for each protocol.
- **Two client types.** h11 and h2, in cleartext and over TLS:
  `.{ .quic = false, .tcp_connections = 1, .requests = 16 }`, with `protocols` that allow one of
  the two. A pool of one connection pipelines over h11 (colibri decision 88). h3:
  `.{ .quic = true, .tcp_connections = 1, .requests = 16 }`, with `protocols` that allow h3
  alone.
- **The calls.** `init`, `request`, `turn`, `complete`, `shutdown`, `stopped` and `deinit`, and
  the handler's `on_finished` and `on_connected`. The tool calls no other name of the client.
- **One `rotor.Loop` for each worker thread.** The worker calls `submit`, `tick` and `now_ns`,
  `rotor.sync` for its sockets, and a datagram group for h3. Workers share no loop, no connection
  and no histogram.
- **Time.** Each instant is `loop.now_ns()`, which a tick reads once ([§7](#7-a-workers-cycle)),
  but a response's end. The worker reads the loop's clock again after a tick that returned events
  (decision 36).
  The pure modules take each instant as a parameter, as colibri's do.

colibri v0.25.0 lacked three things the request asks for, and v0.26.0 gives the first.
[§16](#16-rulings-and-open-questions) holds the ruling on each.

1. **A client connection held 16 requests at once.** In v0.25.0,
   `client.constants.limits.requests_max` sized each connection's slots, and a program did not
   set it. v0.26.0 adds `connection_requests`, 100 at most. The tool sets it to 16 when `-s` is
   16 or less, and to 100 otherwise (decision 2 as amended on 2026-12-04). So `-s` is 100 at most
   over h2 and h3, and 16 over h11, the depth of colibri's pipeline. The bench's 512 requests at
   once are `-c 8 -s 64` here, as oha's `-c 8 -p 64` (decision 2 as amended).
2. **No trust accepts any key.** `tls.Trust` is `web_pki` or `pins`. So the tool has no flag
   that verifies nothing. The default trust needs nothing new: `tls.pem.anchors` reads a CA bundle,
   and a TLS value holds 256 anchors.
3. **`colibri.Client` takes whole bodies.** A response longer than its buffer ends `too_large`.
   Version one bounds the body, which the bench's 3 bytes fit.

## 4. Module graph

One program. Each module is a folder under `src/`, declared in `build/modules.zig` with its
imports, so the build holds the direction. The program's module, `paila`, is the one exception:
its root is `src/main.zig`, and its files sit beside it in `src/`, where a reader looks first (the
owner's ruling of 2026-12-02).

| Module | Imports | What it holds |
| --- | --- | --- |
| `histogram` | nothing | The log-linear histogram, its merge and its percentiles. |
| `plan` | nothing | The schedule, the queue, the window, and `Pacer`, which joins them. |
| `arguments` | nothing | The command line, parsed from slices into `Options`. |
| `urls` | nothing | The URL file's bytes, parsed into one origin and its paths. |
| `verdict` | nothing | The rule of [§9](#9-the-limit-the-tool-or-the-server). |
| `report` | `histogram`, `verdict` | The JSON, the text summary and the progress line, through `*std.Io.Writer`. |
| `worker` | `plan`, `histogram`, `colibri`, `rotor`, `stdx` | One worker: its loop, its Rotor adapter, its clients and its counters. |
| `paila` | each module above, `rotor`, `cocuyo`, `cocuyo_rotor` | `main`: the server's address, the trust, the memory, the threads, the start, the merge. |

`histogram`, `plan`, `arguments`, `urls`, `verdict` and `report` read no clock, make no system
call and allocate nothing. Their tests pass each instant as a value, which is the clock that the
tests control (check 1).

A test-only program, `tools/stall_server.zig`, serves on `colibri.Server` and stops for a time
once a period (check 2). It takes colibri with `.rotor = true`, which the program does not, and
no module imports it.

## 5. The schedule

- The pattern of the planned instants is `even` by default, and one of three others on the
  command line (decision 25):
  - `even`: request `i` is planned `i / rate` after the start.
  - `bursts`: `--bursts <n>/<time>` plans `n` requests at one instant, each `time`. The rate
    is their count over their period.
  - `ramp`: the rate changes in a line from `-r` to `--ramp-to` over the plan's seconds.
    Request `i` is planned where the line's count reaches `i`.
  - `random`: the gaps between one worker's requests are drawn from `--seed`, exponential with
    a mean of `workers / rate`, so the arrivals are a Poisson process. A run with the same seed
    and the same workers plans the same instants.
  Each instant is a function of the command line, and no event of a run moves one.
- The rate `-r` and the seconds `-d` give `count = rate * seconds` requests, or what the
  pattern plans in them.
- Request `i` belongs to worker `i mod workers`. A worker's requests are then `workers / rate`
  apart, and the workers together send one request each `1 / rate`.
- Request `i` asks for URL `i mod urls`. oha picks each URL at random; a cycle gives each URL the
  same share and needs no random source.
- A worker reads its schedule with `Schedule.next_planned_ns()` and `Schedule.take()`. Both are
  pure: the schedule holds the next index and nothing of the clock.
- The schedule never waits for a response. A worker that returns from a stall of any cause finds
  each instant that passed, and takes each request with its own planned instant.
- The workers' loops read one monotonic clock. Each worker publishes its reading when its
  preamble ends. The main thread sets `start_ns` to the latest reading plus `start_margin_ns`,
  and stores it in one cell. A worker that waits for the start reads that cell each
  `start_poll_ns`. No worker reads it after the start.

## 6. The window and the queue

A worker owns its connections, their streams and one queue. Nothing moves between workers.

1. At a planned instant the worker looks for a free stream, on its connections in turn.
2. With a free stream, it hands the request to that connection's client at once.
3. With none, it puts the request in its queue. The entry holds the planned instant and the
   URL's index: 16 bytes.
4. With a full queue, the request ends `refused`.
5. When a response ends, its stream takes the oldest queued request before the handler returns.

The tool keeps its own count of each connection's requests in flight, and hands a client no more
than its window. So colibri's pool never holds a request that the tool does not count as sent.
One case stays out of the tool's sight: a server whose stream limit is under `-s`. colibri then
holds the request, the send instant reads early, and the latency stays correct.

## 7. A worker's cycle

A worker repeats five steps. `now_ns` is one reading for the whole cycle, and `end_ns` the end of
each response that the cycle completes.

1. **Tick.** `loop.tick(&events, wait_ns)` makes the cycle's one system call. It hands the
   kernel each operation that the last cycle submitted, and returns the completions that are
   ready.
   - `wait_ns` is 0 while an operation waits to go to the kernel, or a client's turn asked for
     `.now`.
   - Otherwise it is the time to the earliest of: the next planned instant, each client's `Wait`,
     and the end of the drain.
2. **Read the clock.** `now_ns = loop.now_ns()`. After a tick that returned events, the worker
   reads the loop's clock again into `end_ns`. After a tick with none, `end_ns` is `now_ns`.
3. **Stamp the sends.** Each request whose send operation this tick handed to the kernel gets
   `now_ns` as its send instant, and the worker records its send lateness.
4. **Complete.** Each event becomes a `colibri.Completion` for its client:
   `client.complete(&completion, now_ns)`.
5. **Plan and turn.** The worker takes each request whose planned instant is at or before
   `now_ns` ([§6](#6-the-window-and-the-queue)). Then it calls `client.turn(now_ns, &operations)`
   for each client that had a completion or a request, and submits what the turn wrote.
   `on_finished` runs inside the turn: it records `end_ns - planned_ns` as the latency, counts
   the status, and frees the stream.

What each instant means, and its error:

- **A response's end** is the clock read after the tick that returned its last bytes. `now_ns`
  of a tick that polled is its start, before the system call that returns its completions. A
  response stamped with it read early by up to that call, and one whose request left in the
  same call read 0 from its send (decision 36). A tick that returned no events keeps `now_ns`:
  a response that a turn completes from bytes already received ended before it.
- **A send instant** needs the reading at the start of the tick that submits the send. `now_ns`
  after a tick is that reading only when the tick did not block. So a tick with an operation to
  submit never blocks: the worker polls first, and blocks in a second tick with nothing to
  submit. Decision 5 holds the cost and the alternative.
- **A stamp covers a connection's requests together.** colibri writes one send for the bytes a
  connection owes. The worker stamps each request that the client took before the turn that
  wrote that send.

A worker blocks in the kernel when it has nothing to do, so its CPU time counts its work
(decision 6). Each worker sets its timer slack to 1 ns at its start. By recall, Linux otherwise
lets a timed wait end up to 50 µs late, and step 5 measures what the slack changes.

A core that slept still wakes late on a virtual machine, by 121 µs at p50 after 2.5 ms on the
machine of step 5. So a worker's timed wait ends `wake_margin_ns` before its deadline, and the
worker polls the loop from there to it (decision 28). With `--busy-poll` the worker never
blocks: it reads each response when it lands, and holds its core for the whole run.

## 8. Histograms

Each worker holds five histograms, each one fixed array, and the main thread adds them at the
end:

| Histogram | One value for each |
| --- | --- |
| latency | answered request |
| from send | answered request: the response's end minus the send instant |
| send lateness | sent request |
| send lateness, not queued | sent request that found a free stream on an open connection at its planned instant |
| queue wait | request that waited in the queue |

- **Layout.** Log-linear, with 3 significant digits from 1 µs to 60 s. Values up to 2,047 µs
  have a counter each, 1 µs wide. Each power of two above has 1,024 counters. That is 17,408
  counters of 8 bytes, 136 KiB for each histogram.
- **Record.** One index from the count of leading zeros and a shift, and one add. No branch
  reads the clock or another worker's memory.
- **Outside the range.** A value under 1 µs counts in the first counter. A value over 60 s
  counts in the last, and in `over_range`.
- **Beside the counters.** The exact least value, greatest value, count and sum, so the minimum,
  the maximum and the mean have no bucket error.
- **A percentile** is the upper bound of the counter where the running count reaches
  `ceil(q * count)`. Its error is under 1 µs or 0.1% of the value, whichever is more.
- **Merge.** Counter by counter. The test holds the merge of two histograms to one histogram
  that recorded both sets of values.

Nothing allocates after the start. The main thread maps each worker's memory once, from the
counts on the command line, each under its named limit.

The main thread holds the sum of one step, the sum of the step that the output reports, and
the latency histogram of each step of a ladder (decision 34 as amended on 2026-12-20): 136 KiB
a step, 4.3 MiB at `ladder_steps_max`. A page holds memory only once a step writes it.

## 9. The limit: the tool or the server

The output says which side set what the run measured, and writes what the rule read
(decision 21). The rule reads two shares:

- `late`: of the requests that found a free stream on an open connection at their planned
  instant, the share that left `tool_lateness_ns_max`, 100 µs, late or more. No wait for a
  stream or a connection is in that lateness, so it is the worker's own. `late` holds from
  `tool_late_share_max`, 0.1.
- `waited`: of the planned requests, the share that found no free stream or no open connection
  at their planned instant: they waited in the queue, the full queue refused them, or their
  connection had to connect again after a timeout or the server's close. A request that waited
  and then had no response counts once. `waited` holds from `server_waited_share_max`, 0.1.

| `late` | `waited` | The line says |
| --- | --- | --- |
| yes | any | the tool was the limit, with the share of its late sends |
| no | yes | the server was the limit, with the share of the requests that waited |
| no | no | no limit, with both shares |

A share under a tenth names no side: one request in a thousand that leaves late, or that waits
behind one slow response, is the machine's noise. The output still shows it. When the tool was
not the limit and the p99.9 of its own lateness is 100 µs or more, a second line says that the
latency past p99 holds the tool's lateness.

The rule reads no CPU time. A worker that has a request due inside its timer's slack does not
sleep, so from about 100,000 req/s its CPU share reads near 1 while it holds its plan. A worker
that has no time left sends late, and `late` reads that. The output keeps each worker's share.

The tool cannot see the server's core. `bench/report_latency.py` can, from the `.busy` file, and
keeps its own rule beside this one.

## 10. Command line

```text
paila [flags] [<url>]
```

| Flag | Meaning |
| --- | --- |
| `-r`, `--rate <rate>[,<rate>...]` | The requests a second, for all workers together: a whole number, with `k` or `M` for thousands or millions. Required, but with bursts. A list of 2 to 32 rates, each higher than the one before, makes a ladder: one step a rate, each `-d` seconds, on the same connections (decision 34). |
| `--bound <percentile>=<time>` | Stops a ladder after the first step that does not hold: the percentile is `p50`, `p90`, `p99` or `p99.9` of the step's latency, and the time is from `1us` to `60s`, as `p99=10ms`. Only with a ladder (decision 34). |
| `-d`, `--duration <time>` | The time of the plan: whole seconds, a day at most. Required. |
| `--warmup <time>` | Seconds before them, at the same rate. Their requests count in the warm-up and in their rows alone (decision 23). 600 at most. |
| `--bursts <n>/<time>` | `n` requests at one instant, each `time`: `n` from 1 to 100,000, and `time` from `100us` to `1h`, as `100/250ms`. No `-r` beside it (decision 25). |
| `--arrivals <even \| random>` | `even` by default. `random` draws each gap from `--seed`. |
| `--seed <n>` | The seed of `--arrivals random`, 1 with none. |
| `--ramp-to <rate>` | The rate at the plan's end: the rate changes in a line from `-r`. No `--warmup` beside it. |
| `-c`, `--connections <n>` | The connections, 1,024 at most. Required. |
| `-s`, `--streams <n>` | The requests of each connection at once: the streams of h2 or h3, or the depth of an h11 pipeline. 1 when absent, 100 at most, and 16 over h11. |
| `-t`, `--timeout <time>` | A request ends `failed`, with the cause `timeout`, this long after its send, from `1ms` to `1h` (decision 26). None by default. |
| `--http-version <1.1 \| 2 \| 3>` | The version. `3` is h3. |
| `--urls <file>` | One URL a line. Each URL names the same scheme, IP address and port. |
| `-X`, `--method <method>` | The method of each request: `GET`, or `POST` when the run has a body and no `-X`. A token, and not `CONNECT`. |
| `-H`, `--header "<name>: <value>"` | A header of each request. It may repeat, 16 times at most. The tool refuses a header that the client writes itself, such as `host`. |
| `--content-type <type>` | The header `content-type`. It counts among the 16. |
| `--body <text>` | The body of each request, as given. |
| `--body-file <file>` | The body of each request, from a file of 1 MiB at most. Not with `--body`. |
| `--grpc` | Each request is a gRPC call (decision 31): a POST over h2, or h3 when it is named, of `content-type: application/grpc` unless `--content-type` names another gRPC type, with `te: trailers`. Its body is the message of `--body` or `--body-file`, framed as one gRPC message, or an empty one. Each response's `grpc-status` counts. Not with `--http-version 1.1`. |
| `--cacert <file>` | A PEM bundle of CA certificates, in place of the system's trust store. |
| `--pin <sha256>` | The SHA-256 of a server key's SubjectPublicKeyInfo, in hex. It may repeat. |
| `--pin-only` | Judge no chain, date or name, and trust the keys that `--pin` names. |
| `--workers <n>` | The workers asked for. The tool runs one worker a core at most. |
| `--cpus <list>` | The core of each worker: numbers and ranges, as `2,3` or `2-5`. One worker runs on each, and `--workers` may not stand beside it (decision 22). |
| `--format <text \| json>` | `text` when absent. |
| `--busy-poll` | The workers never block in the kernel: each reads a response when it lands, and holds its core for the whole run. Pin them apart from the server with `--cpus` (decision 28). |
| `--color <auto \| always \| never>` | `auto` when absent: a terminal gets the text in color, laid out for it, unless `NO_COLOR` is set or `TERM` is `dumb`. `always` and `never` decide alone (decision 29). |
| `--progress <live \| lines \| none>` | `live`: one line in color, redrawn in place, when stderr is a terminal that takes color, and one line a second elsewhere. `lines`: one line a second to stderr, in a terminal too. `none`: no progress. With no `--progress`, a terminal on stderr gets `live` and a pipe or a file gets `none` (decisions 29, 30 and 32). |
| `-h`, `--help`, `-V`, `--version` | Print and exit. `--help`, and a command line with no argument, print the help: its usage, examples, each flag by group, the values and the exit statuses, in color in a terminal and as plain text elsewhere (decision 33). |

- With no `--http-version`, the tool speaks h11. `--http-version 2` is h2: prior knowledge for
  `http`, and ALPN `h2` for `https`.
- **A ladder (decision 34).** Each step runs on the connections of the preamble, after the drain
  of the step before it. A step holds when each of its planned requests got a response with a
  status under 400, it reached 95% of its rate, the bound's percentile of its latency is at most
  the bound, and the verdict does not name the tool. `--warmup` runs once, at the first rate. A
  ladder takes no `--bursts` and no `--ramp-to`, and `--arrivals random` draws each step's gaps
  from `--seed` at the step's rate. The seconds of the steps together are a day at most.
- **Names (decision 30).** paila keeps one flag for each thing, with names of its own. A short
  letter says its word: `-r` rate, `-d` duration, `-c` connections, `-s` streams and `-t`
  timeout. `-X` and `-H` are curl's. The other flags are long names alone.
- **Values (decision 27).** A rate is a whole number, or one with `k` or `M`: `40000`, `40k`,
  `1.5M`. A rate under 1 is refused, with the bursts that make it. A time is a number and `us`,
  `ms`, `s`, `m` or `h`. `-d` and `--warmup` take whole seconds, and a bare number is seconds.
- **Refusals (decision 27).** A refused value is printed with its flag, the sentence of its
  error, and the form that the flag takes with its limits: `-c 2000: the value is outside the
  flag's limits; it takes a whole number from 1 to 1,024`. A plan that does not start names the
  cause of each preamble's failure, as `refused: 2`.
- **Trust (decision 9).** For an `https` URL the tool verifies each server:
  - By default against the operating system's trust store. The tool reads the file that
    `SSL_CERT_FILE` names, or else the first of `trust_store_paths` that it can read. An empty
    `SSL_CERT_FILE` names none. The server name is the URL's host, and the dates are judged at
    the system's clock.
  - With `--cacert`, against that bundle in place of the system's. A named bundle that cannot
    be read stops the run: no other stands in for it.
  - A bundle holds `trust_store_bytes_max` bytes and 256 certificates at most, which is
    colibri's `tls.constants.limits.anchors_max`.
  - With `--pin` too, the chain must also carry a pinned key.
  - With `--pin-only`, by the pinned keys alone. `--pin-only` with no `--pin` stops with a
    message that says so.
  - A chain is checked against a DNS name of the certificate, and against no address. So an
    `https` URL whose host is an address needs `--pin-only --pin`, and the run stops otherwise.
  - The run resumes no session, so a client keeps no ticket.
- **The host (decision 19).** A URL's host is an IP address or a name. The tool resolves a name
  once, at the start, and each connection goes to the first address:
  - First in the system's hosts file, `/etc/hosts`.
  - Then through cocuyo, which asks the name servers of `/etc/resolv.conf` for the name's IPv4
    addresses, and then for its IPv6 ones.
  - The tool asks for the name as the URL writes it: it walks no search list.
- The tool refuses an unknown flag, a flag given twice with two values, and a value outside its
  limit. It never ignores an argument.
- **The request (decision 24).** Each request of a run carries the same method, headers and
  body, and the preamble's request carries them too. A header's name is written in lowercase.
  colibri's client writes `host` or `:authority`, and `content-length`, itself.
- **Workers.** The tool counts the cores that the process may run on. It runs
  `min(--workers, cores, connections)` workers, and the output gives both the count asked
  and the count run (decision 7).
- **Placement (decision 22).** With no `--cpus` the system places each worker, on any core, the
  server's too when both run on one machine. With `--cpus` each worker's thread is held to its
  core, and the tool runs `min(cores named, connections)` workers. A core that the process may
  not run on stops the run with status 2. Linux alone holds a thread to a core.
- **The build (decision 22).** A build with no `-Drelease` prints one line to stderr before it
  runs, and its report says so: its numbers are no measurement.
- **Exit status.** 0 when the plan ran and the report was written. 1 when the plan could not
  start: no connection passed its preamble. 2 for a wrong argument. 3 when the plan ran, its
  report was written, and no request got a response (decision 27).

## 11. Output

### 11.1 JSON

`--format json` writes one object to stdout. The first four members have oha's names and
units, and `bench/report_latency.py` reads them unchanged:

```json
{
  "summary": {
    "successRate": 1.0,
    "total": 5.0003,
    "slowest": 0.002104,
    "fastest": 0.000041,
    "average": 0.000113,
    "requestsPerSec": 39997.6
  },
  "latencyPercentiles": {
    "p10": 0.000071, "p25": 0.000084, "p50": 0.000101, "p75": 0.000129, "p90": 0.000171,
    "p95": 0.000214, "p99": 0.000310, "p99.9": 0.000871, "p99.99": 0.001630
  },
  "statusCodeDistribution": { "200": 200000 },
  "errorDistribution": {},
  "paila": {
    "version": "0.1.0",
    "colibri": "0.26.5",
    "backend": "io_uring",
    "protocol": "h2",
    "rate": 40000,
    "seconds": 5,
    "connections": 8,
    "streams": 64,
    "pattern": { "name": "even" },
    "ladder": null,
    "timeout": null,
    "connectionsOpened": { "atStart": 8, "afterStart": 0 },
    "method": "GET",
    "headers": 0,
    "bodyBytes": 0,
    "workersAsked": 4,
    "workers": 2,
    "requests": {
      "planned": 200000, "sent": 200000, "answered": 200000,
      "failed": 0, "refused": 0, "unanswered": 0, "queued": 0
    },
    "grpcStatusDistribution": null,
    "fromSendPercentiles": {
      "p50": 0.000097, "p99": 0.000291, "p99.9": 0.000860, "max": 0.002098
    },
    "sendLatenessPercentiles": {
      "p50": 0.000004, "p99": 0.000019, "p99.9": 0.000037, "max": 0.000062
    },
    "sendLatenessNotQueuedPercentiles": {
      "p50": 0.000004, "p99": 0.000019, "p99.9": 0.000037, "max": 0.000062
    },
    "queueWaitPercentiles": { "p50": 0.0, "p99": 0.0, "p99.9": 0.0, "max": 0.0 },
    "warmup": {
      "seconds": 0,
      "requests": { "planned": 0, "answered": 0, "failed": 0, "refused": 0, "unanswered": 0 }
    },
    "preamble": { "requests": 8, "seconds": 0.0021 },
    "workerCpu": [ { "seconds": 1.93, "share": 0.39 }, { "seconds": 1.90, "share": 0.38 } ],
    "limit": "none",
    "limitSignals": {
      "sentNotQueued": 200000, "lateNotQueued": 12, "lateShare": 0.000, "lateShareMax": 0.100,
      "latenessMax": 0.0001, "lateTail": false,
      "waited": 0, "waitedShare": 0.000, "waitedShareMax": 0.100
    },
    "environment": {
      "build": "ReleaseSafe",
      "arguments": ["-q", "40000", "-z", "5s", "-c", "8", "-p", "64", "--http-version", "2", "http://10.0.0.2/"],
      "started": 1796181152,
      "system": "Linux 6.17.0 x86_64",
      "cpu": "AMD EPYC 7763 64-Core Processor",
      "cores": 4,
      "workerCores": [2, 3]
    },
    "perSecond": [
      { "second": 1, "warmup": false, "planned": 40000, "answered": 40000, "failed": 0,
        "refused": 0, "unanswered": 0, "queued": 0,
        "latencyMean": 0.000113, "latencyMax": 0.002104, "latenessMax": 0.000062 }
    ],
    "histograms": {
      "latency": [[0.000041999, 3], [0.000042999, 11]],
      "fromSend": [[0.000037999, 5]],
      "sendLatenessNotQueued": [[0.000003999, 40112]]
    }
  }
}
```

The numbers above show the shape. No run made them. `src/report/testdata/result.json` holds the
exact bytes of one fixed result: each time has nine digits after the point.

- Each time is in seconds, as oha writes them.
- `summary.total` runs from the start to the plan's end or the last response, whichever is
  later.
- `summary.requestsPerSec` is the answered and the failed requests divided by `total`, as oha
  divides its results.
- `summary.successRate` is `answered / planned`. A refused or an unanswered request lowers it.
  oha leaves its deadline aborts out of the rate; this tool aborts nothing at the deadline
  (decision 10).
- `errorDistribution` names each cause once: colibri's results `refused`, `reset`, `closed`,
  `malformed`, `invalid` and `too_large`, then `queue full`, `no response`, `preamble failed`
  and `timeout`.
- `fromSendPercentiles` counts from each send instant, as a tool with no plan does. A run
  whose latency is far above it waited before its sends (check 2).
- `limit` is `tool`, `server` or `none` ([§9](#9-the-limit-the-tool-or-the-server)), and
  `limitSignals` holds what the rule read: each count, each share and its limit. `lateTail` is
  true when the tool was not the limit and the p99.9 of its own lateness is `latenessMax` or
  more.
- `pattern` names the plan's pattern, with what sets it: `burstRequests` and `burstPeriod`,
  `rateStart` and `rateEnd`, or `seed` (decision 25). `rate` is the first rate of a ramp, and
  the rate that bursts make.
- `ladder` is `null` for a run of one rate. For a ladder (decision 34), oha's members and each
  member of `paila` but `ladder` and `perSecond` describe one step: the highest step that held,
  or the first step when none held. `rate` and `seconds` are that step's. `ladder` holds the
  bound, that step's rate as `reported`, the highest rate held, why the ladder stopped, and one
  entry for each step that ran:

  ```json
  "ladder": {
    "bound": { "percentile": "p99", "seconds": 0.010 },
    "reported": 20000, "highestHeld": 20000, "stoppedBy": "bound",
    "steps": [
      { "rate": 10000, "seconds": 5, "held": true, "requestsPerSec": 9999.8,
        "requests": { "planned": 50000, "answered": 50000, "failed": 0, "refused": 0,
                      "unanswered": 0, "queued": 0 },
        "statusUnder400": true,
        "latencyPercentiles": { "p50": 0.000101, "p99": 0.000310, "p99.9": 0.000871 },
        "limit": "none", "drainSeconds": 0.0021,
        "started": 1764849612.031250000,
        "statusCodeDistribution": { "200": 50000 },
        "errorDistribution": {},
        "sendLatenessNotQueuedPercentiles": { "p50": 0.000004, "p99": 0.000012, "p99.9": 0.000031,
                                              "max": 0.000140 },
        "limitSignals": { "sentNotQueued": 50000, "lateNotQueued": 0, "lateShare": 0.000,
                          "lateShareMax": 0.100, "latenessMax": 0.0001, "lateTail": false,
                          "waited": 0, "waitedShare": 0.000, "waitedShareMax": 0.100 },
        "workerCpu": [ { "seconds": 0.412, "share": 0.082 }, { "seconds": 0.398, "share": 0.079 } ],
        "histograms": { "latency": [[0.000041999, 3], [0.000042999, 11]] } }
    ]
  }
  ```

  The members after `drainSeconds` have the names and the forms of the run's members of those
  names, and describe the step alone (decision 34 as amended). `started` is the seconds since
  1970 at the step's first measured instant, after the first step's warm-up. A worker's `share`
  is of the step's seconds. A step's `histograms` holds `latency` alone: each counter of the
  step's latency that has a value, so a reader draws the distribution of each rate (decision 34
  as amended on 2026-12-20). The step reported holds the counters of the run's
  `histograms.latency`.

  `stoppedBy` is `bound` when a step's percentile passed the bound, `requests` when a step had
  a request with no response or a status of 400 or more, or reached less than 95% of its rate,
  `tool` when the verdict named the tool, and `last` when each step held. With no `--bound`,
  `bound`, `highestHeld`, `stoppedBy` and each `held` are `null`, and `reported` is the first
  step's rate. Each row of `perSecond` names its `step`, from 0, and a run of one rate writes 0.
  `connectionsOpened` and `preamble` count the whole run, since each step runs on the
  preamble's connections. `warmup` describes the step reported, so it holds no second unless
  that step is the first, and the first step's rows hold its warm-up.
- `timeout` is the timeout of `-t` in seconds, or `null`. `connectionsOpened` counts the
  connections that the clients opened in the preamble, and after it when a server closed one
  (decision 26).
- `method`, `headers` and `bodyBytes` say what each request carried: its method, the count of
  its headers of the command line, and the bytes of its body (decision 24).
- `grpcStatusDistribution` is `null` for a run with no `--grpc`. Under `--grpc` it holds each
  gRPC status with a count over 0, as `{ "0": 1490, "3": 10 }`, and `none` for the answered
  requests whose response carried no `grpc-status` of 0 to 16 (decision 31). A request whose
  response did not arrive whole counts in `errorDistribution`, as before.
- `warmup` holds the seconds of `--warmup` and how their requests ended. No other member
  holds them, but `perSecond`: `requests`, `summary`, each percentile and each histogram count
  the measured seconds alone, and `summary.total` starts at the first of them (decision 23).
- `workerCpu` holds each worker's CPU time, from its first cycle in the measured seconds to the
  drain's end, and that time as a share of the plan's time. A warm-up's CPU time counts in
  neither, so a busy worker's share reads near 1 with a warm-up as without one.
- `perSecond` has one row for each second of the plan, the warm-up's first. A row counts the
  requests that were planned in its second, whenever they ended. `latencyMean` is of its
  answered requests. `latenessMax` is the greatest send lateness of its requests.
- `histograms` holds each counter that has a value, as its upper bound in seconds and its
  count. The counters are fixed ([§8](#8-histograms)), so the histograms of two runs add up
  entry by entry.
- `environment` records how the number was made (decision 22): the build mode, the arguments as
  they were given, the seconds since 1970 at the start, the system's name, release and machine,
  the CPU's model, the cores that the process may run on, and the core of each worker under
  `--cpus`, or `null`. `system` and `cpu` are empty when the system gives none.
- `backend` is `rotor.backend()`: `io_uring`, `epoll` or `kqueue`. A container under Docker's
  default profile runs epoll, and a number from it is not the judge's.

### 11.2 Text

With no `--format json`, the tool prints this summary to stdout when the run ends. This
one is a run of 2026-12-01 in a container, against the test server of `tools/stall_server.zig`:

```text
paila 0.0.0 (ReleaseSafe): h2, 4 connections of 4 streams, 2 workers, io_uring

  offered    20,000 req/s for 2 s: 40,000 requests
  reached    20,000 req/s: 40,000 answered, 0 failed, 0 refused, 0 unanswered

  latency    p50 61.9 µs   p99 437 µs   p99.9 2.21 ms   max 3.02 ms
  from send  p50 41.9 µs   p99 163 µs   p99.9 1.12 ms   max 2.97 ms
  lateness   p50 18.9 µs   p99 101 µs   p99.9 1.52 ms   max 2.41 ms
  queue      272 requests waited, p99 1.96 ms

  status     200: 40,000
  errors     none

  workers    CPU 0.51, 0.54 of the plan's time, on cores 2, 3
  limit      none: 0.6% of the requests waited for a stream or a connection, and 1.0% of the tool's own sends left late
  tail       the tool's own lateness is 1.39 ms at p99.9, so the latency past p99 holds it

  machine    Linux 6.18.44 x86_64, Intel(R) Xeon(R) Processor @ 2.10GHz, 4 cores
```

- `tail` is there only when the tool was not the limit and its own lateness passes 100 µs at
  p99.9.
- `offered` names the pattern: `bursts of 100 each 250 ms`, `100 to 900 req/s in a line`, or
  `1,000 req/s at random instants of seed 7`.
- `connected` counts the connections opened at the start and after it, and names the
  timeout of `-t` when the run has one.
- A run whose request is no plain GET has a `request` line under the first: its method, its
  headers, of the command line and of `--grpc`, and the bytes of its body.
- A run with `--grpc` has a `grpc` line under `status`: each gRPC status with a count, by its
  number and its name, as `0 OK: 1,490, 3 INVALID_ARGUMENT: 10`, and `none` for the responses
  with no status (decision 31).
- `queue` gives the p99 wait of the requests that left the queue. A request that the drain's end
  found in the queue never left it: when no request left, the line says so (decision 27).
- With `--warmup`, a `warm-up` line follows `reached`: its seconds, its requests and those
  answered.
- A build with no `-Drelease` adds a `build` line under `machine`, and names its mode in the
  first line.
- A ladder (decision 34) adds a `ladder` table under `offered`: a row for each step that ran,
  with its rate, the rate reached, the p50, the p99 and the p99.9 of its latency, and whether it
  held. A line under it names the highest rate held under the bound, with `≥` when the tool
  stopped the ladder, or says that no step held. The other lines describe the step that
  `reported` names.

In a terminal the same numbers come in color, laid out for a person (decision 29): the name in a
badge, each end of a request in its color, the percentiles in one table in a rounded box, the
verdict in a badge with a bar for each of its shares, and the machine last. `--color` decides it,
and `src/report/testdata/result_terminal.txt` holds its bytes for the fixed result.

### 11.3 Progress

With no `--progress`, a run whose stderr is a terminal shows the live line below, and a run whose
stderr is a pipe or a file shows nothing (decision 32). `--progress none` shows nothing anywhere.
`--progress lines` prints one line a second to stderr, and so does `--progress live` where stderr
is no terminal, or one that takes no color. These are the lines of the run above:

```text
  1 s  sent 19,853  answered 19,851  19,853 req/s  lateness mean 36.6 µs, 99.9% under 10.0 ms
  2 s  sent 39,962  answered 39,961  20,109 req/s  lateness mean 78.8 µs, 99.9% under 100 ms
  3 s  sent 60,000  answered 60,000  20,038 req/s  lateness mean 29.5 µs, 99.9% under 10.0 ms
```

- Each worker keeps its counters whether or not `--progress` is given: the requests planned,
  sent and answered, the sum of the send lateness, and one count for each decade of lateness.
  They sit on cache lines of their own, and the worker stores them once a cycle.
- The main thread sleeps a second, loads each counter, and prints the differences. The bound
  is the decade under which 99.9% of the second's requests left. The workers
  run no code for the option, so the option costs them nothing (check 5).
- A counter only rises. The main thread resets nothing and writes nothing that a worker reads.
- Under `--progress live`, or no `--progress`, in a terminal in color, one line redraws in place each `live_redraw_ms`
  (decision 29): a spinner, the seconds of the plan with a bar, and the last second's rate,
  answers, and the decade under which 99% of its latencies fell. A worker counts each latency
  in its decade for it, beside each lateness. The line is erased when the run ends, so the
  report starts on a line of its own.
- The progress starts before the plan (decision 32). While the preambles run, a worker counts
  each connection whose preamble got a response or ended with none, and the main thread shows
  them as it waits: the live line each `live_redraw_ms`, or one line each second, as
  `  3 s  connecting  412 of 1,024 connections ready, 7 failed`. Past the plan, the live line
  keeps its bar full and says that the run waits for the last responses.

## 12. Named limits

Each limit is a constant in its module's `constants.zig`, with a doc comment that says why. The
owner accepted the values below on 2026-12-01, the two limits of `-s` on 2026-12-03, and
`narrow_streams_max` on 2026-12-04.

| Limit | Value | What it bounds |
| --- | ---: | --- |
| `workers_max` | 64 | The worker threads. |
| `connections_max` | 1,024 | `-c`. |
| `streams_max` | 100 | `-s`: the requests one colibri client connection holds (question 2). |
| `streams_h11_max` | 16 | `-s` over h11: the depth of colibri's h11 pipeline (question 2). |
| `narrow_streams_max` | 16 | The `-s` of a run whose clients hold 16 requests and not 100 (question 2). |
| `rate_max` | 10,000,000 | `-r`. |
| `seconds_max` | 86,400 | `-d`: a day. |
| `timeout_ns_min`, `timeout_ns_max` | 1 ms, 1 h | `-t`. |
| `timeout_scan_divisor` | 10 | A request ends within a tenth past its timeout. |
| `urls_max` | 4,096 | The lines of the URL file. |
| `url_bytes_max` | 2,048 | One URL. |
| `pins_max` | 8 | The `--pin` arguments. |
| `trust_store_bytes_max` | 1 MiB | The CA bundle the tool reads. |
| `hosts_file_bytes_max` | 1 MiB | The hosts file the tool reads. |
| `resolv_conf_bytes_max` | 16 KiB | The `resolv.conf` the tool reads. |
| `resolver_ticks_max` | 600 | The ticks of 100 ms that one question of a lookup takes at most. |
| `queue_requests_max` | 262,144 | One worker's queue: 4 MiB. |
| `requests_max` | 870,000,000,000 | One plan: the most rate for a day and a warm-up. |
| `response_body_bytes_max` | 16,384 | One response's body. |
| `grpc_section_bytes_max` | 4,096 | The header section, and the trailer section, of one gRPC response that a slot holds under `--grpc`. A section past it ends the request `too_large` (decision 31). |
| `start_margin_ns` | 10 ms | From the last preamble's end to the start. |
| `preamble_ns_max` | 10 s | The preamble, which is colibri's connect bound. |
| `drain_ns_max` | 5 s | The wait for responses after the last planned instant. |
| `stop_ns_max` | 1 s | The wait for the connections to close after the drain. |
| `start_poll_ns` | 1 ms | How often a worker that waits for the start reads it. |
| `events_per_tick_max` | 256 | The events one tick returns. |
| `live_redraw_ms` | 100 ms | The time between two redraws of the live progress line. |
| `bar_cells` | 20 | The cells of a share's bar in a terminal, 1% each. |
| `turn_passes_max` | 4 | The passes of turns in one cycle. |
| `wake_margin_ns` | 200 µs | A timed wait ends this long before its deadline, and the worker polls the rest (decision 28). |
| `histogram_value_ns_min` | 1 µs | The least value a counter tells apart. |
| `histogram_value_ns_max` | 60 s | The greatest value in range. |
| `tool_lateness_ns_max` | 100 µs | The send lateness at which one of the tool's own sends is late. |
| `tool_late_share_max` | 0.1 | The share of late sends at which the tool was the limit. |
| `server_waited_share_max` | 0.1 | The share of requests that waited at which the server was the limit. |
| `core_max` | 1,023 | The greatest core that `--cpus` names. |
| `warmup_seconds_max` | 600 | The seconds of a warm-up. |
| `headers_max` | 16 | The headers of `-H` and `--content-type`. |
| `burst_requests_max` | 100,000 | The requests of one burst. |
| `ladder_steps_max` | 32 | The rates of one ladder (decision 34). |
| `bound_ns_min`, `bound_ns_max` | 1 µs, 60 s | The time of `--bound`: the range of the histogram. |
| `ladder_reached_share_min` | 0.95 | The share of its rate that a step of a ladder reaches to hold. |
| `ladder_status_max` | 399 | The greatest status of a response in a step that holds. |
| `burst_period_ns_min`, `burst_period_ns_max` | 100 µs, 1 h | The time between two bursts. |
| `header_name_bytes_max` | 64 | One header's name. |
| `method_bytes_max` | 32 | The method. |
| `body_bytes_max` | 1 MiB | The body that `--body-file` reads. |

## 13. Build plan

Each step ends with a check, and each check is proved by mutation: break the code, and a test
must fail. A commit's body reports each mutation as `CAUGHT` or `NOT CAUGHT`.

- **Step 0, the repository.** `build.zig`, `build/modules.zig`, `build.zig.zon` with colibri
  v0.25.0, stdx and Rotor by URL and hash, and pepegrillo as a lazy package for the tools.
  `CLAUDE.md` holds the rules, taken from colibri's, Rotor's and pepegrillo's. `tools/` holds the
  configuration of pepegrillo's lint rules, its complexity score and its commit linter.
  **Check:** `zig build test` runs the lint, the format check and the commit linter, and a canary
  tree proves that each rule runs.
  - Met on 2026-12-01, on x86-64 Linux 6.18 with Zig 0.16.0: `zig build test` passes. It runs
    the complexity score, the nine rules over the tree and over the canary tree, the tools'
    tests, the hook check and the format check.
  - Five mutations, each CAUGHT: a rule dropped from the registered list; the complexity
    threshold raised to 16; the pre-push hook changed; the markdown fence check turned off; and
    the heap rule left to read the file that maps memory.
  - Each package's hash was computed from a checkout at the pinned commit, since this machine's
    Zig could not fetch from GitHub. The hashes of stdx, Rotor and pepegrillo equal the ones
    that colibri v0.25.0 pins.
- **Step 1, `arguments` and `urls`.** **Check:** unit tests of each flag, each limit's last valid
  and first invalid value, and each refusal.
  - Met on 2026-12-01: `zig build test-arguments` runs 10 tests and `zig build test-urls` 9.
  - Of `arguments`, 24 mutations, each CAUGHT: a flag taken twice; `--pin` refused twice; a
    second URL; a flag with no value; a number of 0, past its limit, and refused at its limit;
    a sign; a duration with no unit; three of the protocol flags; a URL beside a file; no URL;
    `-q`, `-z` and `-c` not required; `-p` with h11; `--insecure` with no pin; a ninth pin; a
    short pin; `--help` that requires `-q`; `json` read as `text`; and a refusal that names no
    argument.
  - Of `urls`, 30 mutations. 29 are CAUGHT: five of the origin's comparison; an empty line
    counted; a line not trimmed; a URL past the room; a URL one byte too long; a fragment, a
    space and a control byte taken; `https` read as `http`; two of the user name; an empty
    path kept empty; a query with no path; three of the IPv6 form; three of the port; a name
    one byte too long; an empty label; an IPv4 part of 256; three parts; a letter read as an
    address; and a refusal that names no line. One is equivalent: without the check of an
    empty host, the IPv4 check refuses it.
- **Step 2, `histogram`.** **Check:** a seeded property holds each recorded value within 0.1% of
  its counter's bounds; percentiles match a sorted array of the same values to that error; the
  merge matches one histogram of both sets.
  - Met on 2026-12-01: `zig build test-histogram` runs 8 tests. Each counter's bounds meet its
    neighbours' with no gap, and each percentile of 20,000 seeded values is the upper bound of
    the exact value's counter.
  - Thirteen mutations, each CAUGHT: the octave one too high; no clamp past the range;
    `over_range` counts the limit itself; the target rounds down; a percentile past the
    greatest value; a percentile gives the lower bound; the merge without its least value, its
    greatest value, its sum, its `over_range` or its counters; `record` without the greatest
    value; and a mean divided by one less. The merge without its least value was NOT CAUGHT at
    first, and the step adds the test that catches it.
- **Step 3, `plan` on a clock the tests control (check 1).** The schedule, the queue, the window
  and `Pacer`. **Check:** a model server in the test answers after a fixed time, but for a stall
  of 50 ms. Each request planned in the stall has a latency of at least the time from its planned
  instant to the stall's end. INV-1 holds at the end of each seeded run.
  - Met on 2026-12-01: `zig build test-plan` runs 15 tests. At 10,000 req/s with a window of
    4, each of the 1,000 requests planned in two stalls of 50 ms is answered at or after its
    stall's end. Counted from each send, at most 8 requests are over 10 ms. INV-1 holds over 64
    seeded runs, which meet a full queue and requests left at the end.
  - Seventeen mutations, each CAUGHT. Of the schedule: a step added for each request; no
    start; a worker that takes each index; a worker that starts at index 0; and a worker's
    count rounded down. Of the queue: the newest entry first; and one entry past its length.
    Of the window: one request past a connection's streams; and a search that starts at
    connection 0. Of the pacer: a request due before its instant; a refusal with room in the
    queue; a URL that does not turn; a freed stream that ignores the queue; a queued request
    that reads as not queued; a failure counted as answered; and a drain's end that forgets
    the queue. Of the model: a stall that ends at once.
- **Step 4, `verdict` and `report`.** **Check:** the JSON parses, and a test reads it with the
  names and the arithmetic of `bench/report_latency.py`'s `read_runs`. Each row of
  [§9](#9-the-limit-the-tool-or-the-server)'s table has a test.
  - Met on 2026-12-01: `zig build test-verdict` runs 5 tests and `zig build test-report` 10.
    `src/report/testdata/` holds the exact bytes of the JSON, the text and the progress line
    of one fixed result. `python3 tools/report_json_check.py src/report/testdata/result.json`
    reads that JSON with the names and the arithmetic of `read_runs` and `refusals`, and
    passes.
  - The JSON writes each time in seconds with nine digits after the point, from whole
    nanoseconds. A percentile is the upper bound of its counter, so 101,000 ns reads
    `0.000101999`.
  - Thirty mutations, each CAUGHT. Of the verdict, nine: each limit read one off; each of the
    two signals of the tool left out; the busy share against a fixed time; each of the three
    waits left out; and a wait read as the tool's. Of the report, 21: six of the number
    formats; a success rate of 1 written as a ratio, and counted against the requests sent; a
    rate of the answered alone, and over the plan's time; the slowest, the fastest and the
    p99.9 taken from another value; a worker's share over the whole run; the not-queued
    lateness from the whole lateness; the limit left out; and five of the text and the
    progress line.
- **Step 5, `worker` over h11.** The Rotor adapter, the preamble, the cycle of
  [§7](#7-a-workers-cycle), the drain, and `main`. **Check:** against a `colibri.Server` in the
  test's own process, each request gets 200 and INV-1 holds. Against `stall_server`, the p99.9
  holds each stall's queue time, and a count of the latencies from each send does not (check 2).
  - Met on 2026-12-01, in a container: 4 x86-64 cores of an Intel Xeon at 2.1 GHz, Linux
    6.18.44, Rotor on io_uring. `zig build test` runs `zig build h11-check`, in Debug and with
    `-Drelease`. `tools/run_check.sh` runs the program against `tools/stall_server.zig`, a
    test-only server on colibri's own loop, and `tools/run_check.py` reads each run's JSON:
    - A server that never stalls: each request gets 200, from one URL and from a file, with
      the flags that `bench/run_latency.sh` passes and `--progress`.
    - 64 connections and 64 workers asked: one worker a core at most runs.
    - Two URLs asked in turn: half of the responses have each status.
    - A rate far past one connection, on `/slow`: the queue refuses, the drain ends with
      requests left, and each has its cause.
    - A port with no server: the plan does not start, and the exit status is 1.
    - A server that ends in the middle of a run: each request after it has a named cause.
    - Check 2: under 2,000 req/s on 2 connections, a server that stops for 50 ms once a
      second. The latency's p99 is over 30 ms and its p99.9 over 40 ms. From each send, the
      p99 is under 10 ms.
  - INV-1 holds in each run. The main thread halts when it does not.
  - Mutations: 29 of the unit tests, each CAUGHT, of which one of the tally's merge was NOT
    CAUGHT at first and has its test now. Of the whole program against `zig build h11-check`,
    18, each CAUGHT: the latency from the send instant; the from-send time from the plan; a
    send instant at the planned instant; a queued request counted as not queued; no count of
    the queue's wait or of the requests sent; a failure counted as a response, and one with no
    cause; a refusal with no cause; a preamble on one connection, and one counted in the
    latency; a plan that starts with no connection; an exit status of 0 for it; each worker
    asked run; each worker with every connection; a total time with no drain; a server that
    never stalls; and each request for the first URL. Two of them were NOT CAUGHT at first,
    and the check gained the overload run and the run of two URLs.
  - One path has no test of the whole program: the worker's cancel of each request when the
    preamble's bound of 10 s ends. The pacer's part of the drain's end is tested in `plan`.
  - **What the step measured**, with `-Drelease`, the server on core 1 and the tool on cores 2
    and 3. These are a container's numbers, and not the judge's:

    | Rate, req/s | Connections | Reached | Lateness p50 | Lateness p99 | Lateness p99.9 | CPU a worker |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 2,000 | 16 | 2,000 | 66.9 µs | 208 µs | 1.86 ms | 0.10 |
    | 20,000 | 16 | 19,999 | 17.9 µs | 115 µs | 1.21 ms | 0.54 |
    | 60,000 | 64 | 59,999 | 25.9 µs | 373 µs | 2.76 ms | 0.80 |
    | 100,000 | 64 | 99,997 | 24.9 µs | 692 µs | 8.03 ms | 0.93 |
    | 160,000 | 64 | 159,264 | 94.9 µs | 27.8 ms | 30.5 ms | 0.97 |

  - The tool reaches 160,000 req/s over h11 there, with its workers full. No rate meets the
    target of a p99.9 send lateness under 100 µs: the container's own p99.9, from each send,
    is 0.4 ms to 3 ms.
  - At 2,000 req/s a request takes four ticks and two events. A request that follows a wait
    is late by the wake: 67 µs at the median. One trial polled for the last 200 µs before an
    instant: the median lateness at 20,000 req/s fell from 18 µs to 6 µs, and each worker's
    CPU share rose from 0.55 to 0.98. Decision 6 holds that trade, and the judge's run decides
    it.
  - `wait_ns_min` stays at 2 µs: no run here tells a better value from the noise.
- **Step 6, h2 in cleartext.** **Check:** the checks of step 5 over h2, with `-p` streams on each
  connection.
  - Met on 2026-12-01, in the container of step 5. A connection is one hosted client that holds
    16 requests, and speaks h2 with prior knowledge (RFC 9113 §3.3). `zig build h2-check` runs
    `tools/run_check.sh` over h2: each run of step 5, with 4 streams on a connection. It adds
    three runs:
    - A route that answers 200 over the check's version alone, and 505 over another: the run
      shows which version the tool spoke.
    - 16 streams on each of 4 connections.
    - One connection of 16 streams against the server that stalls: each stall leaves 16
      requests in flight, so the p99.9 from the send holds the stall, and the p99 does not.
  - Mutations, each against `zig build h2-check`: a worker asked for h2 speaks h11, and one
    asked for h11 speaks h2; the program runs h11 workers for `--http2`; one stream whatever
    `-p` asks; a client that holds 8 requests; and a route of the test server that answers each
    version. Each is CAUGHT. The last three were NOT CAUGHT at first, and the check gained the
    run of 16 streams against a stall and the route of the other version.
  - **What the step measured**, with `-Drelease`, the server on core 1 and the tool on cores 2
    and 3, on 32 connections of 16 streams. These are a container's numbers, and not the
    judge's:

    | Rate, req/s | Reached | Lateness p50 | Lateness p99 | Latency p50 | Latency p99 | CPU a request |
    | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
    | 100,000 | 99,993 | 21 µs | 254 µs | 69 µs | 517 µs | 17.4 µs |
    | 240,000 | 239,913 | 50 µs | 437 µs | 361 µs | 1.19 ms | 8.3 µs |
    | 320,000 | 319,942 | 83 µs | 4.27 ms | 476 µs | 4.94 ms | 6.1 µs |
    | 400,000 | 399,957 | 131 µs | 706 µs | 474 µs | 1.54 ms | 5.0 µs |
    | 500,000 | 499,911 | 173 µs | 4.16 ms | 633 µs | 5.03 ms | 4.0 µs |
    | 600,000 | 597,736 | 262 µs | 48.8 ms | 765 µs | 49.5 ms | 3.3 µs |

  - oha 1.16.0 against the same server, as `bench/run_latency.sh` runs it on 8 connections of
    64 streams: it reaches 160,000 req/s with a p50 of 1.24 ms, 198,128 of 200,000 with a p99
    of 30.6 ms, and 215,210 of 240,000. With no rate it sends 403,894 req/s.
  - The cost of a request falls as the rate rises. At 20,000 req/s a request takes four ticks
    and four turns of its client, as over h11. At 320,000 req/s it takes 0.2 to 0.3 ticks and
    1.4 to 1.8 turns: the requests of one cycle share a send, a receive and a turn.
  - These runs find the server's limit, and not the tool's: one server's core is at 0.95 from
    240,000 req/s. Against two servers on one port the tool keeps its rate to between 600,000
    and 800,000 req/s, and sends 850,000 to 910,000 req/s at most
    ([docs/performance.md](performance.md), "The tool's ceiling").
  - Each worker's CPU share is 0.98 or more from 240,000 req/s, and the tool still reaches
    800,000. A worker with a send to hand over does not block (decision 5), so its share says
    that it never slept, and not that it was the limit (decision 13).
  - The server's core is at 0.83 at 100,000 req/s under the tool, and at 0.23 under oha. The
    tool sends each request at its planned instant, so each one comes in a read of its own. oha
    sends them in groups.
- **Step 6b, a pipeline over h11.** The owner asked on 2026-12-02 whether the tool can pipeline
  (decision 18). **Check:** the runs of step 6 with `-p`, over h11.
  - Met on 2026-12-02. `-p` over h11 is the depth of each connection's pipeline, and one client
    type serves h11 and h2. `zig build h11-check` gains the two runs of step 6 with 16 requests
    on a connection: 4 connections, and one connection against the server that stalls.
  - Mutations: `-p` over h11 refused, against `zig build test-arguments`; one request on a
    connection whatever `-p` asks, and a client that holds 8 requests, against `zig build
    h11-check`. Each is CAUGHT.
  - **What a trial measured** in the container of step 5, on 8 connections with a pipeline of
    16. These are not the judge's numbers:

    | Rate, req/s | Reached | Lateness p50 | Lateness p99 | Latency p50 | Latency p99 |
    | ---: | ---: | ---: | ---: | ---: | ---: |
    | 160,000 | 159,997 | 22 µs | 97 µs | 66 µs | 360 µs |
    | 320,000 | 319,989 | 35 µs | 1.17 ms | 110 µs | 1.35 ms |
    | 500,000 | 499,923 | 59 µs | 936 µs | 149 µs | 1.08 ms |
    | 800,000 | 799,968 | 113 µs | 60.6 ms | 212 µs | 60.7 ms |

  - With one request on a connection, the server's core fills near 160,000 req/s before the
    tool does: wrk reaches 140,697 req/s against it. So that run finds no ceiling of the tool.
- **Step 7, h2 over TLS.** `--insecure` as question 3 rules. **Check:** the checks of step 5, and
  a server with another key ends each request `failed`.
  - Met on 2026-12-02, in the container of step 5, for h11 and h2. Each client gets one TLS
    value, with the program's one `stdx.crypto.Context` over the system's entropy. A pool offers
    the one protocol of the run in ALPN. `zig build h11-tls-check` and `zig build h2-tls-check`
    run `tools/run_check.sh` against `stall_server --tls`, which holds the test-only identity of
    `tools/testdata/tls/`. Each runs the version route, the run of 16 requests on a connection
    and check 2 with `--cacert`, and these runs of the trust:
    - `--insecure --pin` with an address as the host: each request gets 200.
    - A pin of another key, under `--insecure` and beside the anchors: the plan does not start.
    - The anchors and the right pin: each request gets 200.
    - The system's trust store, which does not hold the test CA: the plan does not start.
    - A chain check with an address as the host, a bundle that is a key, and a bundle that
      does not exist: each stops with status 2 and its message.
  - A server with another key fails each connection's preamble, so the plan does not start and
    no request ends `failed`: the check holds that form.
  - Under `zig build test` the four protocol checks run after each other step. One run failed
    check 2's times while a module compiled beside it.
  - The step found two reads that cut a file silently: Zig's `readFile` returns the part that
    fits its buffer. A CA bundle and a URL file that fill their rooms now stop the run.
  - Mutations, each CAUGHT. Against `zig build test-paila`: the environment's store before
    `--cacert`; an empty variable that names a store; a bundle that fills its room; and a named
    bundle that falls back to the system's. Against the check of a TLS protocol: a client with
    no TLS value; anchors that drop their pins; a chain check that takes an address; `--insecure`
    that checks the chain; a chain checked against another name; and a worker asked for h2 that
    speaks h11. Against `zig build h11-check`: a URL file that fills its room.
  - **What the step measured** over h2 with TLS, on 32 connections of 16 streams, as step 6
    measured. These are a container's numbers, and not the judge's:

    | Rate, req/s | Reached | Lateness p50 | Lateness p99 | Latency p50 | Latency p99 |
    | ---: | ---: | ---: | ---: | ---: | ---: |
    | 100,000 | 99,999 | 25 µs | 2.14 ms | 76 µs | 2.71 ms |
    | 240,000 | 239,978 | 47 µs | 1.36 ms | 395 µs | 2.69 ms |
    | 320,000 | 319,953 | 147 µs | 1.51 ms | 585 µs | 2.34 ms |
    | 400,000 | 399,939 | 293 µs | 32.5 ms | 925 µs | 33.6 ms |

  - oha 1.16.0 with `--insecure` against the same server, on 8 connections of 64 streams: it
    reaches 160,000 req/s with a p50 of 1.04 ms, and 229,399 of 240,000.
- **Step 8, h3.** **Check:** the checks of step 5 over h3.
  - Met on 2026-12-02, in the container of step 5. A connection is one hosted client with QUIC,
    which holds 16 requests, on a UDP socket of its own that the worker opens before the client
    starts. The worker's loop has one group of 256 receive buffers of 2,048 bytes, which each
    socket's multishot receive reads into. The adapter sends one datagram a send, and reads and
    sets no ECN codepoint. `zig build h3-check` runs `tools/run_check.sh` over h3 against
    `stall_server --tls`, which serves h3 on the UDP socket of its port: the version route, the
    runs of the trust, 16 streams on each of 4 connections, and check 2.
  - Rotor may end a multishot receive, with a datagram or because each buffer is in use. The
    adapter then submits the receive again, so a client's one receive goes on. The kernel of
    this container ends none in the check, so that choice is a function of its own with a unit
    test.
  - Changed on 2026-12-02 (decision 20). The adapter names both features of a host: it sets and
    passes each datagram's ECN codepoint, and on Linux it sends the datagrams of one turn as one
    send of segments and opens each socket with coalescing. A receive buffer holds 65,535 bytes
    on Linux, where it held 2,048. On Linux the h3 check reads the kernel's counters around two
    more runs. In a run of 16 connections, at least 9 of 10 delivered datagrams carry ECT(0),
    and the kernel delivers no more datagrams than the two ends sent. In a run of one connection
    past the server's rate, with a path of 900 bytes, the kernel counts at least 2 packets for
    each datagram it delivers.
    Mutations, each CAUGHT. Against `zig build test-worker`: a send that names ECT(1) for
    ECT(0); a receive that reads a codepoint the kernel did not report; a received CE that
    reads as ECT(0); a send that drops its segment length; a send that sets no codepoint flag;
    features that name no ECN; and no socket that coalesces. Against the h3 check: a client's
    configuration that names no ECN, which halts in colibri; one that names no segments; a
    receive that passes no codepoint, after which the server stops its marks; a send that
    carries no codepoint; and a send of segments that goes out as one datagram.
  - Mutations, each CAUGHT. Against the h3 check: a worker asked for h3 that speaks h2; TCP
    workers for h3; a send's record never freed; a send that stamps no request; and a datagram
    given to the client with another sender. Against `zig build test-worker`: a receive that
    ended with a datagram and is not submitted again; one that found no buffer and ends the
    client's; a cancel that submits again; and an address that loses its scope. The first of
    these was NOT CAUGHT by the h3 check, and has its unit test now.
  - Two paths have no test: a datagram longer than a buffer, which the adapter drops, and the
    close of each UDP socket at the end.
  - **What the step measured**, as step 6 measured. These are a container's numbers, and not
    the judge's:

    | Rate, req/s | Shape | Reached | Lateness p50 | Lateness p99 | Latency p50 | Latency p99 | Server's core |
    | ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
    | 20,000 | 32 × 16 | 20,000 | 26 µs | 258 µs | 72 µs | 834 µs | 0.45 |
    | 80,000 | 32 × 16 | 79,994 | 53 µs | 2.33 ms | 3.07 ms | 18.6 ms | 0.91 |
    | 160,000 | 32 × 16 | 158,940 | 696 µs | 64.0 ms | 3.44 ms | 67.1 ms | 0.94 |
    | 160,000 | 8 × 16 | 159,966 | 62 µs | 4.87 ms | 649 µs | 5.61 ms | 0.95 |

  - The server's core fills near 80,000 req/s on 32 connections, so these runs find the
    server's limit over h3 and not the tool's. This machine has no oha with h3 to compare.
- **Step 9, `--progress`.** **Check:** the counters agree with the final report, and check 5 on
  the judge.
- **Step 10, the judge.** A colibri branch whose `bench/run_latency.sh` runs the tool beside
  oha, in turns, through `bench.yml`'s `latency` input. **Check:** checks 3, 4 and 5 below.

No step needs what colibri lacks: the tool speaks h11, h2 and h3. Since colibri v0.26.0 it holds
the bench's shape of 64 streams on a connection (question 2).

What colibri's branch `claude/http-load-generator-zig-xfvci9` changes, at its commits `56d427a`
and `a6eb267` on colibri's main. The runs below measured the same changes as `bac3087` and
`56024ad`, before the branch was rebuilt on main:

- `bench/run_latency_paila.sh` builds the tool at a pinned commit, from github.com, which is
  public, so the workflow needs no token (question 1).
- At each rate oha loads a server, and then the tool loads it at the same rate, over the same
  URLs, for the same seconds, on the same 2 cores, with `--cpus 2,3`. It loads colibri, chi and
  axum, as check 3 names them. Over h2, h2-tls and h3 it holds 32 connections of 16 streams,
  where oha holds 8 of 64: 512 requests at once each.
- Over h2-tls and h3 the URLs name an address, so the tool trusts the test identity's key with
  `--pin-only --pin` (question 3).
- The tool's JSON keeps oha's members, so `bench/report_latency.py` reads each of its loads as a
  row `<server>@paila`. That report judged a load tool by its CPU share, which the tool's polls
  fill (decision 28). It now reads the tool's own `limit` for those rows.
- Check 4 asks for each worker's CPU share under 0.9, which decision 28 makes no measure of the
  tool's limit. The step judges the ceiling by the send lateness and the tool's own `limit`, and
  reports the CPU share beside them.
- `bench/report_latency_paila.py` adds a section of the tool's own figures to the report, from
  its JSON. For check 4, the highest rate at which the tool reached 95% of the rate in each round,
  the median p99.9 of its own send lateness stayed under 100 µs, and it named itself the limit in
  no more than half the rounds. For check 5, the script loads colibri at each rate a second time
  with `--progress lines`, and the report holds each median to the rounds of the other load.

  Run on 2026-12-02 on the judge, both `ubuntu-24.04-arm` runners, 3 rounds of 5 s at each rate
  from 2,000 to 320,000 req/s. Check 3 is colibri's run 46933270299 at `bac3087`. Checks 4 and 5
  are run 46941823956 at `56024ad`. The tool was at `5d366f1`.

  - **Check 3: not met as written, and the difference has its causes.** The tool reached 95% of
    the rate in 79 loads on each runner. In 73 to 74 of them its p50 is under the lowest round of
    oha, and in 77 to 78 its p99 is. The gap grows with the rate: for colibri over h2 at 80,000
    req/s, oha's p50 is 0.66 ms and the tool's 0.02 ms. That is the fourth expected difference,
    oha's own time. On the second runner the tool's own p99.9 lateness for that load is 17 µs,
    far under the gap, so the gap is not the tool's own time. In the 29 loads where the
    server held less than 95% of the rate, the tool's p50 and p99 are about twice oha's. That is
    the third expected difference: oha drops the requests in flight at its deadline, and the
    tool waits 5 s for them.
  - **Two differences come from the servers.** The first is axum's. Under the tool, its p99 over h2
    in cleartext was 32 / rate, one request interval of a connection: 1.60 ms at 20,000 req/s, and
    each run ended 40 ms late. oha's p99 there was 40.5 ms at 2,000 req/s. The cleartext server left
    Nagle's algorithm on, and the TLS server sets `TCP_NODELAY`. colibri's branch sets it in
    cleartext too at `6a0aba4`, and colibri's design §8 step 13f.9 records the check. In run
    46980866815 on the judge, axum's p99 at 20,000 req/s fell to 0.05 ms under the tool. At 2,000
    req/s under oha it fell to 0.21 ms.
  - The second is colibri's h3 server. It held 160,000 req/s under the tool with 0.49 datagrams a
    request, and 68,000 to 69,000 of 80,000 req/s with 1.6, its core at 1.00. Each count holds both
    directions, so 1.6 is less than one datagram each way. oha sends fewer datagrams a request and
    does not reach that limit. colibri's issue [#174](https://github.com/c4milo/colibri/issues/174)
    holds a profile of that cost.
  - **Check 4 in this run: not met.** The ceiling is 80,000 req/s over h11, 160,000 over h2 and over
    TLS, and 60,000 over h3 on the second runner, and 40,000, 80,000, 60,000 and 20,000 on the
    first. The targets were 160,000, 320,000, 320,000 and 160,000. On the first runner the tool's own
    p99.9 lateness at 2,000 req/s is 1.6 to 2.7 ms, and 16 to 52 µs on the second, so the machine
    set much of that gap. Each worker's CPU share is 1.00 from 10,000 req/s, 5,000 a worker, as
    decision 28 says, so the CPU part of check 4 measures the polls and not a limit.
  - **The owner's rulings of 2026-12-03.** Check 3 is met: its text admits a difference that the
    entry explains, and each difference above has a measured cause. Check 4 is measured again,
    because that run did not measure the tool's ceiling:
    - Over h11 the ladder went from 80,000 to 160,000 req/s, where colibri's server, on one core,
      reached 152,790. The tool's own p99.9 lateness was 24 µs at 80,000.
    - Over h2 the tool reached 319,958 of 320,000 req/s, with a p99.9 lateness of 261 µs, and
      59 µs at 160,000. No rate lay between the two.
    - Over h3 colibri's server sent 1.6 datagrams a request at 80,000 req/s, and held 64,934. At
      160,000 the tool reached 159,716 with 0.49 datagrams a request, and a p99.9 lateness of
      594 µs.
  - **The new run of check 4.** `bench/ceiling_ladder.sh` starts two `stall_server` processes on
    one port, on cores 0 and 1. colibri's listeners share their port over TCP and over UDP, and
    each h3 connection of the tool has a UDP socket of its own, so the kernel spreads the
    connections of each protocol over both servers. The tool, at its head, loads them from cores
    2 and 3 with the shapes of step 10, at 14 rates from 20,000 to 400,000 req/s, in 3 rounds of
    5 s. `bench/ceiling_ladder_report.py` applies check 4's rule of colibri's
    `bench/report_latency_paila.py`, and gives the servers' cores busy beside it. The workflow
    `Ceiling` runs both on two `ubuntu-24.04-arm` runners, as colibri's judge does.
  - **Check 4: met against the targets of this run.** Run
    [47044015437](https://github.com/c4milo/paila/actions/runs/47044015437) at `8337944`, on both
    runners, each a Neoverse N2. No server set a limit: each server's core was busy 0.90 of the
    time at most. The ceiling, in req/s, on the first runner and on the second:

    | Protocol | First runner | Second runner | Target before | Target now |
    | --- | ---: | ---: | ---: | ---: |
    | h11 | 80,000 | 100,000 | 160,000 | 80,000 |
    | h2 | 120,000 | 140,000 | 320,000 | 120,000 |
    | h2-tls | 120,000 | 120,000 | 320,000 | 120,000 |
    | h3 | 40,000 | 40,000 | 160,000 | 40,000 |

    - The owner ruled on 2026-12-03 that the targets become this run's ceilings. Each target is
      the lower runner's.
    - Over h2, h2 over TLS and h3 the tool sent 99.97% of the plan or more at each rate to
      400,000 req/s. Past the ceiling its sends leave late: the p99.9 lateness was 300 to 430 µs
      over h2 and over TLS, and 700 µs to 1.2 ms over h3.
    - Over h11 the tool reached 185,000 to 200,000 req/s at most. Each of its 128 connections
      holds one request, and the waited share was 0.999 there, so the connections' round trips
      set that rate.
    - The lateness has a known cause: a worker's cycle turns each connection's client, and a
      request waits for the cycle's end ([docs/performance.md](performance.md), "The tool's
      ceiling"). Fewer connections with more streams make a shorter cycle, which question 2
      waits for.
  - **Check 5: met, by the owner's ruling of 2026-12-03.** With and without `--progress lines`,
    the CPU time a request differs by 3.4 µs at most at each rate. The script's rule says no in
    9 of 36 rows on the first runner and 28 of 36 on the second. On the second, each load's
    rounds spread by less than a microsecond, and its p99.9 lateness moves by 1 to 10 µs in 26
    rows. That is less than the two runners differ by on one load. The owner ruled that such a
    move is no cost that the check can measure.
  - **Step 10 is met**, on 2026-12-03: checks 3, 4 and 5 hold under the owner's rulings of that
    day. The tag `v0.1.0` names the first release, which holds this entry.

- **Step 11, the review of the command line.** The owner asked for a review on 2026-12-02, and
  for each of its 14 findings. Each part below is one commit.
  - **11a, a number that says how it was made (decisions 21 and 22).** The verdict names a side
    only from a tenth of the requests, and the output writes what it read. The report records
    the build, the arguments, the system, the CPU and the cores. A build with no `-Drelease`
    says so first. `--cpus` holds each worker to a core.
    **Check:** the unit tests of `verdict`, `histogram`, `report`, `arguments` and `worker`,
    and three runs of `tools/run_check.sh`. Each plain run's JSON holds `limitSignals` and
    `environment`, and its stderr holds the build's line when the build is no release. In
    cleartext on Linux, a run under `--cpus` leaves one thread of the program held to that core
    alone.
    Met on 2026-12-02, in the container of step 5. A run of 20,000 req/s on 4 connections of 4
    streams said `limit: the tool` before, with each request answered and each worker at 0.22
    of a core. It says `none` now, with 0.6% of the requests that waited and 1.0% of the sends
    late, and a `tail` line of 1.39 ms.
    Mutations, each CAUGHT. Against the unit tests: the tool or the server named past a
    tenth and not at it; the server judged before the tool; a tail line under a tool verdict;
    waits that leave out the refused requests; a count of late sends that leaves out its
    bound's counter; a JSON string that keeps a quote; a Debug build with no build line; the
    server's line with the wrong share; `--cpus` that takes a core twice, a range that goes
    down, or `--worker-threads` beside it; a thread held to two cores; and a CPU model read
    from another line. Against the h11 check: a worker that does not hold its thread; a main
    thread that gives no core; no line for a build that is no release; a verdict that counts
    the queued sends as the tool's own; and `--cpus` that runs a worker for each core of the
    machine. Two were NOT CAUGHT at first, the last one and the CPU model's: the check now runs
    4 connections on one core, and the test reads a line whose key only starts alike.
  - **11b, a warm-up, a row for each second, and the histograms (decision 23).** `--warmup`
    plans seconds whose requests count in no percentile. The JSON has one row for each second
    of the plan, by the second a request was planned in, and each counter of three histograms.
    **Check:** the unit tests of `plan`, `worker`, `report` and `arguments`, and the protocol
    checks. In each plain run the rows and the latency histogram add up to the totals, and one
    row holds the slowest latency. A run with a warm-up of 1 s counts its 1,000 requests in the
    warm-up alone, and its total is the 2 measured seconds. In the stall run, each row but one
    at most holds a stall.
    Met on 2026-12-02, in the container of step 5. Against a server that stops for 50 ms once
    a second, at 2,000 req/s with a warm-up of 1 s, each of the 4 rows has a `latencyMax` of
    50.3 ms and a `latencyMean` near 1.44 ms.
    Mutations, each CAUGHT. Against the unit tests: a request counted in the next second's
    row; the first measured instant read as a warm-up instant; the warm-up's rows counted as
    measured; a merged row that keeps the lesser latency; a warm-up request's error counted; a
    drain's end that tells of no queued request; a queued request with no planned instant; rows
    numbered from 0; the first measured row marked as a warm-up row; a histogram that writes
    each empty counter; a warm-up line with no warm-up; and a warm-up of more than ten
    minutes. Against the h2 check: a warm-up response in the latency histogram; a warm-up send
    counted as a send of the run; a cancelled or a refused request in no row; a worker that
    hears of no warm-up; a total that starts at the warm-up; and a row with no greatest latency.
  - **11c, the method, the headers and the body (decision 24).** `-m`, `-H`, `-T`, `-d` and
    `-D` say what each request carries. The test server has `/post`, which answers 200 to a
    POST or a PUT with one header, one content type and one body, and 400 to another.
    **Check:** the unit tests of `arguments`, `paila` and `report`, and in each protocol check:
    a POST of a body, a PUT of the same body from a file, another body and another header that
    each get 400, a header that the client writes itself, and a file of one byte past 1 MiB.
    Met on 2026-12-02, in the container of step 5, over each of the five protocols.
    Mutations, each CAUGHT. Against the unit tests: a header's name that keeps its capitals,
    or holds a space; a value that keeps the spaces around it, holds a line end, or may hold
    no tab; a header that the client writes itself; a 17th header; `CONNECT` as a method; `-d`
    beside `-D`; a body with no `-m` sent as a GET; `-H` that may not repeat; a body of `-d`
    dropped; and a report that names no request. Against the h2 check: a request with no
    header, with no body, or always a GET; a file past 1 MiB cut short; and workers that hear
    of no method.
  - **11d, the patterns of the planned instants (decision 25).** Bursts, a ramp and random
    instants of a seed, beside the even plan.
    **Check:** the unit tests of `plan`, `arguments`, `worker` and `report`, and in each
    protocol check: bursts of 100 each 500 ms, which plan 200 requests in each second; a line
    from 100 to 500 req/s over 2 s, which plans 200 and 400; and random instants at
    1,000 req/s, whose seconds stay within 10% of 1,000, twice with one seed, whose rows agree.
    Met on 2026-12-02, in the container of step 5, over each of the five protocols. Random
    instants of seed 7 at 1,000 req/s planned 1,015 and 985 requests in two runs, and of seed
    8 planned 991 and 1,009.
    Mutations, each CAUGHT. Against the unit tests: a burst's requests spread over its
    period; one burst less; a ramp that plans its end rate for each second, or whose instants
    follow its first rate; each worker that draws the same gaps; a gap of twice its mean; random
    instants that never move; bursts beside `-q`; `--seed` with no random arrivals; a ramp
    beside a warm-up; `ms` read as `s`; a request past the last second with no row; and bursts
    written as a rate. Against the h2 check: a worker that hears of no pattern; a ramp of one
    second; and a run that drops its seed, which was NOT CAUGHT at first. The check now reads
    the seed back from the output.
  - **11e, a timeout, the connections opened, and a day (decision 26).** `-t` ends a request
    that has no response a time after its send. The output counts the connections that the
    clients opened, at the start and after it. `-z` takes a day, and bursts may not pass
    10,000,000 requests a second.
    **Check:** the unit tests of `arguments`, `worker` and `report`, and in each protocol check
    a timeout of 100 ms against a server that stops for 300 ms each second: the requests that
    the stall holds end `timeout`, and no response comes more than 150 ms after its send. Each
    plain run opens its connections at the start and none after it. Over h11 in cleartext,
    `tools/closing_server.py` closes each connection after 50 responses, and a run of 400
    requests on 2 connections opens at least 6 more.
    Met on 2026-12-02, in the container of step 5. With a timeout from the send, 8 requests
    timed out over h2 and 24 to 26 over h11, where each end closes its connection; the
    slowest answered request still waited 0.29 s from its plan in the queue. With a timeout
    from the plan, about 80 time out, so the check holds the count to 50.
    Mutations, each CAUGHT. Against the unit tests: `-t` under 1 ms; bursts past the most
    rate; no day for `-z`; a report that names no timeout or swaps the connections at and
    after the start; and a merge that drops the connections after the start, which was NOT
    CAUGHT at first, until the merge's test counted them. Against the h11 check: no request
    that ends at its timeout; a timeout from the plan, NOT CAUGHT at first, until the check
    bounded the count; a request past its timeout that keeps its stream; a timeout counted as
    no error; a scan each 100 ms; a connection opened again that counts as one of the start;
    and a main thread that gives no timeout.
  - **11f, values, messages, long names and the exit status (decision 27).** A rate takes `k`
    and `M`, and a plan's time takes a unit. A refused value names its flag's form and limits.
    A second URL, a rate under 1, and a plan that does not start each have a message that says
    what to do. Each flag that a person types often has a long name. A run with no response
    exits with 3.
    **Check:** the unit tests of `arguments`, `report` and `worker`, and in each cleartext
    protocol check: a port with no server names `refused` and the count of connections. Over
    h11, `tools/closing_server.py --silent` answers the preamble alone: each request times out,
    the report is written, and the run exits with 3.
    Met on 2026-12-02, in the container of step 5.
    Mutations, each CAUGHT. Against the unit tests: `k` read as a hundred; a rate that is no
    whole number taken and cut; a rate under 1 with no hint; a bare number that is no time; a
    plan's time with a part of a second; a second URL as a flag given twice; a refusal that
    names no flag; no `--rate`; a form of `-c` with no limit; a queue line with a p99 when no
    request left the queue; and two NOT CAUGHT at first, until a test read each long name and
    the merge of the preamble's causes: no `--data-file`, and a merge that drops those causes.
    A fraction of seven digits was NOT CAUGHT too, until a test refused `1.1000000k`.
    Against the h11 check: a run with no response that exits with 0, and a preamble's failure
    that names no cause.
  - **11g, a worker wakes before each planned instant, and `--busy-poll` (decision 28).** A
    worker's timed wait ends 200 µs before its deadline, and it polls the loop from there.
    `--busy-poll` keeps each worker from blocking. Decision 21 also counts a request that ends
    unsent while its connection is closed, so a run whose server ended reads `server`.
    **Check:** the unit tests of `worker` and `arguments`, and the h11 check. At 200 req/s the
    p50 of the tool's own lateness stays under 100 µs, and a worker's CPU share passes half only
    under `--busy-poll`. In a run whose server ends in its middle, `waited` holds each request
    refused at a connect. A Debug build spends about 190 µs of its own on a send, so `zig build
    h11-check -Drelease` holds the rule of time, and a Debug build holds the CPU shares.
    Met on 2026-12-02, in the container of step 5. Decision 28 gives the numbers.
    Mutations, each CAUGHT. Against `test-worker`: a timed wait to the deadline, a wait that
    ignores `--busy-poll`, and a count of unsent requests that counts the preamble's, a queued
    one, a sent one, one on an open connection or the warm-up's. Against `test-arguments`: a
    flag that sets nothing. Against `h11-check`: a wait and a run that pass no `--busy-poll`, and
    a wait that ignores it. Against `h11-check -Drelease`: a wait that blocks to the deadline,
    and an end of a request that counts no unsent one, which `h11-check` catches too once the
    check reads `waited` beside the requests refused at a connect. Four mutants did not compile
    at first, since Zig refuses an unused parameter, and each was written again so that it
    compiled.
  - **11h, a terminal's report and a live progress line (decision 29).** A terminal gets the
    text in color, laid out for a person, and `--progress` redraws one line in place. `--color`
    and `NO_COLOR` decide the color, and `--no-tui` keeps one line a second.
    **Check:** the unit tests of `report`, `paila`, `worker` and `arguments`. The terminal's text
    of the fixed result is `src/report/testdata/result_terminal.txt` byte for byte, and holds
    each number of the plain text. The live line is `src/report/testdata/progress_live.txt`. In
    the h11 check, `tools/tty_run.py` runs the program on a pseudo-terminal. It must write color
    and the live line, and erase the line before the report. It must write no color with
    `NO_COLOR=1`, with `TERM=dumb` or with `--color never`, and color with an empty `NO_COLOR`.
    `--no-tui` must give color and one progress line a second. A pipe must get the plain text,
    and `--color always` gives color there too.
    Met on 2026-12-02, in the container of step 5.
    Mutations, each CAUGHT. Against `test-paila`: a choice that ignores `NO_COLOR`, a dumb
    terminal or `--no-tui`, and a line that reads its latency from the lateness decades.
    Against `h11-check`: an empty `NO_COLOR` that turns color off, a summary that always writes
    the plain text, a `--progress` that never draws the live line, and a live line not erased.
    Against `test-report`: a bar that cuts down in place of rounding. Against `test-worker`: a
    bound that ignores its share. Against `test-arguments`: a `--color` that reads each value
    as `auto`, and a `--no-tui` not kept. Two were NOT CAUGHT at first, until a test read the
    live bar at 15 of 60 seconds and the heading's color of a Debug build. One more, a response
    counted in no decade, was written again so that it compiled.
  - **11i, paila's own flag names (decision 30).** The owner ruled that paila need not keep
    oha's flags. `-r`, `-d`, `-s`, `-X`, `--content-type`, `--body`, `--body-file`, `--urls`,
    `--bursts <n>/<time>`, `--pin-only`, `--workers`, `--format` and `--progress <live \|
    lines>` take the place of oha's names. The step records above keep the names they ran with.
    **Check:** the unit tests of `arguments` and `paila`, and the five protocol checks, which
    `tools/run_check.sh` now runs with the new names alone. A test holds each of oha's names to
    `UnknownFlag`.
    Met on 2026-12-02, in the container of step 5: each check passed over h11, h2, h11 over TLS,
    h2 over TLS and h3.
    Mutations, each CAUGHT. Against `test-arguments`: `--bursts` that reads its two numbers in
    the other order, that takes a value with no slash, or that drops either limit; `--progress
    lines` read as `live`, and any value read as `lines`; `-q` and `--insecure` kept beside the
    new names; `-d` that names the body; `-s` and `-X` that name nothing; `--progress` that takes
    no value; and an empty form for `--progress`. Against `test-paila`: `--progress lines` that
    draws the live line. Against `h11-check`: `--progress lines` that prints nothing.
  - **11j, gRPC calls (decision 31).** The owner asked for gRPC on 2026-12-02, after a load of
    connect-zig's ELIZA server counted each failed gRPC call as a 200. `--grpc` sends each
    request as a gRPC call over h2 or h3, and the output counts each response's `grpc-status`.
    **Check:** the unit tests of `arguments`, `paila`, `worker` and `report`. In the protocol
    checks over h2, h2 over TLS and h3, the test server's `POST /grpc` answers grpc-status 0 in
    its trailers to a call that carries `application/grpc`, `te: trailers` and one framed message,
    and 3 to another. Its `POST /grpc-unavailable` answers 14 in its head alone. `/post` answers
    no gRPC status. Each run's `grpcStatusDistribution` must hold each request in that code, or
    in `none`. Over h11 `--grpc --http-version 1.1` must stop with status 2. A run against
    connect-zig's ELIZA server, by hand, counted `0 OK` over h2 and h3 for a sentence, and `3
    INVALID_ARGUMENT` for an empty one.
    Met on 2026-12-02, in the container of step 5: each check passed over h11, h2, h11 over TLS,
    h2 over TLS and h3.
    Mutations, each CAUGHT. Against `test-worker`: the head's status over the trailers'; no
    status read from a head alone; a code of 17 taken; a missing status counted as OK; a merge
    that drops the codes or the missing statuses. Against `test-paila`: a body sent unframed, a
    length written least significant byte first, and a Compressed-Flag of 1. Against
    `test-arguments`: no content type added, h11 with no version, h11 taken, a GET taken,
    another content type taken, and a call with no body sent as a GET. Against `test-report`:
    the JSON's `none` dropped, its member always null, and no text line or terminal row.
    Against `h2-check`: no status counted, no room for the trailers or for the head, a summary
    that passes no counts, workers never told of `--grpc`, and a warm-up's calls counted. The
    last was NOT CAUGHT until a gRPC run of the check took a warm-up. A loop that refused each
    byte that is no digit was NOT CAUGHT, since the parse refuses those bytes too: it is gone.
- **Step 12, a ladder of rates on kept connections (decision 34).** The owner asked for it on
  2026-12-03. `-r` takes a list of rates, each step runs on the connections of the preamble, and
  `--bound` stops the ladder at the first step that does not hold.
  **Check:**
  - The unit tests of `arguments`: a list of rates and its limits; a list that does not rise; a
    list beside `--bursts` or `--ramp-to`; `--bound` with no list; each percentile, and each
    time at its limits.
  - The unit tests of `verdict`: each rule of a step that holds, alone and at its edge, such as
    95% of the rate reached and the percentile at the bound.
  - The unit tests of `report`: the JSON's `ladder`, the step that oha's members describe, and
    the text's table, against fixed results.
  - A protocol check over each protocol: `stall_server` gains `GET /slow`, which holds the
    loop's thread for 200 µs a request, so one server core answers 5,000 req/s at most. A run of
    `-r 1k,2k,8k,16k --bound p99=10ms` must hold 1k and 2k, stop at 8k with `stoppedBy`
    `requests`, and plan no request at 16k: 8k answers about 4,800 req/s, under 95% of its rate,
    and the requests come before the bound. A run of `-r 500,1k --bound p50=100us` against
    `/slow` must stop at its first step with `bound`, since each request takes 200 µs. A run
    with a warm-up whose steps each hold must report its last step. Each connection must stay
    open: its `connectionsOpened.afterStart` is 0. A run with no `--bound` must run each step.
    Each step's rows must add up to its requests, and a step that held must have its percentile
    under the bound. The verdict judges the tool first, so a step that breaks a rule may read
    `tool`: at 8k most requests wait for a connection, and on a busy machine a few late sends of
    the rest pass a tenth. In a Debug build the verdict may name the tool at any step. Either
    ends the ladder, and the check takes it.
  - colibri's `bench/run_latency_paila.sh` can then run one paila for each server and protocol
    in place of one for each rate. That change is colibri's, after a paila release.
  Met on 2026-12-03, in the container of step 5: each check passed over h11, h2, h11 over TLS,
  h2 over TLS and h3, and `h11-check -Drelease` passed. Six runs of the first ladder against a
  ReleaseSafe build each held 1k and 2k, and stopped at 8k with `requests`: 8k answered 4,546 to
  4,799 req/s, and the verdict named the server. One run before them failed 2k by its bound, with
  a p99 of 27.8 ms, and the same rate alone then held twice with a p99 under 1 ms. That run's
  cause was not found. The first `h11-check -Drelease` read `tool` at 8k, beside a build of
  colibri's tests: the check then took the tool at a step that breaks a rule, and passed.
  Mutations, each CAUGHT. Against `test-verdict`: a step at 95% of its rate that fails, a
  percentile at the bound that fails, a status of 400 ignored, and the requests judged before the
  tool. Against `test-worker`: drain times added, and a restart that drops the preamble's
  failures. Against `test-paila`: a ladder whose steps each held that names no stop. Against
  `test-report`: the last column padded, no `≥` when the tool stopped the ladder, each row in
  step 0, and `held` read as "not the tool". Against `test-arguments`: two equal rates, a 33rd
  rate cut, and `--bound` beside one rate. Against the ladder runs of the h11 check, on a
  ReleaseSafe build: the last step judged reported, a step that breaks a rule that stops
  nothing, a later step's tally not restarted, the first step's count without its warm-up, each
  step with the warm-up, `/slow` that holds no time, and the output's rate of the first step.
  Two were NOT CAUGHT at first: the test of 95% never reached it exactly, and `run_ladder.zig`
  was in no list of the program's test files.
  The tag `v0.2.0` names the release that holds this step.
- **Step 13, each step of a ladder carries its own figures (decision 34 as amended).** The owner
  ruled it on 2026-12-04, so that colibri's latency run can run one ladder for each server and
  protocol and keep each section of its report. Each step adds `started`, its statuses, its
  causes, its own send lateness, its verdict's signals and each worker's CPU time.
  **Check:**
  - The unit tests of `report`: a step's new members against fixed bytes, and the step of the
    fixed result with its instant.
  - The unit tests of the program: a step's instant on the loops' clock reads as seconds since
    1970, and an instant before 1970 reads as 0. The system's clock reads past the loops' clock
    by more than 2025's seconds.
  - The ladder runs of each protocol check: a step's statuses add up to its answered requests,
    its causes to its failed and refused ones at least, and its signals and CPU times describe
    its plan. Each step starts after the step before it has run its seconds, and at most 0.5 s
    after its drain. The step reported holds the run's statuses, causes and own figures. The
    ladder with no bound runs a warm-up, because a Debug build's verdict names the tool at the
    first step of the ladder with a bound.
  Met on 2026-12-04, in the container of step 5: each check passed over h11, h2, h11 over TLS,
  h2 over TLS and h3. Mutations, each CAUGHT. Against the ladder runs of the h11 check: a step's
  instant without the offset between the clocks, the statuses and the CPU times of the step
  reported in each step, the p99.9 of the own send lateness read at the p99, and the instant read
  before the warm-up. That last was NOT CAUGHT at first: in a Debug build the ladder with a
  warm-up ran one step, so the ladder with no bound runs a warm-up now. Against `test-paila`: the
  offset subtracted. Against `test-report`: no causes written, and each CPU share of one more
  second.
  The tag `v0.3.0` names the release that holds this step.
- **Step 14, clients sized by `-s` (decision 2 as amended on 2026-12-04).** colibri's judge ran
  its latency benchmark under paila 0.3.0 and found the tool the limit at 80,000 req/s over h11.
  The cause was in paila 0.2.0: each colibri client held 100 requests, and colibri's client reads
  each of its slots at each event. A run whose `-s` is `narrow_streams_max` or less now holds
  clients of 16, and a wider run holds clients of 100.
  **Check:**
  - The unit test of `narrow`: 1 and 16 take the narrow clients, and 17 and 100 do not.
  - A worker of the wide clients refuses, by assertion, a run that the narrow clients serve. So
    each protocol check, whose runs hold `-s` of 1, 16 and 100, runs both kinds of client.
  - The filter, in the container of step 5: colibri's `http-server --routes github` on core 1,
    paila on cores 2 and 3, 5 s at each rate, over colibri's 131 GET routes.
  Met on 2026-12-04. At 80,000 req/s, `-c 128` over h11 and `-c 32 -s 16` over h2, the share of late
  sends was 0.6% to 1.6% under paila 0.1.0, 8% to 49% under 0.2.0 and 0.3.0, and 0.5% to 1.5% with
  the narrow clients. 0.1.0's p99 of the own send lateness was 72 to 169 µs, 0.3.0's and 0.2.0's 379
  to 1,876 µs, and the narrow clients' 41 to 184 µs. The commits from 0.1.0 to 0.2.0 were measured
  one by one: the lateness came with `584f56e`, which set the clients to 100. Under perf at 80,000
  req/s over h11, six functions of colibri's client took 50% of the samples with clients of 100, and
  12% with clients of 16. 64 h3 connections at `-s 1` held 33 MB at their peak, against 35 MB.
  Mutations, each CAUGHT: `narrow` true below 16 alone, against `test-worker`; the wide clients over
  h11, against the h11 check; the wide clients over h2 and over h3 in each run, and the narrow ones
  in each run, against the h2 and h3 checks.
  The tag `v0.3.1` names the release that holds this step. colibri v0.26.3 removed the cost of
  the wide clients the same day, and the tag `v0.3.2` names the release that imports it.
- **Step 15, each step of a ladder carries its latency histogram (decision 34 as amended on
  2026-12-20).** The owner ruled it on 2026-12-20, so that colibri's latency chart draws the
  distribution of each server's responses at one rate, as its WebSocket latency chart does. A
  step held three percentiles, and the run's `histograms` describe one step alone. Each step
  adds `histograms`, with `latency` alone, in the form of the run's member.
  **Check:**
  - The unit tests of `report`: a step's counters against fixed bytes, and a step with no
    response, whose `latency` is empty.
  - The unit test of the program: a ladder of three steps, each judged from a tally of its own
    latency. Each step's histogram holds its own count and its own greatest value after the last
    step.
  - The ladder runs of each protocol check: a step's counters add up to its answered requests,
    their bounds rise, each holds a value, and each percentile of the step is in the counter
    that holds its rank. The step reported holds the counters of the run's `histograms.latency`.
  Met on 2026-12-20, in a container of 4 cores of Linux 6.18 on x86-64: each check passed over
  h11, h2, h11 over TLS, h2 over TLS and h3. Mutations, each CAUGHT. Against `test-paila`: a
  step's histogram read from the sum that the next step clears, and no copy of the sum's
  histogram. Against `test-report`: no counter written, and each counter written with no value.
  Against the ladder runs of the h11 check: each step given the first step's histogram.
  paila 0.4.0 is the release that holds this step.

## 14. The checks the tool must pass

1. **A clock the tests control.** Step 3. The tests pass each instant to `plan` and `histogram`
   as a value. A stall of 50 ms shows in the latency of each request planned in it.
2. **A server that stalls.** Step 5. `stall_server` stops for 50 ms once a second. The load is
   2,000 req/s with a window of 2 requests. 5% of the plan falls in a stall, so the p99 must
   be over 30 ms and the p99.9 over 40 ms. Only the 2 requests in flight are slow from their
   send: 0.1% of each second. So the same run's p99 counted from each send stays under 10 ms,
   and the test requires both. Step 3 holds the same on a clock that the test controls, at
   10,000 req/s with a window of 4.
3. **Agreement with oha where oha is not the limit.** Step 10. On the judge, at 2,000 to 80,000
   req/s, against colibri, axum and chi, over each protocol, the tool and oha load in turns in
   one job. The tool's p50 and p99 must fall within the spread of oha's rounds, or the step's
   entry explains the difference. Four differences are expected, and each has a cause to test:
   - Over TLS, oha's 33 ms start is in its p99 of a 5 s load. The preamble removes it.
   - oha's stops at 65,536 and 131,072 requests are in its p99.9, and not in its p99.
   - oha aborts the requests in flight at the deadline. The tool waits for them.
   - oha's own time for each request is in its p50. The send lateness says what the tool's is.
4. **Its ceiling.** Step 10. Over each protocol, the highest rate at which the tool reaches 95%
   of the rate in each round, the median p99.9 of its send lateness stays under 100 µs, and the
   tool names itself the limit in no more than half the rounds, with the run that measured it.
   The targets on 2 of the judge's cores: 120,000 req/s over h2 and h2 over TLS, 80,000 over
   h11, and 40,000 over h3. The owner set them on 2026-12-03 from step 10's second run, where
   two servers shared one port. The first targets were 320,000 and 160,000. A worker's CPU share
   is no part of the check, since decision 28 fills it with polls.
5. **`--progress` costs nothing measurable.** Steps 9 and 10. The same load with and without the
   option, in turns, gives the same send lateness and the same CPU time a request, within the
   spread of the rounds. The owner ruled on 2026-12-03 that a lateness that moves by less than
   two runners differ by on one load is the same.

## 15. Risks, and what is measured and not assumed

- **The first targets were priors.** Step 10 measured lower ceilings, and the owner set the
  targets to them (§14, check 4). At 320,000 req/s on 2 workers, a worker has 6.25 µs for each
  request, in user space and in the kernel. colibri's server takes 1.5 µs a request over h2 and
  2.0 µs over TLS on the judge (colibri's README chart). A client that takes twice that fits.
  Step 6 measured it in a container: the tool takes 6.1 µs a request at 320,000 req/s, on both
  workers together, and reaches 500,000 req/s.
- **h3 and h11 have less room.** colibri's server takes 3.9 µs a request over h3 and 6.5 µs over
  h11. At 160,000 req/s a worker has 12.5 µs.
- **A hosted client receives into one buffer with one operation at a time.** A worker with 64
  h11 connections submits up to 128 operations a cycle. If the ceiling check finds that cost,
  decision 3 names the next choice: `client.ConnectionPool` with the tool's own receives.
- **A timed wait in a virtual machine.** The judge is a GitHub runner. A wake from a timed wait
  may take tens of microseconds there. That figure is recalled and not measured. Step 5 measures
  the send lateness at low rates, where each request follows a wait.
- **The loop's clock has the resolution of a tick.** [§7](#7-a-workers-cycle) says what that does
  to each instant. Decision 36 measured the bias of a response's end read at a tick's start, and
  the worker now reads the clock again after a tick that returned events. Check 3 shows whether
  a bias is left.
- **Softirq time counts in no thread.** [§9](#9-the-limit-the-tool-or-the-server) says why `late`
  and not `busy` is the main signal.
- **A release pins the tool.** A fix that colibri makes for question 2 reaches the tool only in a
  release, by a new URL and hash.

## 16. Rulings and open questions

The owner ruled on 2026-12-01. [docs/decisions.md](decisions.md) holds each ruling with what it
beat.

1. **The name and the repository.** The repository is `c4milo/paila`, which the owner created,
   and the owner chose the name. Each commit goes to `main`. One part stays open: colibri's
   `bench.yml` fetches the tool in step 10, so a private repository needs a token there.
2. **16 requests on a connection (decision 2).** The first design stopped h2 and h3 until
   colibri's client held 64. The owner objected on 2026-12-01 that nothing is stopped, and that
   is right: the tool speaks h2 with up to 16 streams on a connection, and holds 512 requests
   at once on 32 connections. One part stayed open: 64 streams on one connection needed
   colibri's `requests_max` to be a count that a program sets. Ruled on 2026-12-03: colibri
   v0.26.0 takes the count, and `-s` is 100 at most over h2 and h3, and 16 over h11 (decision 2
   as amended). Ruled on 2026-12-04: a run whose `-s` is 16 or less holds clients of 16, since a
   client of 100 costs about six times as much at each event (decision 2 as amended). colibri
   v0.26.3 removed that cost the same day, and paila 0.3.2 imports it.
3. **`--insecure` (decision 9), now `--pin-only` (decision 30).** Ruled: the flag judges no
   chain, date or name, and trusts the keys that `--pin <sha256>` names. Ruled the same day: with no flag the tool trusts the
   operating system's trust store. The tool then resolves a host name once, at the start. The
   owner ruled on 2026-12-01 that cocuyo resolves it (decision 19).
4. **Worker threads (decision 7).** Ruled: one worker a core at most, and the output says both
   counts.
5. **The preamble (decision 8).** Ruled: each connection answers one GET before the start.
6. **The end of a run (decision 10).** Ruled: the tool waits up to 5 s for the requests in
   flight, and counts each one left as `no response`.
7. **Blocking, not spinning (decision 6).** Ruled: a worker blocks when it is idle.
8. **The limits of [§12](#12-named-limits).** Ruled: the values stand.
9. **Which connection takes a request. Open.** The connections take requests in turn
   ([§6](#6-the-window-and-the-queue)). One trial of step 6 filled the streams of one connection
   before the next. From 240,000 to 400,000 req/s over h2, the latency p50 fell from between
   285 µs and 474 µs to between 48 µs and 57 µs, and the server's core from 0.95 to between
   0.82 and 0.92. The tool's own cost did not move. That order changes the load: few
   connections carry the requests at one time. The tool keeps the turns until the owner rules.
10. **The `busy` signal (decision 13).** Ruled on 2026-12-02 with the review of the command
    line: the verdict reads the send lateness alone, by a share (decision 21). Step 6 showed
    that a worker's CPU share is near 1 well below the tool's top rate.
11. **A connection closed after each request. Open.** oha's `--disable-keepalive` opens a new
    connection for each request, which loads a server's handshakes. colibri 0.26.5's hosted
    client gives a program no call that closes one connection, and refuses a `connection`
    header, so the tool cannot ask for it (decision 26). It needs a colibri issue.
12. **A response's end (decision 36).** A tick that did not wait reads the clock at its start,
    so a response that its system call returned read an instant before its bytes came. Ruled
    on 2026-12-20: the worker reads the loop's clock again after a tick that returned events,
    and each response that the cycle completes ends at that reading.
