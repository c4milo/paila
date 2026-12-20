# paila decisions

Each entry is a choice with what it costs and what it beat. An entry marked **owner** waits for a
ruling and is not settled; [design §16](design.md#16-rulings-and-open-questions) lists them. A
settled entry is argued again, and not edited in code.

A fact about another tool says where it comes from: colibri's step 13, that tool's source, or
recall. A recalled fact was not checked in this work.

| Decision | Title | State |
| ---: | --- | --- |
| [1](#decision-1) | A new tool in Zig on colibri and Rotor | settled by the request |
| [2](#decision-2) | A connection holds 16 streams, colibri's limit | adopted, 2026-12-01, amended 2026-12-03: 100 streams, 16 over h11 |
| [3](#decision-3) | One hosted `colibri.Client` for each connection | adopted, ruled 2026-12-01 |
| [4](#decision-4) | The plan is a function of the start, the rate and the index | adopted, ruled 2026-12-01 |
| [5](#decision-5) | Time is the loop's clock, and a tick that submits does not block | adopted, ruled 2026-12-01, amended by 36 |
| [6](#decision-6) | A worker blocks when it is idle | ruled 2026-12-01, amended by 28 |
| [7](#decision-7) | One worker a core at most | ruled 2026-12-01, amended 2026-12-02 |
| [8](#decision-8) | Each connection answers one request before the start | ruled 2026-12-01 |
| [9](#decision-9) | The system's trust store by default, and pins under `--insecure`, now `--pin-only` | ruled 2026-12-01, amended 2026-12-02 |
| [10](#decision-10) | The tool waits for the requests in flight when the plan ends | ruled 2026-12-01 |
| [11](#decision-11) | A bounded queue for each worker, oldest first | adopted, ruled 2026-12-01 |
| [12](#decision-12) | A log-linear histogram of fixed size | adopted, ruled 2026-12-01 |
| [13](#decision-13) | Two signals say which side was the limit | adopted, ruled 2026-12-01 |
| [14](#decision-14) | The memory is mapped once, at the start | adopted, ruled 2026-12-01, amended 2026-12-03 |
| [15](#decision-15) | The JSON keeps oha's members and adds one object | adopted, ruled 2026-12-01 |
| [16](#decision-16) | A response body is bounded in version one | adopted, ruled 2026-12-01 |
| [17](#decision-17) | A worker keeps its progress counters always | adopted, ruled 2026-12-01 |
| [18](#decision-18) | `-p`, now `-s`, over h11 is the depth of a pipeline | adopted, 2026-12-02, amended 2026-12-02 |
| [19](#decision-19) | cocuyo resolves a URL's host name | ruled 2026-12-01 |
| [20](#decision-20) | The UDP sockets of h3 do what colibri's own client does | ruled 2026-12-02 |
| [21](#decision-21) | The verdict names a side from a tenth of the requests, and writes what it read | ruled 2026-12-02, amended 2026-12-02 |
| [22](#decision-22) | The output records how a number was made, and `--cpus` places the workers | ruled 2026-12-02 |
| [23](#decision-23) | A warm-up, a row for each second, and the histograms' counters | ruled 2026-12-02 |
| [24](#decision-24) | Each request carries the method, the headers and the body of the command line | ruled 2026-12-02 |
| [25](#decision-25) | A plan has one of four patterns of planned instants | ruled 2026-12-02, amended 2026-12-02 |
| [26](#decision-26) | A timeout from the send, a count of connections, and a day | ruled 2026-12-02 |
| [27](#decision-27) | Values that a person types, and messages that say what to do | ruled 2026-12-02, amended 2026-12-02 |
| [28](#decision-28) | A worker wakes before each planned instant, and `--busy-poll` never sleeps | ruled 2026-12-02 |
| [29](#decision-29) | A terminal gets the report in color, laid out for a person, and a live progress line | ruled 2026-12-02, amended 2026-12-02 |
| [30](#decision-30) | paila's flags have names of their own | ruled 2026-12-02 |
| [31](#decision-31) | `--grpc` sends gRPC calls and counts each gRPC status | ruled 2026-12-02 |
| [32](#decision-32) | A run in a terminal shows its progress unless asked not to | ruled 2026-12-02 |
| [33](#decision-33) | The help is laid out for a terminal, and `paila` alone prints it | ruled 2026-12-02 |
| [34](#decision-34) | A run takes a ladder of rates on kept connections, and a bound stops it | ruled 2026-12-03, amended 2026-12-04: each step carries its own figures, and 2026-12-20: its latency histogram |
| [35](#decision-35) | Charts of the comparison, each named with paila's version and commit | ruled 2026-12-04 |
| [36](#decision-36) | A response's end is read after the tick that returned it | ruled 2026-12-20 |

## Decision 1

**A new tool in Zig on colibri and Rotor.** The request settles it. This entry records what each
other choice would leave unsolved.

The tool must do three things at once: send on a plan and time from the plan, speak h11, h2, h2
over TLS and h3, and stay under the server's cost on 2 of the judge's cores.

The alternatives refused:

- **oha on more cores.** colibri measured it (design §8 step 13f.8, "A third core for oha"). On
  2 of the judge's cores oha reaches about 166,000 req/s over h2. A third core moved that limit
  about 20%, to near 200,000 req/s, with colibri's core at 35%. So half as many cores again gave
  a fifth more rate, and the limit stayed oha's. The judge has 4 cores, and the server takes
  one, so no fourth core is left for oha. A larger runner changes the judge of colibri's
  decision 33 and each baseline measured on it. More cores also leave two faults:
  - oha keeps each result in an array that grows (`src/result_data.rs` of v1.16.0 says so), and it
    stops at each power of two of its count (colibri step 13j). It plans nothing in a stop.
  - oha waits about 33 ms before each ClientHello, inside its measurement.
- **h2load patched to time from its plan.** h2load is about 6 times faster than oha. colibri's
  step 13j measured its `--rps`: a burst about each 10 ms, and a silence of 6 ms to 8 ms after
  it. It also found one silence of 11.7 ms to 24.0 ms in 7 of 12 loads of 40 s. A patch must
  replace the burst timer with one planned instant for each request, add the queue and the
  histograms, and write the JSON. That is a fork of a C++ program in nghttp2's tree, carried
  against each release. The unexplained silence would then be ours to find. h2load stays the
  second tool that checks a result, as in step 13j.
- **Nighthawk.** It has an open-loop mode and speaks h11, h2 and h3. By recall, it times each
  request from its send, and its build is Envoy's, under Bazel. By recall also, its cost a
  request is above oha's, since each request crosses Envoy's codecs and filters. No part of this
  entry was measured.
- **wrk2.** It sends at a fixed rate and times each request from its intended instant. By
  recall, it speaks HTTP/1.1 alone, plans each connection apart, and discards its first 10 s as
  calibration. It cannot load three of the four protocols.

Cost: a tool to build and to prove, and a second user of colibri's client, which finds that
client's limits (decision 2).

## Decision 2

**A connection holds 16 streams, colibri's limit.** colibri v0.25.0 holds 16 requests on one
client connection: `client.constants.limits.requests_max` sizes `Slots.slots` and the QUIC
connection's `streams`. A program sets a pool's connections, 64 at most, and its requests, 1,024
at most. It does not set this count, and a pool opens one h2 connection (colibri decision 125).
The bench keeps 64 streams on each of 8 h2 or h3 connections.

The tool speaks h2 and h3 with `-p` of 16 at most, each connection a client of its own. It holds
the bench's 512 requests at once on 32 connections. The first design stopped h2 and h3 until
colibri's client held 64. The owner objected on 2026-12-01, and the objection is right: the limit
stops one shape, and no protocol.

**owner.** 64 streams on one connection: colibri's client takes the requests of a connection as a
count, in a release that the tool then pins. Ruled on 2026-12-03: see the amendment below.

The alternatives:

- **The tool drives the protocol modules.** `h2.Connection`, and `h3.Connection` over
  `quic.Connection`, hold 128 and 100 streams, and each is public. The tool then repeats what
  colibri's `src/client/connection/` and `src/client/quic/` do: the TLS handshake and ALPN, the
  records, the flow-control windows, QUIC's datagrams and timers. It gains the exact instant a
  request's frame is written. It is the largest build, and a second client to keep correct
  beside colibri's own.
- **32 connections of 16 streams, and no more.** It is what the tool does today. colibri step
  13f.8 measured that shape under oha: the h3 p99 at 80,000 req/s rose from 13.69 ms to 29.81
  ms. So the bench's own shape still needs the count above, and check 3 needs oha in each shape.
- **A copy of colibri's client inside the tool, with the limit raised.** The request forbids it:
  the tool reaches into no internal of colibri.

Cost: until colibri's count moves, a run of 8 connections holds 128 requests at once and not
512. The count itself is a design change in colibri, and a larger client connection, since each
request holds a slot.

Amended on 2026-12-03. colibri v0.26.0 lets a program set the requests of one client connection,
`connection_requests`, up to `client.constants.limits.connection_requests_max`, 100 (colibri
decision 186). The owner ruled the same day:

- `-s` is 100 at most over h2 and h3. The client of each connection holds 100 requests.
- `-s` is 16 at most over h11, the depth of colibri's pipeline. Past it, the client keeps a
  request in its slot until a response comes, and the run would count that wait as the server's.
  The command line refuses a larger `-s` over h11, and says why.
- A worker maps the slots of `-s` alone, once at the start (decision 14). A slot holds a request,
  its response and a body of 16 KiB. Only colibri's client is sized for 100.

Measured on x86-64 Linux 6.18 with Zig 0.16.0, the same in Debug and in ReleaseSafe: a
connection over TCP takes 1,402,400 bytes, and 24,832 more for each slot. One over QUIC takes
5,148,832 bytes, and 24,832 more for each slot. So at `-s 16` they take 1,799,712 and 5,546,144
bytes, where colibri v0.25.0's took 1,774,832 and 4,117,456. The QUIC client is 1,428,672 bytes
larger for its 84 more streams.

The alternatives:

- **64 slots in each connection's type,** the bench's shape. Each connection takes 64 slots
  whatever `-s` asks: 2,980,976 bytes over TCP.
- **100 slots in each connection's type.** 3,885,584 bytes over TCP and 7,632,016 over QUIC for
  each connection of each run: 4 GB over TCP at 1,024 connections.
- **Let colibri queue past 16 over h11.** Each latency then holds the client's own wait.

Amended on 2026-12-04. A run whose `-s` is 16 or less, `narrow_streams_max`, holds clients of 16
requests. A run of a wider `-s` holds clients of 100. Each h11 run holds the narrow clients. The
owner ruled it the same day, after colibri's judge ran its latency benchmark under paila 0.3.0.

colibri's client reads each of its slots on each event it gives: `Slots.owing`,
`Slots.oldest_reportable` and `Slots.count`. So a client of 100 costs about six times one of 16,
whatever `-s` is. In the container of step 5, at 80,000 req/s, `-c 128` over h11 and `-c 32 -s
16` over h2, 8% to 49% of paila 0.3.0's sends were late, against about 1% under paila 0.1.0. With
clients of 16 the share was 1% again. On the judge the tool was the limit at 80,000 req/s over
h11, and at 160,000 over h2.

A narrow client also maps less: 24,864 bytes less for each connection over TCP, and 1,428,672
less over QUIC. So at `-s 16` a connection maps what it mapped under colibri v0.25.0.

The alternatives:

- **Clients of 100 in each run,** as the amendment of 2026-12-03 ruled. Each run pays for 100
  slots at each event.
- **A client of each size from 1 to 100.** Each size is a type of its own, and the build compiles
  the worker once for each. Two sizes take back the cost for each run of the bench.
- **A colibri client whose scans read only the slots in use.** It is colibri's change, and paila
  waits for a release. It is the better fix for each `-s`, and an issue on colibri asks for it.

colibri v0.26.3 made that change on 2026-12-04
([colibri#175](https://github.com/c4milo/colibri/issues/175)): each walk of a client's slots
stops at the last one held. paila 0.3.2 imports it. Under callgrind at 1,000 req/s, a request
took about two thirds fewer instructions with clients of 100 and about a third fewer with clients
of 16. A client of 100 now takes within 3% of one of 16. So a run of `-s 17` to `-s 100` no
longer pays for each slot at each event. The narrow clients still map less memory.

## Decision 3

**One hosted `colibri.Client` for each connection.** A worker holds its connections as an array
of clients, and turns each one on its own Rotor loop.

Why: the tool must know which connection is free and when a request leaves. One client that is
one connection gives both with a count the tool keeps. `.hosted` puts each client on the worker's
loop, beside the worker's own schedule.

The alternatives refused:

- **`.private` clients.** Each runs a loop of colibri's own on the thread that calls `run`. A
  worker could hold one, and could not put its schedule on that loop.
- **One pool of many h11 connections for each worker.** The pool chooses the connection, opens
  connections one at a time, and holds 64 at most. The tool could not say which connection a
  request waits for.
- **`client.ConnectionPool` with the tool's own socket code.** The tool would receive with
  Rotor's multishot operations and provided buffers, and could drop a body it does not read. It
  repeats `colibri.Client`'s driver. It is the next choice if check 4 finds the driver's
  operations too dear, and that run decides.

Cost: 128 clients for the h11 load, each with its own tables, and one turn for each client that
had work in a cycle.

## Decision 4

**The plan is a function of the start, the rate and the index.** Request `i` is planned at
`start_ns + i * 10^9 / rate`, belongs to worker `i mod workers`, and asks for URL `i mod urls`.

Why: no event of the run can move such a plan, so a stall of any side delays no planned instant.
The integer form adds no error from one request to the next.

The alternatives refused:

- **A timer for each request, armed from the last send.** Each late send moves each later
  instant. That is the coordinated omission the tool exists to remove.
- **A schedule for each connection.** wrk2 plans each connection apart, by recall. A slow
  connection then delays only its own requests, and the total is not evenly spaced.
- **A random URL for each request, as oha picks it.** It needs a random source, and two runs then
  ask for different URLs.
- **Work that moves between workers.** A worker with a full window could give a request to one
  with a free stream. The workers would then share a queue, and a cache line.

Cost: a worker whose connections are slow queues its own requests while another worker has free
streams. The output shows it as queue wait.

## Decision 5

**Time is the loop's clock, and a tick that submits does not block.** The request rules that time
comes from the loop's clock. `rotor.Loop.now_ns` returns what the last tick read: at its start, or
after its wait.

The send instant must be the reading at the start of the tick that submits the send. After a
tick that blocked, `now_ns` is the later reading. So the worker polls with a wait of 0 while an
operation waits to be submitted, and blocks only in a tick with nothing to submit.

The alternatives refused:

- **The instant of the `request` call.** It leaves out the rest of the worker's cycle before the
  bytes go to the kernel. That time is the tool's own, which the send lateness must hold.
- **The reading after a tick that blocked.** A request sent before a wait of 100 µs would read
  100 µs late.
- **A clock that the worker reads itself, once before each tick.** One read costs about 20 ns, by
  recall, and one blocking tick would then serve. The request rules it out. It is the first thing
  to argue again if check 4 shows the second system call in the tool's cost, or check 3 a bias.

Cost: a cycle that submits and then waits makes two system calls. A response's end that arrives
inside a polling tick reads early by less than that call.

Measured on 2026-12-01 in a container (design §13 step 5): at 2,000 req/s over h11 a request
takes four ticks and two events.

Amended on 2026-12-20 by decision 36, which the owner ruled. A response that the system call of
a polling tick returned read early by more than this entry's cost allowed: by the whole call,
and to its own send instant when its request left in that call. So the worker reads the loop's
clock again after a tick that returned events, for the end of each response. The send instant
stays the reading at the tick's start.

## Decision 6

**A worker blocks when it is idle.** The owner ruled on 2026-12-01 that the
proposal stands.
A worker with nothing due waits in the kernel, to
its next planned instant at most. It sets its timer slack to 1 ns, and polls only for a wait
under `wait_ns_min`.

Why: the output gives each worker's CPU time, and `bench/report_latency.py` reads the threads'
run time from `/proc`. Both mean work only when an idle worker does not run.

The alternatives:

- **Spin always.** A worker that polls reads the clock each few hundred nanoseconds, so its
  lateness has no wake in it. Its CPU share then reads 1.0 at each rate, the report's rule calls
  each rate the tool's, and on 2 cores the workers leave the kernel's softirqs no idle core.
- **Rotor's `spin_budget_ns`.** It polls after the loop's last event, and not before a planned
  instant.
- **Block, then spin for the last 50 µs before each planned instant.** It bounds the wake's
  lateness. Above 20,000 req/s a worker, where the requests are 50 µs apart, it spins without
  end.

Cost: each request that follows a wait is late by the kernel's wake. Step 5 measures it. If the
p99.9 passes 100 µs at rates where a worker waits, this entry is argued again with that number.

Measured on 2026-12-01 in a container, and not on the judge (design §13 step 5): at 2,000
req/s the median send lateness is 67 µs and the p99.9 is 1.86 ms. The container's own p99.9,
from each send, is over 0.4 ms at each rate, so its p99.9 tells nothing of the wake. A trial that
polled for the last 200 µs before an instant took the median lateness at 20,000 req/s from 18
µs to 6 µs, and each worker's CPU share from 0.55 to 0.98. The judge's run of step 10 decides
whether this entry is argued again.

Amended on 2026-12-02 by decision 28, which the owner chose before the judge's run. On the
machine of step 5 the p50 of the tool's own lateness passed 100 µs at 400 req/s, so the verdict
named the tool at low rates. A worker's timed wait now ends 200 µs before its deadline, and
"spin always" is `--busy-poll`, a flag that a run asks for.

## Decision 7

**One worker a core at most.** The owner ruled on 2026-12-01 that the
proposal stands.
The tool runs `min(--worker-threads, cores, connections)`
workers, where `cores` counts the cores the process may run on. The output gives the count asked
and the count run.

Why: a worker that waits for a core sends late, by a scheduler's slice. `bench/run_latency.sh`
passes `--worker-threads 4` on 2 cores, because oha's threads left cores idle with 2 (colibri step
13f.8). A worker of this tool is one loop, and leaves no core idle while it has work.

The alternative: **run the count asked.** The script then passes 2. It keeps the flag's plain
meaning, and lets a person run 4 workers on 2 cores to measure it.

Cost: the flag does not mean what it means for oha, and the output must say so each time.

Amended on 2026-12-02 by decision 30: the flag is `--workers`.

## Decision 8

**Each connection answers one request before the start.** The owner ruled on 2026-12-01 that the
proposal stands.
In the preamble each connection
sends one GET of the first URL. The start comes after the last response.

Why: colibri opens a connection when a request needs one, and has no call that only connects. A
plan that starts on closed connections puts each handshake in the first latencies. colibri step
13j found that fault in oha: 33 ms of TLS start filled the p99 of a 5 s load.

The alternatives refused:

- **Connect under the plan, as oha does.** The first requests then measure handshakes.
- **Discard the first seconds.** wrk2 discards 10 s, by recall. The run then takes longer, and
  the count of seconds to discard is a guess.

Cost: one request for each connection that no histogram holds. The output counts them and gives
their time.

## Decision 9

**The system's trust store by default, and pins under `--insecure`.** The owner ruled both parts
on 2026-12-01. colibri's `tls.Trust` is `web_pki`, with anchors, a name and a date, or `pins`,
the SHA-256 of a SubjectPublicKeyInfo. No trust accepts any key.

The ruling:

1. With no flag, the tool verifies each server against the operating system's trust store. It
   reads the bundle that `SSL_CERT_FILE` names, or else the first of the usual paths that
   exists, through `tls.pem.anchors`. The server name is the URL's host.
2. `--cacert <file>` names a bundle in place of the system's.
3. `--pin <sha256>` adds a pin, in hex. Beside anchors, the chain must also carry a pinned key.
4. `--insecure` selects `Trust.pins`, which judges no chain, date or name. `--insecure` with no
   pin stops with a message that says so. The colibri branch computes the pin of its test
   identity once, and passes it.

One part follows from the ruling and is not ruled: a certificate names a host, so a URL may
name one, and the tool resolves it once, at the start, with the system's resolver. The
alternative is a `--connect-to` flag and no lookup.

The alternatives refused:

- **A trust in colibri that accepts any key.** chapulin trusts a server by a pinned key, a CA key
  or a chain to anchors, and has no mode that checks nothing. Such a trust needs an issue on
  colibri and on chapulin. With it, the script would swap one binary and change no argument.
- **No default trust, so each `https` run names a pin or a bundle.** A person who loads a public
  server would have to find its key first.
- **A second TLS stack that reads the server's key first.** The tool would hold code that
  verifies nothing, and h3's servers listen on UDP alone.

Cost: `--insecure` is not oha's, the script gains one argument, and a person who wants no
verification at all cannot have it. The tool reads a file of the system and one name from its
resolver, both before the plan starts.

Amended on 2026-12-02 by decision 30: the flag is `--pin-only`.

## Decision 10

**The tool waits for the requests in flight when the plan ends.** The owner ruled on
2026-12-01 that the proposal stands.
After the last planned
instant the tool plans nothing, and waits `drain_ns_max`, 5 s, at most. Each request with no
response then ends `no response`, and lowers `successRate`.

Why: the requests in flight at the end are the slow ones. oha aborts them, counts them as
`aborted due to deadline`, and leaves them out of its success rate (`src/result_data.rs` of
v1.16.0). Its percentiles then miss the tail of the last instants.

The alternative: **wait without a bound.** A server that never answers would hold the tool, and
the bench's script with it.

Cost: a run takes up to 5 s more than `-z` says. `bench/run_latency.sh` waits for the process, so
it needs no change.

## Decision 11

**A bounded queue for each worker, oldest first.** A request whose worker has no free stream
waits in that worker's queue of `queue_requests_max` entries. A request that finds the queue full
ends `refused`, under the name `queue full`.

Why: the request rules the bound and the named error. Oldest first gives each request the wait
that the plan's order implies.

The alternatives refused:

- **No bound.** Under a server that does not hold the rate, the queue and each latency grow with
  the time of the load.
- **Newest first.** The requests sent would have short latencies, and the oldest would wait to
  the end.
- **A queue for each connection.** A request would wait for one connection while another has a
  free stream.

Cost: at a rate the server does not hold, a request waits behind a full queue. 262,144 requests
at 160,000 req/s a worker are 1.6 s.

## Decision 12

**A log-linear histogram of fixed size.** 2,048 linear counters of 1 µs, then 1,024 counters for
each power of two up to 60 s: 17,408 counters of 8 bytes. The request rules log-linear buckets of
3 significant digits from 1 µs to 60 s; this entry fixes the layout.

The alternatives refused:

- **Each latency kept in an array.** It gives exact percentiles. Its memory grows with the
  requests, which is the store that oha copies in its stops.
- **Decimal buckets, 900 for each decade.** The index needs a division or a table, where a power
  of two needs a count of leading zeros.
- **Counters of 4 bytes.** A counter overflows at 4.29 billion, so a limit on the requests of a
  run must guard it.
- **A sketch with a relative error, such as DDSketch.** It serves a range that is not known in
  advance. This range is known.

Cost: 136 KiB for each histogram, five for each worker.

## Decision 13

**Two signals say which side was the limit.** The tool was the limit when the requests that were
not queued left late, or when a worker had no idle time. Otherwise the server was, if a request
waited. [Design §9](design.md#9-the-limit-the-tool-or-the-server) holds the rule.

The alternatives refused:

- **The CPU share alone.** It leaves out softirq time, and it reads low for a worker that is late
  for another cause, such as a core it shares.
- **The send lateness alone.** At a rate past the server's, each request waits in the queue, and
  no request is left to show the worker's own lateness.
- **The server's core.** The tool does not know the server's process. The bench's script does,
  and `bench/report_latency.py` keeps that rule.

Cost: two limits, `tool_lateness_ns_max` and `worker_busy_share_max`, whose values the judge's
runs must support.

Seen on 2026-12-01 in a container (design §13 step 5): the machine's own noise puts the p99.9
lateness over 100 µs at each rate, so each run there names the tool, also one whose server was
the limit. A machine that noisy cannot tell the two apart by this rule.

Seen the same day over h2 (design §13 step 6): from 240,000 req/s each worker's CPU share is
0.98 or more, and the tool reaches 600,000 req/s. A worker with a send to hand over does not
block (decision 5). So `busy` names the tool well below its top rate, and design §16 question 10
asks whether the verdict keeps it.

## Decision 14

**The memory is mapped once, at the start.** The main thread maps each worker's clients, slots,
queue and histograms from the counts on the command line, each under its named limit. Nothing
allocates after the start.

The alternative refused: **static arrays at the limits.** colibri step 13f.8 records the cost: a
Debug build stores such arrays in the program's file, 115 MB for 32 server connections.

Cost: the heap rule of the lint names the one file that maps.

Amended on 2026-12-03: each piece comes from `rawAlloc`, which writes no byte. `alloc` fills each
byte with 0xAA in a safe build, so each page of each connection's client was in memory from the
start, the pages that a run never uses too. The kernel now gives a page memory when the program
first writes it.

Measured on x86-64 Linux 6.18 with Zig 0.16.0 and a ReleaseSafe build: 64 connections at 1,000
req/s for 2 s against `stall_server`. The peak resident memory fell as follows.

| Run | With the fill | With no fill |
| --- | ---: | ---: |
| h2, `-s 1` | 115.5 MB | 18.3 MB |
| h2, `-s 100` | 269.0 MB | 43.7 MB |
| h3, `-s 1` | 418.8 MB | 39.3 MB |
| h3, `-s 100` | 572.4 MB | 67.8 MB |

Cost: a byte that a piece's owner reads before it writes reads zero, and not 0xAA, so a safe
build does not show that read. Each owner writes its piece first: the window and the tally clear
theirs, and the queue reads an entry after it writes it.

## Decision 15

**The JSON keeps oha's members and adds one object.** `summary`, `latencyPercentiles`,
`statusCodeDistribution` and `errorDistribution` have oha's names and units. The tool's own
figures are in one member named for the tool.

The alternatives refused:

- **A format of its own, and a change of `bench/report_latency.py`.** The request rules that the
  script swaps one binary.
- **Each member of oha's JSON.** oha reports DNS and connect times for each request, and sizes.
  The tool would fill them with zeros.

Cost: `summary.successRate` counts refused and unanswered requests, which oha has not.

## Decision 16

**A response body is bounded in version one.** Each stream holds a buffer of
`response_body_bytes_max`, 16 KiB. A longer body ends `too_large`.

Why: `colibri.Client` takes whole bodies, and has no call that hands a body in pieces. The
bench's response is 3 bytes, and downloads are out of scope.

The alternative refused: **`client.ConnectionPool` with streamed responses**, which decision 3
keeps as the next choice.

Cost: the tool cannot load a URL with a large response.

## Decision 17

**A worker keeps its progress counters always.** The counters of `--progress` are plain adds on
cache lines of the worker's own, with or without the option. The main thread loads them once a
second.

The alternatives refused:

- **Counters only under the option.** The hot path then holds a branch on the option, and the
  option changes the work that check 5 compares.
- **The main thread reads the histograms.** Each read takes a worker's cache lines, about 2,200
  for one histogram.
- **Each worker prints.** A write to a terminal can block a loop.

Cost: a few adds for each request that no run without `--progress` reads.

## Decision 18

**`-p` over h11 is the depth of a pipeline.** With `-p` above 1, an h11 connection sends up to
`-p` requests before the first response (RFC 9112 §9.3.2). colibri's client does it: a pool of
one connection pipelines (colibri decision 88), up to `h11.constants.limits.pipeline_depth_max`,
which is 16. With no `-p`, a connection holds one request, as before.

Why: the owner asked on 2026-12-02 whether the tool can pipeline. With one request on a
connection, the test server's core fills near 160,000 req/s before the tool does. A pipeline of
16 on 8 connections keeps pace at 500,000 req/s (design §13 step 6b).

What a pipeline changes in a run:

- The responses of a connection come in the order of its requests. One slow response delays
  each one after it, and each latency holds that wait.
- The server may read several requests in one read.

The alternatives refused:

- **`-p` over h11 stays refused.** One request on a connection is what oha sends and what the
  bench's h11 shape holds. It stays the default. A refusal leaves out a load that an h11 server
  must take (RFC 9112 §9.3.2).
- **A flag of its own, such as `--pipeline`.** It gives a second name to the requests of a
  connection at once.

Cost: an h11 client holds 16 slots where it held one.

Amended on 2026-12-02 by decision 30: the flag is `-s`.

## Decision 19

**cocuyo resolves a URL's host name.** The owner ruled it on 2026-12-01. A URL's host that is a
name is resolved once, at the start, on the main thread:

1. The system's hosts file gives the address, when it names the host.
2. Else cocuyo's engine asks the name servers of the system's `resolv.conf` for the name's IPv4
   addresses, and then for its IPv6 ones.
3. Each connection goes to the first address.

The engine runs on a Rotor loop that the main thread makes for the lookup and ends before the
workers start. The build binds the workers' Rotor into it, so the program holds one Rotor. Each
query's id and case pattern come from a seed of the system's entropy.

Why: steps 5 to 8 resolved a name with the system's resolver through Zig's `std.Io`, which the
owner had not ruled on. cocuyo is the owner's resolver, on the loop that the tool already runs.

What the tool does not do, which the system's resolver does:

- It walks no search list, and reads no `nsswitch.conf`. It asks for the name as the URL writes
  it.
- It prefers an IPv4 address when a name has both.

The alternatives refused:

- **The system's resolver.** It is a second resolver beside the owner's.
- **`--connect-to <address>`, and no name in a URL's host.** The trust of an `https` run needs
  the name, and a person then resolves it by hand.

Cost: a fourth package, and a module of the program that imports Rotor.

## Decision 20

**The UDP sockets of h3 do what colibri's own client does.** The owner asked for it on
2026-12-02. Step 8's adapter named no feature of its sockets, so:

- colibri's client set no ECN codepoint, and the adapter passed none that arrived. The server
  marked 2 packets of each connection, got no count back, and stopped (RFC 9000 §13.4.2).
- Each send carried one datagram.
- No socket coalesced what arrived, so the kernel cut each batch that the server sent.

The adapter now names both features of a host, and opens each socket as colibri's own Rotor host
opens it:

1. **ECN.** It sets the codepoint that colibri names on each send, and passes the codepoint of
   each datagram that arrives (RFC 9000 §13.4).
2. **Segments, on Linux.** colibri gives the datagrams of one turn as one send, and the kernel
   cuts it into datagrams of one length (UDP_SEGMENT).
3. **Coalesced receives, on Linux.** The kernel gives the datagrams that the server sent as one
   batch in one receive (UDP_GRO), and Rotor hands each over by itself. A receive buffer holds
   65,535 bytes for it, Rotor's `coalesced_bytes_max`. It held 2,048.

Why: a server that the tool loads must run the paths that a real client makes it run. colibri's
own client does all three, and so does quinn, which oha speaks h3 through. On the loopback
device a server's coalesced receive runs only when the client sends segments, and the server
pays to cut its own batches when the client does not coalesce.

What it changes, measured (docs/performance.md, "What the UDP adapter's batches change"):

- **GET requests with a short path: nothing.** Each request is one datagram, and each response
  is one, so no send has a second segment. The lateness and the latency are the same.
- **Requests that fill most of a datagram: the server answers about 20% more a second** on 8
  and on 16 connections, with its core full both ways. Step 8's adapter understated the server.
- **One connection past the server's rate answers about 40% fewer.** A batch arrives whole, so
  the server works on all of it while the client waits, and then the client works while the
  server waits. With one datagram a send the two overlap. More than one connection restores the
  overlap.

The alternatives refused:

- **ECN alone.** It costs nothing and changes no rate. It lost because the server's coalesced
  receive would then never run on the loopback device, where the judge measures.
- **A flag for each feature.** A flag is a way to measure a server under a client that no
  program is. The command line stays as it is.
- **Segments off, to keep the one-connection rate.** That rate is the tool's and the server's
  turns added, and no load of the benchmark has that shape.

Cost: each worker that speaks h3 maps about 16 MiB for its 256 receive buffers, where it mapped
0.6 MiB. A buffer's pages are touched only as far as a receive fills them.

## Decision 21

**The verdict names a side from a tenth of the requests, and writes what it read.** The owner
asked for it on 2026-12-02, with the review of the command line. It answers question 10.

Decision 13's rule named the tool when the p99.9 of its own lateness passed 100 µs, or when a
worker ran 0.9 of the plan's time. It named the server when one request waited. Three faults:

- One late send in a thousand named the tool. A run of 20,000 req/s, with each request answered
  and each worker at 0.22 of a core, said `limit: the tool`.
- A worker does not sleep when its next request is due inside its timer's slack. So its CPU
  share reads near 1 from about 100,000 req/s, far under the rate it holds.
- The line gave two causes with "or", and no number.

The rule now:

1. `tool` when a tenth or more of the tool's own sends left 100 µs late or more. Its own sends
   are those that found a free stream on an open connection at their planned instant.
2. Else `server` when a tenth or more of the planned requests found no free stream or no open
   connection at their planned instant: they waited in the queue, the full queue refused them,
   or their connection had to connect again first. A request that waited and then had no
   response by the drain's end counts once (fixed on 2026-12-02: the rule first added the
   unanswered requests too, so such a request counted twice).
3. Else `none`.
4. The output writes each count, each share and each limit. When the tool was not the limit and
   the p99.9 of its own lateness passes 100 µs, a `tail` line says that the latency past p99
   holds it.
5. The rule reads no CPU time. The output keeps each worker's share.

Why a tenth: at the tool's top rate, measured in step 6, the p50 of its own lateness passes
100 µs, so more than half of its sends are late. Under that rate the share stays under 2%. A
tenth is far from both.

The alternatives refused:

- **A lower p99.9 limit, or a p99.** Each is one point of a tail that the machine's noise sets.
- **Keep the CPU share at a higher limit.** A worker that does not sleep reads 1 at any limit.
- **Three more names, such as `noise`.** `bench/report_latency.py` reads three names. The
  `tail` line and `limitSignals` carry the rest.

Cost: a run whose tool is late for 5% of its sends says `none`. The shares are in the output
for a reader who wants a stricter rule.

Amended on 2026-12-02: the connection is part of the stream. A timeout ends an h11 request by
closing its connection, and a server may close a connection after some responses. The next
request then found a free stream on a closed connection, and left only after the client
connected again. The rule counted that wait as the tool's own lateness: a run against a server
that answered nothing said `the tool: 100.0%`. The worker now counts each report of a
connection, and a send that follows a report made after its request was taken waited for the
server. The `connected` line says how many requests waited so, and `limitSignals.waited` holds
them. A request that ends unsent while its connection is closed waited too: after the first fix,
a run whose server ended in its middle read `none` in a ReleaseSafe build, though two thirds of
its requests found no open connection. It reads `server` now.

## Decision 22

**The output records how a number was made, and `--cpus` places the workers.** The owner asked
for both on 2026-12-02, with the review of the command line.

1. **The build.** `--version`, the first line of the text and the JSON name the build mode. A
   build with no `-Drelease` prints one line to stderr before it runs. Such a build ran 20
   times slower in a measurement of 2026-12-02, and its output did not say so.
2. **The environment.** The JSON holds the arguments as they were given, the seconds since
   1970 at the start, the system's name, release and machine, the CPU's model, and the cores
   that the process may run on. The text holds one `machine` line.
3. **`--cpus <list>`.** Each worker's thread is held to one core of the list, in its order. The
   tool runs one worker for each core named, and no more than the connections.
   `--worker-threads` may not stand beside it. A core that the process may not run on stops
   the run.

Why `--cpus`: with no placement the system puts a worker on any core, the server's too when
both run on one machine. The layout of the judge needed a script that held each thread from
outside, by its id.

The alternatives refused:

- **Hold each worker to a core by default.** The tool cannot know which core the server has.
- **`taskset` alone.** It holds the whole process to a set of cores, and each worker may still
  move inside it.
- **Refuse to run a Debug build.** The checks of `zig build test` run one.

Cost: the JSON grows by one object, and the report by two lines.

## Decision 23

**A warm-up, a row for each second, and the histograms' counters.** The owner asked for them on
2026-12-02, with the review of the command line. Three gaps:

- The first second of a run counted. A server with a JIT, a cold cache or a pool that grows
  answers its first requests slowly, and each percentile held them.
- A stall or a drift inside a run left no trace after the run. `--progress` writes text to
  stderr alone.
- The output held nine percentiles of the latency. Two runs could not be added, and no other
  percentile could be read.

What the tool does now:

1. **`--warmup <time>`** plans its seconds before the measured ones, at the same rate and on the
   same connections. A request planned in them is sent and awaited as each other. It counts in
   `warmup` and in its second's row, and in no histogram, no status, no cause and no total.
   INV-1 holds over both sets together, and the worker halts when its rows and its pacer differ.
2. **`perSecond`** has one row for each second of the plan. A request counts in the row of its
   planned second, whenever it ended. So a row is a part of the plan, and the rows of two
   workers add up.
3. **`histograms`** writes each counter of the latency, of the latency from the send and of the
   tool's own lateness that holds a value.

Why by the planned second: a row by the second a response arrived moves a slow response into a
later row, away from the stall that made it slow. A row by the plan keeps a stall with the
requests it delayed.

The alternatives refused:

- **Discard the first seconds silently**, as wrk2 does by recall. Non-negotiable 2: the output
  counts each request.
- **A percentile for each second.** It needs a histogram of 136 KiB for each second and each
  worker. The mean and the greatest value cost 24 bytes, and they show a stall.
- **A second file for the histograms.** One JSON document is what `bench/report_latency.py`
  reads, and a reader that wants no histogram skips one member.

Cost: 72 bytes a second for each worker, and a JSON that grows with the seconds and with the
counters in use: about 540 entries in a run of 3 s against a server that stalls.

## Decision 24

**Each request carries the method, the headers and the body of the command line.** The owner
asked for it on 2026-12-02, with the review of the command line. Version one sent a GET with no
header of its own, so it could load no POST route and nothing behind a token.

1. `-m <method>` names the method. With a body and no `-m` the method is POST, as curl's is.
2. `-H "<name>: <value>"` adds a header, and `-T <type>` adds `content-type`. A run holds 16.
3. `-d <body>` gives the body, and `-D <file>` reads it from a file of 1 MiB at most.
4. Each request of a run carries the same three, and so does the preamble's. The output names
   the method, the count of headers and the bytes of the body.

The tool refuses, at the command line: a method that is no token or is `CONNECT`, a header
whose name is no token, a value with a control byte, and each header that colibri's client
writes itself. That list is colibri 0.25.0's. A header that a later colibri reserves fails each
connection's preamble, and the run does not start.

The alternatives refused:

- **A body for each URL, or a script, as wrk's Lua.** One request shape serves the routes that
  colibri's benchmarks post to. A script is a second program to keep in step with the tool.
- **`-d` with GET by default, as oha.** A GET with a body is a mistake more often than a
  choice. `-m GET -d` still sends one.
- **Headers given to colibri unchecked.** The first sign of a bad one would be a preamble that
  fails with no cause.

Cost: 16 header names of 64 bytes in the options, and a file's body mapped once for the run.

## Decision 25

**A plan has one of four patterns of planned instants.** The owner asked for it on 2026-12-02,
with the review of the command line. The even plan is the one that judges a server's latency,
since a tool that sends in clumps hides it. A server also meets loads of other shapes, and the
tool could make none.

1. **`even`**, the default: request `i` is planned `i / rate` after the start.
2. **Bursts**: `--burst-delay <time>` and `--burst-rate <n>` plan `n` requests at one instant,
   each period. oha has the same two flags, so a script carries over. The tool refuses `-q`
   beside them, as oha does.
3. **A ramp**: `--ramp-to <rate>` changes the rate in a line from `-q` over the plan's seconds.
   A ramp finds the rate at which the latency turns in one run, and each second's row shows it.
4. **Random instants**: `--arrivals random` draws the gaps between one worker's requests from
   `--seed`, exponential, so the arrivals are a Poisson process, as the requests of many
   clients that do not know of each other are.

Non-negotiable 1 holds for each: an instant is a function of the command line, and no event of
a run moves it. Each latency counts from it, a burst's too, so a burst's last request shows the
wait behind the ones before it.

The alternatives refused:

- **Bursts as a fault of the timer**, as oha's `-q` makes them. A shape that the tool does not
  choose cannot be named in the output.
- **A schedule from a file of instants.** A file of a million instants is a second input to keep
  with each result. The four patterns and a seed name each plan in a line.
- **A ramp in steps.** A line has no edge at which the server's queue fills at once, and its
  rows give the same steps.

Cost: one more pattern for each check to read, and a draw of SplitMix64 and a logarithm for each
random request.

Amended on 2026-12-02 by decision 30: one flag, `--bursts <n>/<time>`, takes both numbers of a
burst, and paila keeps no flag for a script of oha's.

## Decision 26

**A timeout from the send, a count of connections, and a day.** The owner asked for them on
2026-12-02, with the review of the command line.

1. **`-t <time>`** ends a request that has no response this long after its send: `failed`, with
   the cause `timeout`. A request that waits to be sent counts from its planned instant. The
   worker looks for such requests each tenth of the timeout, so a request ends at most a tenth
   past it. Its stream passes to the oldest request of the queue. With no `-t`, a request waits
   for the drain's end, 5 s after the plan, as before.
2. **`connectionsOpened`** counts the connections that the clients opened in the preamble, and
   after it. A server that closes connections, as nginx does after `keepalive_requests`, makes
   the clients open them again, and each handshake costs the server. The output now shows it.
3. **`-z` takes a day**, which a soak needs, where it took an hour.
4. **Bursts may not pass 10,000,000 requests a second**, the most of `-q`. A burst of 100,000
   each 100 µs planned more requests than a plan holds, and an assertion halted the run.

The alternatives refused:

- **A timeout from the planned instant.** A request that waits behind a stall then ends before
  it is sent, and the run measures the tool's queue. A timeout is the client's patience with a
  response, and a client starts to wait when it sends.
- **A connection closed after each request**, as oha's `--disable-keepalive`. colibri's client
  opens a connection on demand, and gives a program no call that closes one, and it refuses a
  `connection` header. It waits for a colibri call (design §16, question 11).
- **A rate under 1 request a second.** Bursts of 1 make it: `--burst-delay 2s --burst-rate 1` is
  0.5 req/s, evenly spaced.

Cost: a scan of each stream of the worker each tenth of the timeout, and a row of 72 bytes for
each second of a run, 6 MiB a worker for a day.

## Decision 27

**Values that a person types, and messages that say what to do.** The owner asked for them on
2026-12-02, with the review of the command line.

1. **Rates and times with units.** `-q` and `--ramp-to` take `k` and `M`, as `40k` and `1.5M`.
   A rate must be whole, and one under 1 is refused with the bursts that make it. `-z` and
   `--warmup` take a unit, as `10m`, and a bare number is seconds. Their time is whole seconds,
   since each row of the output is one second.
2. **A refusal names the form.** A value past its limit prints the flag's form and its limits.
   Before, `-c 2000` printed "the value is outside the flag's limits" and no limit.
3. **Messages that were wrong or empty.** A second URL said "the flag is given twice"; it now
   points to `--urls-from-file`. A plan that does not start names the cause of each preamble's
   failure. A queue whose requests never left it printed "p99 0 ns"; it now says that none
   left. `--insecure` with no `--pin` prints the command that reads a key's SHA-256.
4. **Long names**: `--rate`, `--duration`, `--connections`, `--streams`, `--header`,
   `--content-type`, `--data` and `--data-file`, beside the short ones that oha and curl use.
5. **Exit status 3** when the plan ran and no request got a response. A script that runs the
   tool sees a server that answered nothing, and the report is still written.

The alternatives refused:

- **Fractions of a request a second.** A plan is whole requests, and bursts of 1 space them as
  evenly. A rate in thousandths would change each pattern and each count of the plan.
- **Exit status 3 at the first error.** A load test meets errors on purpose. The status says that
  the run measured nothing, and the output says the rest.
- **`--insecure` as curl's, with no pin.** colibri verifies each server by a pin or by anchors,
  and a run that trusts any key measures a server that it did not name.

Cost: the arguments module gains a file of messages, and the help text gains its groups.

Amended on 2026-12-02 by decision 30: the short letters are paila's own. `-r`, `-d`, `-s`, `-X`,
`--content-type`, `--body` and `--body-file` stand where its item 4 named oha's and curl's letters.

## Decision 28

**A worker wakes before each planned instant, and `--busy-poll` never sleeps.** The owner chose
it on 2026-12-02, after the runs of the walkthrough named the tool at low rates. It amends
decision 6.

A worker blocked in the kernel until its next planned instant. On the machine of step 5, a core
that slept woke late. A C program that only slept to an instant, with 1 ns of timer slack, woke
121 µs late at p50 after 2.5 ms, and 43 µs late after 500 µs. So at 400 req/s nine sends in ten
of the tool's own left 100 µs late or more, and the verdict named the tool. A warm-up of 5 s
changed nothing, since each gap sleeps again. A server on a core of its own changed nothing
either. A worker that slept read each response late too, so the latency held the wake.

The rule now:

1. A worker's timed wait ends `wake_margin_ns`, 200 µs, before its deadline. The worker polls
   the loop from there to the deadline.
2. `--busy-poll` keeps each worker from blocking at all. It reads each response when it lands,
   and holds its core for the whole run. A run that asks for it places the workers apart from
   the server with `--cpus`.

Measured on 2026-12-02 on the machine of step 5, with 2 connections, the server held to core 0
and the workers to cores 2 and 3, in two rounds of 3 s each. Each cell gives the p50 of the
tool's own lateness, the p50 of the latency, and each worker's CPU share:

| Rate | Before | The margin | `--busy-poll` |
| ---: | --- | --- | --- |
| 400 req/s | 129–137 µs, 350–384 µs, 0.03 | 16–17 µs, 262–275 µs, 0.04 | 14 µs, 171–175 µs, 0.99 |
| 2,000 req/s | 80–88 µs, 253–258 µs, 0.12 | 14 µs, 166–183 µs, 0.24–0.25 | 8–9 µs, 81–130 µs, 0.99 |
| 20,000 req/s | 17–18 µs, 57–60 µs, 0.55–0.58 | 4 µs, 29–30 µs, 0.99 | 4 µs, 29–30 µs, 0.99 |

The share of the tool's own sends that left 100 µs late or more fell from 83% to 86% at 400 req/s
to 1.0% to 2.1%, and from 37% to 39% at 2,000 req/s to 0.8% to 1.1%. What stays in the latency
at 400 req/s under `--busy-poll` is the server's own wake on this machine.

The alternatives refused:

- **A margin of 100 µs.** At 400 req/s, 6% to 9% of the tool's own sends still left late.
- **A margin of 400 µs.** At 2,000 req/s a worker's CPU share was 0.44 against 0.24, and its
  sends left no earlier.
- **`--busy-poll` by default.** Each worker holds a core at 1 req/s, and on a machine that the
  server shares, the workers take its cores (decision 6).
- **Rotor's `spin_budget_ns`.** It keeps a loop awake for up to 1 ms after its last event, so it
  may catch a response, but it does not wake the loop before a planned instant.

Cost: a worker polls for up to 200 µs before each deadline. Where its requests are less than
200 µs apart, from 5,000 req/s a worker, it polls all the time, and its CPU share reads near 1.
The polls take cores from a server that shares them. With four workers and the server on four
cores, none held, 8% to 19% of the tool's own sends left late at 1,000 req/s, against 61% to 91%
before, so a run pins the workers apart from the server with `--cpus`.
So a rule that reads a load tool's CPU time as its limit, as `bench/report_latency.py` does for
oha, reads paila's `limit` instead (decision 21).

## Decision 29

**A terminal gets the report in color, laid out for a person, and a live progress line.** The
owner chose it on 2026-12-02 from two mockups: the plain lines in color, and a layout in the
manner of Charm's command-line tools. The owner chose the layout.

1. **Where.** The text goes to stdout in the terminal's form when stdout is a terminal,
   `NO_COLOR` is unset or empty, and `TERM` is not `dumb`. `--color always` gives that form
   anywhere, and `--color never` nowhere. A pipe, a file and the JSON get the bytes they got
   before.
2. **The layout.** The name in a badge, with the build, the version spoken and the run's shape.
   Each end of a request in its color, and a count of none dim. The percentiles of the latency,
   the latency from the send and the lateness in one table, in a rounded box. The queue, the
   connections, the statuses in the color of their class, and the errors. A badge that names
   the limit, a bar for each of the verdict's two shares with a mark at its limit, and the tail.
   Last, the workers and the machine. Each number of the plain text is in it, and a test holds
   that.
3. **Progress.** With `--progress`, stderr a terminal in color and no `--no-tui`, one line
   redraws in place ten times a second. It holds a spinner, the plan's seconds with a bar, and
   the last second's rate, answers, and the decade under which 99% of its latencies fell. The
   line is erased when the run ends. Elsewhere `--progress` prints one line a second, as
   before. For that decade, a worker counts each latency in its decade, as it counts each
   lateness (decision 17).
4. **No dependency.** paila writes the escape codes itself, in xterm's 256 colors. The program
   asks at its start whether stdout and stderr are terminals, and reads `NO_COLOR` and `TERM`.
   The `report` module reads none of it: the program passes the form.

The alternatives refused:

- **The plain lines in color.** A terminal's text would equal a pipe's once the codes are taken
  out, but a reader finds the verdict and the tail no faster.
- **Charm's libraries.** They are Go, and paila adds no dependency. Their look is a few escape
  codes and a layout.
- **24-bit color.** It needs `COLORTERM`, and a second palette for the terminals without it.
  The 256 colors look alike on each terminal of the last decade.
- **The terminal's width.** The layout fits 100 columns, but for a line of many statuses,
  errors or connections. The live line fits 80, so it never wraps and redraws on one line.
- **A live line in a pipe, or with color off.** A log of redraws is noise, and a live line with
  no color needs a second writer for a terminal that asked for less.

Cost: a second writer of the text, which a test holds to its own bytes, and one more decade count
for each response.

Amended on 2026-12-02 by decision 30: `--progress live` is the live line, and `--progress lines`
takes the place of `--no-tui`.

## Decision 30

**paila's flags have names of their own.** The owner ruled on 2026-12-02 that paila need not keep
oha's flags, and chose this set from two. Before, `-q`, `-z`, `-p`, `-m`, `-T`, `-d` and `-D`
were oha's letters, and a person had to know oha to read a command line of paila's.

1. **A short letter says its word.** `-r` is the rate, `-d` the duration, `-c` the connections,
   `-s` the streams and `-t` the timeout. `-X` and `-H` are curl's, which a person who writes
   HTTP requests knows. Each other flag has a long name alone.
2. **The body is `--body` and `--body-file`**, the word that colibri's API uses, and the header
   is `--content-type`.
3. **One flag for each thing.** `--bursts <n>/<time>` takes the two numbers of one burst, as
   `100/250ms`, where `--burst-rate` and `--burst-delay` took one each. `--progress <live |
   lines>` takes the form of the progress, where `--no-tui` changed what `--progress` did.
4. **Names that say what happens.** `--pin-only` trusts the pinned keys alone, where
   `--insecure` said what it was not. `--urls`, `--workers` and `--format` drop the words that
   said nothing: `-from-file`, `-threads` and `output-`.

The JSON keeps oha's members (decision 15), so colibri's `bench/report_latency.py` reads it
unchanged. Its `arguments` member holds the command line as the person typed it.

The alternative refused:

- **Rename oha's words alone**, and keep the letters that people type today. A script of oha's
  then runs on paila with fewer edits. But `-q` and `-z` say nothing to a person who has not read
  oha's help, and `-d` meant the body, where curl's users read it too.

Cost: each script and document that names a flag changes with it. The step records of design §13
keep the names they ran with.

## Decision 31

**`--grpc` sends gRPC calls and counts each gRPC status.** The owner asked for it on 2026-12-02. A
load of connect-zig's ELIZA server over gRPC counted 1,500 failed calls as 1,500 responses of
200, since a gRPC server answers 200 and puts the call's status in `grpc-status`.

1. **The request.** `--grpc` makes each request a gRPC call (gRPC's "gRPC over HTTP2",
   "Requests"): a POST, over h2 unless `--http-version 3` names h3, with `content-type:
   application/grpc` unless `--content-type` names another gRPC type, as
   `application/grpc+proto`. The body of `--body` or `--body-file` is the message, which the
   tool frames as one Length-Prefixed-Message, uncompressed. With no body the call carries one
   empty message. The tool reads no schema: the person gives the message's bytes.
2. **The response.** The tool gives colibri's client room for each response's header section
   and trailer section, `grpc_section_bytes_max` bytes each, so the request carries `te:
   trailers`. A call's status is the `grpc-status` of its trailers, or of its head when the
   server answered with a head alone, a Trailers-Only response. A response with none, or with
   one that is no code of 0 to 16, counts as `none`.
3. **The output.** The JSON's `grpcStatusDistribution` holds each code's count, and `null` for a
   run with no `--grpc`. The text and the terminal have a `grpc` line under `status`. A call
   with a status other than 0 is still answered: the tool counts what the server said, as it
   counts a 503, and the verdict reads the same signals.
4. **Over h11 the tool refuses `--grpc`.** gRPC runs over HTTP/2 framing ("Outline"), and h3
   carries the same frames.

The alternatives refused:

- **gRPC detected from the content type**, with no flag. A person who loads a gRPC server
  would then frame the body by hand, and a typo in the type would count no status, silently.
- **A call with a status other than 0 counted as failed.** `failed` means no response arrived,
  and a gRPC error is the server's answer. The `grpc` line says how many there were.
- **Room for each response's sections in every run.** colibri ends an exchange whose section
  does not fit `too_large`, so a server with long headers would fail requests that a run
  without `--grpc` reads whole. The room is given under `--grpc` alone.
- **gRPC-Web and streaming calls.** gRPC-Web puts the status in the body, and a streaming call
  holds many messages. Each needs another reader, and no consumer has asked for them.

Cost: 8 KiB of mapped memory more for each slot, which a run without `--grpc` never writes, and
a look for `grpc-status` in each response's sections under `--grpc`.

## Decision 32

**A run in a terminal shows its progress unless asked not to.** The owner asked for it on
2026-12-02: a run with no `--progress` printed nothing until its report, so a run of a minute
looked frozen for a minute.

1. **The default follows stderr.** With no `--progress`, a run whose stderr is a terminal shows
   the live line of decision 29. Where that terminal takes no live line, under `NO_COLOR`, a
   `TERM` of `dumb` or `--color never`, it prints one line a second instead.
2. **A pipe or a file gets no progress by default.** A script that reads stderr, or that keeps
   it in a log, reads what it read before.
3. **`--progress none`** turns the progress off in a terminal. `--progress live` and `lines` keep
   what decision 30 gave them.
4. **The progress starts with the connections, and says when the plan has ended.** Each
   connection answers one request before the plan starts (decision 8), and a server that is
   slow to answer held the progress back. With 1,024 connections over TLS to a server that held
   128, nothing showed for 11 s. While the preambles run, the live line now shows the
   connections that are ready and those that failed, and `lines` prints one such line a second.
   After the plan, the live line keeps its bar full and says that the run waits for the last
   responses, where it counted seconds past the plan with a rate of 0.

The alternatives refused:

- **One line a second by default, everywhere.** A log or a script would gain lines it never
  asked for, and a terminal would scroll where one line can redraw in place.
- **A line at the start alone, such as "running for 30 s".** It says the run started, and not
  that requests are being answered, which is what a person waits to see.

Cost: none for the workers. They keep their counters whether or not a line is shown (design
§11.3), so check 5 holds: the main thread alone wakes ten times a second to redraw the line. A
worker stores two counts more, the preambles that ended with a response and with none.

## Decision 33

**The help is laid out for a terminal, and `paila` alone prints it.** The owner asked for it on
2026-12-02: `paila` with no argument printed one line of refusal, and `--help` printed a plain
list.

1. **No argument asks for the help.** `paila` alone prints the help to stdout and exits with 0,
   as `--help` does. A command line that names anything is read as before, and a wrong one
   still exits with 2.
2. **One help, two forms.** In a terminal that takes color, the help has the report's palette
   (decision 29): the name's badge, a badge for each section, each command painted word by word,
   each flag that a line names in the color of a flag, and each exit code in the color of what
   it says. A pipe, a file, `NO_COLOR` and `--color never` get the same lines as plain text.
3. **Sections a person reads in order.** A summary, the usage, five examples, the flags in the
   groups of a run (the plan, the connections, the requests, the trust, the workers and the
   output), the forms of a value, and the exit statuses.
4. **The help names each flag that the command line reads, and no other.** A test of the
   program's module reads each flag of the parser and each flag that the help names.

The alternatives refused:

- **An error for no argument, with exit status 2.** It tells a person what is missing, and not
  what the tool does or how to call it.
- **A help in color everywhere.** A pipe or a file would hold escape codes.

## Decision 34

**A run takes a ladder of rates on the connections that its preamble opened, and a bound stops
it.** colibri's `bench/run_latency.sh` measures each server's highest rate whose p99 stays under
10 ms. It runs one load tool for each rate, 2,000 to 320,000 req/s, so each rate opens its
connections again. connect-zig's load climbs its rates on 516 connections that stay open across
the climb, for the same reason (its decision 44). The owner asked for the ladder on 2026-12-03,
and ruled its four open parts the same day.

1. **`-r` takes a list of rates**, each higher than the one before: `-r 10k,20k,40k,80k`. Each
   rate is one step of `-d` seconds. A list of one rate is a run as before.
2. **Each step runs on the connections of the preamble.** The tool does not open them again,
   and does not run the preamble again. A connection that a server closes connects again, as
   decision 26 counts it.
3. **Each step's plan starts at its own instant**, as the first plan does (design §5). Request
   `i` of step `k` is planned at `start_k + i * 10^9 / rate_k`. No event of a run moves an
   instant.
4. **Between two steps the tool waits for each request in flight**, as at a plan's end (decision
   10), up to 5 s. The main thread then adds each worker's counts, judges the step, and starts
   the next step or stops.
5. **`--bound p99=10ms` judges each step**, and the ladder stops after the first step that does
   not hold. The percentile is `p50`, `p90`, `p99` or `p99.9`. With no `--bound` each step
   runs, and the output judges none.
6. **A step holds** when each of these is true. They are the rule `sustained` of colibri's
   `bench/report_latency.py`, but for the statuses:
   - Each planned request of the step got a response: none failed, was refused or got none.
   - Each response's status is under 400. colibri's report asks for 200 alone, which suits its
     routes and not each server. The owner ruled it.
   - The step reached 95% of its rate: its answered requests divided by its time.
   - The bound's percentile of the step's latency, counted from each planned instant, is at most
     the bound.
   - The verdict of design §9 does not name the tool.
7. **When the verdict names the tool, the ladder stops**, and the output says so. The highest
   step that held is then a floor, which colibri's report marks with ≥.
8. **oha's members describe the highest step that held**, or the first step when none held. So a
   reader of oha's members, as `bench/report_latency.py` is, reads a load the server held. The
   owner ruled it.
9. **`--warmup` runs once**, at the first rate, before the first step.
10. **A ladder holds 32 steps at most**, `ladder_steps_max`. colibri's ladder has 9 rates, and 24
    steps hold each power of two from 1 req/s to `rate_max`. The owner ruled it.

The alternatives refused:

- **One run for each rate, as before.** It needs no change to the tool. Each rate opens its
  connections again, runs a preamble, and over TLS runs each handshake again. So the load at
  each rate holds the cost of a new process and of new connections.
- **A search that halves the interval between the last rate held and the first rate refused.**
  It finds a rate to a set precision in fewer steps. A step after a refused one follows an
  overload, which a server may not leave at once, and the order of the steps depends on the
  answers. The list gives the precision that the caller asks for, in an order that the command
  line fixes.
- **A ramp, `--ramp-to`, read second by second.** It is one plan, and it exists (decision 25).
  The rate moves inside each second, so no second measures one rate. A row of `perSecond` holds
  a mean and a maximum, and no percentile.
- **A geometric ladder, as `-r 10k --step 2 --rate-max 320k`.** It is shorter to type. The list
  names each rate, and colibri's ladder is not geometric: 2,000, 5,000, 10,000, 20,000, 40,000,
  60,000, 80,000, 160,000 and 320,000.
- **Other forms of the bound**, as `--stop-past p99:10ms`, or `--bound 10ms` beside
  `--bound-percentile p99`. The owner ruled for one flag that holds both.

Cost: a named limit, `ladder_steps_max`, and the members of the output that design §11 names.
Each worker holds the rows of one step, and the main thread the rows of the whole ladder: 72
bytes a second. Between two steps each worker clears its five histograms, 680 KiB, while no
request is due. The main thread holds the sum of the highest step that held beside the sum of
the last step: five histograms more.

Amended on 2026-12-04. colibri's latency report gives, for each rate, figures that a step of 0.2.0
does not hold: the statuses other than 200 and the errors, paila's own send lateness, its verdict's
shares and its CPU time a request. It also counts the server's CPU time and UDP datagrams in each
load, which needs the load's start on a clock that another program reads. The owner ruled the same
day that each step carries them, so that colibri runs one ladder for each server and protocol:

11. **Each step carries the members of a run that describe one load**, with the name and the
    form of the run's member: `statusCodeDistribution`, `errorDistribution`,
    `sendLatenessNotQueuedPercentiles`, `limitSignals` and `workerCpu`. A worker's `share` is of
    the step's seconds.
12. **Each step names `started`**, the seconds since 1970 at its first measured instant. The main
    thread reads the system's clock and the clock of the workers' loops once, one after the
    other, when the ladder starts. It adds their difference to each step's first instant on the
    loop's clock. Rotor's loop reads `CLOCK_MONOTONIC` on Linux, which moves with no change of the
    system's clock, so the difference holds for the run.

The alternatives refused:

- **One JSON for each step, in a directory that a flag names.** The output of a run would be
  several files, and each would repeat the members of the run.
- **A line on stderr as each step starts.** A reader would join two outputs, and stderr holds the
  tool's warnings.
- **colibri cuts the run by the rows of `perSecond`.** A row holds no status, no error and no
  percentile, and no instant of the system's clock.
- **`started` on the loop's clock.** No other program knows where that clock starts.

Cost: each step's statuses, 4,800 bytes, its causes, and each worker's CPU time, mapped once for
`ladder_steps_max` steps. A page holds memory only once a step writes it (decision 14), so a
ladder of 9 steps writes about 45 KiB.

Amended on 2026-12-20. colibri's WebSocket latency chart draws, for each server, the count of
its responses by their time at one rate. Its HTTP latency chart drew each server's p99 at each
rate, because a step of 0.3.2 holds three percentiles, and the run's `histograms` describe one
step alone. The owner ruled the same day that each step carries its latency histogram, so that
colibri draws the HTTP chart in the same form:

13. **Each step carries `histograms`, with `latency` alone**, in the form of the run's member:
    each counter of the step's latency that has a value, as its upper bound in seconds and its
    count. The step reported holds the counters of the run's `histograms.latency`. `fromSend`
    and `sendLatenessNotQueued` stay the run's alone: a step's
    `sendLatenessNotQueuedPercentiles` holds what the verdict and a reader take from the
    tool's own times.

The alternatives refused:

- **A run of one rate for each rate.** Each run opens its connections again, and colibri's
  ladder exists so that each rate runs on the same connections (rule 1).
- **More percentiles in each step.** A reader draws a curve from them and no count, and a
  curve through nine points hides a second mode.
- **Bins of a chart's width, as 20 a decade.** The counters are the histogram's fixed ones, so
  the steps of two runs add up entry by entry (decision 23), and a reader sums them into bins
  of its own width.
- **Each of the run's three histograms in each step.** A report grows by the counters of each,
  and no reader asked for the other two.

Cost: the main thread maps one histogram for each step, 136 KiB, 4.3 MiB at `ladder_steps_max`,
and copies a step's latency into it once the step is judged. A page holds memory only once a
step writes it. The JSON of a ladder grows by each counter that holds a value: about 22 bytes a
counter.

## Decision 35

**Charts of the comparison, each named with paila's version and commit.** The owner asked on
2026-12-04 for charts of paila against the other load tools of `bench/compare/`, and for each
chart to name the version it measured, in the same form as colibri, stdx and connect-zig.

1. **Three charts for each runner**, drawn by `bench/compare/chart.py` from the records that
   `report.py` reads. `accuracy.svg` gives each tool's p99.9 error against the wire from its
   plan. `cpu.svg` gives each tool's CPU time a request as a multiple of paila's. `rate.svg`
   gives each tool's highest rate held.
2. **No chart gives a speed.** A runner is no named machine. So the CPU chart gives multiples of
   paila's time in the same run, the accuracy chart an error share, and each chart says to read
   the order of the tools.
3. **The first line under each title** is `paila <version>, commit <commit>`, as
   `paila v0.3.2, commit 8c167f9`. A run past a tag names the tag and the count of commits after
   it, as `v0.3.2+4`. `compare.sh` writes both to `source.txt` from `bench/compare/source.sh`,
   at the checkout it measures. A chart exits when `source.txt` names no version of that form.
4. **Where the charts go.** `compare.sh` draws them into `<out-dir>/charts`, so each job of
   `Compare` keeps them in its artifact. With the input `publish`, the job `charts` writes both
   runners' charts as the one commit of the branch `charts`. That job alone has `contents:
   write`. The README shows the arm64 charts from that branch and quotes no number.
5. **A check.** `python3 bench/compare/chart.py --test` draws each chart from synthetic records,
   holds the version line and its refusals, and runs `source.sh` on a scratch repository.
   `zig build test` runs it, and `zig build test-charts` runs it alone.

The alternatives refused:

- **The charts in the artifact alone.** A reader of the README would not see them.
- **Times in microseconds.** A document would then quote a runner's numbers as a speed.


Amended on 2026-12-04. Compare run 47449763088 showed paila, oha and h2load each at 100,000
req/s on the rate chart of the arm64 runner. Each held 100,000 req/s and not 200,000. At 200,000
the one server's core was full, and each tool reached 135,000 to 151,000 req/s. So the chart
showed the server's limit, at a step too coarse to order the tools. The owner asked for a higher
bar.

1. **Two servers in the ceiling runs.** `compare.sh` starts one `stall_server` on each core of
   `CEILING_SERVER_CORES`, all on one port. The default is cores 0 and 1, which hold about
   320,000 req/s. The ceiling runs have no capture, so core 1 is free. The accuracy runs keep
   one server on `SERVER_CORES`, core 0. A server is full when the servers' CPU time over the
   tool's wall time reaches 0.95 of their cores, and the rate chart's `*` reads that.
2. **Closer steps.** `CEILING_RATES` is `1000 10000 50000 100000 125000 150000 175000 200000
   250000 300000`. The steps are 25,000 req/s apart from 100,000 to 200,000.

The alternatives refused:

- **Closer steps alone.** One server fills its core near 160,000 req/s, so each tool past that
  rate would show the same server's limit.
- **The rate reached at the first step not held, in place of the highest rate held.** Where the
  server is full, that rate is the server's too.


Amended on 2026-12-05. Compare run 47458088023 ran the ladder above. On the x86-64 runner, paila
and wrk2 held 300,000 req/s, the ladder's top. The two servers were 1.79 to 1.85 of their 2 cores
busy there. So the ladder set the limit, and not the servers.

1. **A step at 350,000.** `CEILING_RATES` ends with 350,000 req/s. A tool that reaches it fills
   the two servers, and the rate chart marks that tool with `*`.
2. **The CPU chart's rates.** `cpu.svg` gives each rate one of 7 colors, and the ladder has 11
   rates. The chart shows the rates that are 1, 2 or 5 times a power of ten, 7 at most.
3. **The median of the highest rate held.** A round that held no rate counts as 0, and the median
   is the low median, so it is a rate that a round held. In the same run, wrk2 on arm64 held
   100,000, 300,000 and no rate. The median of the two rounds with a rate gave 200,000.


Amended on 2026-12-05, after Compare run 47534986601. Its arm64 job ran on a Neoverse V3. There
paila held 350,000 req/s, the ladder's top, in each round. The two servers were 1.79 to 1.81 of
their 2 cores busy, so they were not full. `CEILING_RATES` now ends with 400,000 req/s. A round
stops at a tool's first rate not held, so the step adds time only where a tool holds 350,000.


Amended on 2026-12-05, after Compare run 47541681150. paila and wrk2 held the same rate on each
runner: 250,000 req/s on the Neoverse N2, and 300,000 req/s on the x86-64 runner. The steps past
200,000 were 50,000 req/s apart, and the servers were not full at the first rate not held. So the
step was too coarse to order the two tools. `CEILING_RATES` gains 275,000 and 325,000 req/s, and
the steps are 25,000 req/s apart from 250,000 to 350,000.


Amended on 2026-12-05, on the owner's question. `cpu.svg` drew a row for paila, with each bar at
1.00×, and a reader took it for a CPU load of 100%. The chart now draws no row for paila. The
dashed line at 1× stands for paila, and the lines under the title say so.


Amended on 2026-12-05, after a review of the three charts. The owner asked for a fix of each
finding. Each figure below is from Compare run 47541681150, on the Neoverse N2.

1. **The accuracy chart gives a ratio, with a stall alone.** It gave the distance of a tool's
   p99.9 from the wire's, as a share of the wire's. That share ends at 100% for a tool that
   reports too little, so 1/10 and 1/1,000 of the wire's read alike. With no stall each wait is
   under a millisecond, and those runs had the longest bars. The chart now gives the reported p99
   and p99.9, each divided by the wire's from the tool's plan, on a logarithmic axis.
2. **Two percentiles, not one.** A stall holds one request on each of the 32 connections. That is
   0.32% of the requests at 10,000 req/s, so the p99.9 holds the stall and the p99 does not.
   h2load's p99 was 376 µs where paila's was 41 ms, and the p99.9 alone showed an error of 15%.
3. **A mark for a short plan.** `†` marks a run in which the tool sent under 99% of its plan, as
   k6 does when each of its users is busy. The wire's latency from the plan then reads too high.
4. **The CPU chart gives cores busy.** paila's workers poll, so paila keeps its 2 cores busy from
   10,000 req/s, and its CPU time a request was 2 cores over the rate. Each bar then gave another
   tool's share of its cores, under another name. A tool that did not hold a rate read past 1×,
   since it completed fewer requests. The chart now gives each tool's cores busy, paila's too,
   and names a rate not held. This replaces the two amendments above on `cpu.svg`'s rows.
5. **The rate chart gives the rounds and a share.** A bar is the median round, a dot marks each
   round, and `≥` marks the ladder's top. A light part runs to the rate reached at the first rate
   not held: oha held 150,000 req/s and reached 172,862 at 175,000. Each rate reads as a share of
   wrk's rate with a closed loop in the same run. The arm64 runner was a Neoverse N2 in one run
   and a V3 in the next, and paila held 250,000 and 350,000 req/s.
6. **One hue for the rates.** A rate has an order, so the series take one blue from light to
   dark. No ramp of 6 steps passed the checks of a palette validator on the light surface, so a
   chart has 5 series at most, in place of 7.
7. **The run's conditions.** Each chart names the run's seconds, its connections and the tool's
   cores, and `machine.txt` names the CPUs that share a core.

The runs stay at 10 s. wrk2 calibrates 10 s after its start and then empties its latency
histogram (`CALIBRATE_DELAY_MS` in its `wrk.h`). So a longer run would keep only a part of wrk2's
latencies, and the wire's capture would not match them.

Amended on 2026-12-05, after a second review of the charts, as a performance engineer. The owner
asked for a fix of its first three findings. Each figure below is from Compare run 47541681150.

1. **The ceiling gives a tool one core and the servers three.** With two servers and a tool on two
   cores, the servers used 1.81 to 1.87 of their 2 cores at paila's first rate not held, on both
   runners. At wrk2's on the Neoverse N2 they used 1.83 to 1.93. An open loop does not complete
   99% against servers that busy, so the ladder found the servers' limit, under the 95% that marks
   a full server. `CEILING_SERVER_CORES` is now `0,1,2`, and the new `CEILING_TOOL_CORES` is `3`.
   The accuracy runs keep their cores. The rate chart's title names the tool's cores. wrk's closed
   loop has the same core, so a share is now of what a tool with no plan reaches there. The chart
   says so, or that wrk filled the servers.
2. **Steps under 100,000 req/s.** The ladder had no step between 10,000 and 50,000. k6 reached
   about 40,000 req/s on the x86-64 runner and vegeta about 41,000 on the N2, and the chart gave
   each 10,000. The ladder gains 20,000, 30,000, 40,000 and 75,000. `cpu.svg` now draws the rates
   that are 1 or 5 times a power of ten, so that the new steps do not take its 5 series.
3. **A chart of late sends.** `late.svg` gives, with no stall, the p99 of the time from a request's
   planned instant to its first byte on the wire, and the worst send. At 50,000 req/s on the N2,
   paila's p99 was 6.3 µs, oha's 1.7 ms, h2load's 9.8 ms and vegeta's 2.3 s. Point 1 of the
   amendment above took these runs out of `accuracy.svg`, since a ratio of two times under a
   millisecond is noise. As a time, they measure a load tool most directly. Point 2 of this
   decision keeps a speed out of each chart, since a runner is no named machine. This chart gives
   a time: its tools differ by a factor of 100 and more, which no runner's speed changes. Its axis
   is logarithmic and has no zero, so a value is a dot on a thin line, not a bar.
4. **A shared core.** Where a core has two threads, a tool's CPU can share a core with a server's.
   A chart now says so, from the threads of each core in `machine.txt`.

Three findings stay open. `cpu.svg` gives cores busy, which for paila shows its poll and not a
cost. A rate is held on completions alone, so a tool that sends late in bursts holds it. A run
records no steal time of its virtual machine.

Amended on 2026-12-05, after Compare run 47553757233, the first with a tool on one core. On the
Neoverse N2, paila held 125,000 req/s in two rounds and 100,000 in one. wrk reached 132,504 req/s
with a closed loop on the same core. The servers used 1.15 to 1.22 of their 3 cores at paila's
first rate not held, so that limit was paila's own. The run showed three faults:

1. **k6 fell between two steps again.** On one core it held 1,000 req/s and reached about 9,500
   at 10,000. The ladder gains 2,000 and 5,000.
2. **A long line ran past the chart's edge.** The x86-64 runner was an `AMD EPYC 9V74 80-Core
   Processor`. A runner's line over 132 characters now ends after its rounds, and how to read the
   chart takes the next line.
3. **A dot past a bar's end read as a mark of the label.** One round of paila held 100,000 req/s
   on the x86-64 runner, where its median round held 75,000. Such a dot now stays on a thin line
   from the bar's end.

That x86-64 runner had two threads a core, and the tool shared a core with a server. paila,
wrk2, h2load and oha each held 75,000 req/s there, and none held 100,000, which was wrk's own
rate. The light parts tell them apart: wrk2 reached 96,000 req/s, paila 93,000, h2load 83,000 and
oha 79,000.

Amended on 2026-12-05, on the owner's decision after that run. The steps from 50,000 to 150,000
req/s are now 10,000 apart, in place of 25,000. On one core a step of 25,000 is a fifth to a third
of a tool's limit: paila and wrk2 each held 125,000 req/s on the N2, and four tools held 75,000 on
the x86-64 runner. The steps at 75,000 and 125,000 leave the ladder. A run takes about 15 minutes
more.

Amended on 2026-12-05, on the owner's decision to work on two of the three open findings.

1. **Each run records its steal time.** `compare.sh` reads the steal time of `/proc/stat` around
   each run, and `machine.txt` names what runs the machine. A probe, Compare run 47569017922, made
   11 runs on each runner. The arm64 runner was a Neoverse V3 under `microsoft`, and the x86-64
   runner a Xeon 6975P-C under `amazon`. The kernel counted no steal time in any run. That count
   does not show that the hypervisor kept no time: a hypervisor that reports none reads the same.
   The record stays, and the report gives the sum of the runs and the run with the most.
2. **Each server keeps its arrivals.** `stall_server --arrivals <file>` keeps the instant and the
   connection of each request when its route starts, and writes them at SIGTERM. `arrivals.py`
   gives each request's lateness from them, with the capture's definitions. The ceiling runs have
   no capture, since tcpdump takes a core and loses packets at these rates. A server's instant is
   later than the send by the server's own wait. So the report holds this lateness to the wire's
   in the accuracy runs with no stall.

The rule of a rate held does not change yet. The report gives the highest rate that each tool held
with a p99 late of 1 ms, 10 ms and 100 ms at most, and the owner rules the limit from a run's
numbers. The third finding stays as it is. The text of `cpu.svg` says that paila polls, and a cost
for each request on one core is the inverse of the rate chart.

Amended on 2026-12-05, on the owner's ruling after Compare run 47572465154. A ceiling run now
holds its rate on two conditions. It completes 99% of what it offers, as before. Also, the p99 of
its requests reaches the servers 20 ms late at most, by the tool's own kind of plan. A ceiling run
with no count of its lateness does not hold its rate, and the ladder stops there as at each rate
not held.

That run showed what the count of completions hides. On the Xeon 6975P-C, oha completed 130,000
req/s with a p99 of 49.5 ms late. Its p99 was 5 to 7 ms late at 100,000 req/s, and 28 to 30 ms
at 110,000. On the Neoverse N2, wrk2 completed 130,000 req/s with a p99 of 57 ms late, and k6
completed 5,000 with 41 ms. paila's p99 was 0.5 ms late at most on the Xeon, and on the N2 up to
110,000 req/s. At 120,000 on the N2, its last rate held, it was 1 to 12 ms.

The limit is twice the coarsest timer of the six tools:

- **10 ms**, colibri's bar for a p99, gives h2load 2,000 req/s on both runners. h2load's p99 is
  9.1 to 10.6 ms late at each rate from 5,000 req/s, which reads as a send in ticks of 10 ms. That
  limit refuses a timer, and not a tool that falls behind.
- **1 ms** holds no tool but paila. The p99 of each other tool is 1 to 2 ms late at 1,000 req/s.
- **50 ms** leaves oha's 130,000 req/s on the limit itself, at 48.7 to 51.1 ms in the three
  rounds. 100 ms changes no rate.
- **No limit, and the lateness in the chart's label.** The chart's order then ranks a tool by a
  rate that it did not keep.

With 20 ms, oha's rate on the Xeon falls from 130,000 to 100,000 req/s. On the N2, wrk2's falls
from 130,000 to 120,000, and k6's from 5,000 to 2,000. paila, h2load and vegeta keep their rates
on both runners. The rate chart marks with `‡` a tool whose first rate not held was complete and
late, and the report's notes give that p99. The report still gives each tool's rate with a limit
of 1 ms and of 10 ms.

That run counted 0.07 s of steal time on the Xeon, in 7 of its 371 runs, and none on the N2. So
the `amazon` hypervisor reports its steal time, and it kept almost none.

The run also gave a first fact on wrk2's uneven rounds. One round of wrk2 stopped at 150,000 req/s
on the Xeon, and one at 80,000 on the N2, where its other rounds held more. In each, wrk2
completed 90.0% of its plan, and each connection was on time by its own plan. So wrk2 sent for 9 s
of its 10 s. The cause is not known.

Amended on 2026-12-05, on the owner's decision after Compare run 47581092979, the first with the
limit of 20 ms. Its runners were an AMD EPYC 9V74 and a Neoverse V3. The limit set the rate of
h2load and of oha on both: on the V3, h2load completed 140,000 req/s in one round with a p99 of
27.9 ms late. paila held 90,000 req/s on the EPYC and 150,000 on the V3, the most of the six tools
on each.

A fault of wrk2 set wrk2's rate. On the V3 it held 150,000 req/s in one round, and 70,000 and
80,000 in the two others. Each lower round ended at a run that completed 90.0% of its plan, with a
p99 of 1.4 to 1.9 ms late and half of its core idle. In that run and the one before, 5 of 249 wrk2
runs did so, each in the ceiling, and they ended 5 of wrk2's 12 rounds.

wrk2's source at the commit that the workflow builds gives the cause:

- `src/ae.c`, lines 348 to 356. When the nearest timer's millisecond is before the present one,
  the loop waits for the rest of a second, and not for no time.
- `src/wrk.c`, line 280. The first connection's timer is due 0 ms after the loop makes it.
- `src/wrk.c`, lines 125 and 339. The stop instant is set before the loop starts, and each
  connection's plan starts at its connect.

So when a millisecond ends between the timer and the loop's first pass, no connection starts for
about 1 s. Each connection then keeps its plan for the 9 s that stay.

Such a run is on time and not complete: the tool sent for a part of its seconds, and did not fall
behind. `compare.sh` now keeps it as the measure `short`, which no ladder reads, and runs its rate
once more. The second run stands, short or not. The rule names no tool. The report names each such
run, and the rate chart names its tool. A tool that falls behind is late, so it has no second run.

Rejected:

- **The record alone.** The published chart then put wrk2 under oha on the V3, for a reason that
  is not wrk2's rate.
- **Completions over the time from the first arrival to the last.** That rule needs one more
  limit, the least share of a run that a tool must send for.

Amended on 2026-12-06, on the owner's decision after Compare run 47588278068. On the Neoverse N2,
h2load's p99 was 24.1 ms late at 1,000 req/s in round 3, and 20.0 ms at 2,000 in round 2. In round
1 it held each rate to 90,000 req/s, with a p99 of 10.3 ms there. The ladder stopped each round at
its first late rate, so the published chart gave h2load 1,000 req/s, the median of 90,000, 1,000
and none.

In the three runs since the arrivals came, h2load ran 1,000 and 2,000 req/s 36 times in the
ceiling. Its p99 was 1 to 3 ms in 33 of them, and 4.9 to 24.1 ms in three, each in those two rounds
on the N2. No other tool was late at those rates in those rounds. A local run in a container gave
h2load a p99 of 11 to 14 ms at 1,000 req/s. There each of its sends came 22 to 49 ms after the one
before, in place of 32 ms: its rate timer was that uneven. So a tool's lateness need not rise with
its rate.

A round now stops at the first rate that a tool does not complete. A run that is complete and
late does not end the ladder. A tool's rate held in a round is the highest rate that was complete
and on time, and the first rate not held is the first above it. The columns of 1 ms and 10 ms take
the same rule. The report lists each late run below a rate that the same round held.

oha and wrk2 run 1 to 3 more rates a round, past their first late rate. That adds about 15 minutes
to each runner's job.

Rejected:

- **A late run runs once more.** A second late run at a low rate still ends the round.
- **The rule as it was.** The chart then gave a tool's rate from its timer at a low rate, and not
  from its limit.

## Decision 36

**A response's end is read after the tick that returned it.** The owner ruled on 2026-12-20 that
the proposal stands.
Decision 5 named a bias as the first reason to argue its clock again, and design §15 left the bias
of a tick's reading to check 3. paila 0.4.0 shows one without check 3.

A ladder of 2,000, 8,000, 32,000 and 64,000 req/s over h2, on 32 connections of 16 streams,
against colibri's test server, got 200 for each request. Its steps held 0, 7, 47 and 295
latencies under 10 µs, and the least was 2 µs. A TCP round trip of 64 bytes on the loopback took
4.2 µs at least, with each end polling its socket and no HTTP. So those latencies are not the
server's. Each number of this entry is from a container: 4 cores of an Intel Xeon at 2.3 GHz,
Linux 6.18.44, with paila in ReleaseSafe.

The cause. After a tick that did not wait, `now_ns` is the reading at the tick's start (decision
5). The tick's one system call hands the kernel the sends. On io_uring with `DEFER_TASKRUN`, the
same call also runs the receives that completed, and the tick returns them. So a response that
this call returns reads an instant before its last bytes came. When its request left in the same
call, it reads the instant its request left. A worker polls near each planned instant (decision
28), so from 32,000 req/s nearly every response comes back in a tick that did not wait.

A worker built to read the clock again after each tick kept both readings of each response, on
the same ladder:

| Step | Under 10 µs, at the tick's start | Under 10 µs, after the tick | Least, at the start | Least, after |
| ---: | ---: | ---: | ---: | ---: |
| 2,000 req/s | 1 | 0 | 5 µs | 35 µs |
| 8,000 req/s | 2 | 0 | 3 µs | 26 µs |
| 32,000 req/s | 45 | 0 | 1 µs | 10 µs |
| 64,000 req/s | 227 | 18 | 1 µs | 9 µs |

At the filter's load, 100,000 req/s over h2 on 32 connections of 16 streams, four runs of that
worker gave a latency p50 of 22 µs at the tick's start and 26 to 30 µs after the tick. One worker
of one run gave 19 and 21 µs. Each p99 rose by 16 to 80 µs. Four runs of 0.4.0 at that load each
held 160 to 1,209 responses under 1 µs from their send.

The proposal: the worker reads the clock again after a tick that returned events, and that
reading is the end of each response that the cycle completes. The send instant stays the reading
at the tick's start. A send stamped with the later reading reads 0 from a response that the same
call returned. The second reading reads the clock of Rotor's loop, `CLOCK_MONOTONIC` on Linux and
`CLOCK_MONOTONIC_RAW` on macOS, as `system_clock.zig` does. Its file, `src/worker/loop_clock.zig`,
joins the files that the determinism rule lets read a clock. The rule also names the calls
`clock_gettime` and `clock_gettime_nsec_np`: before, a read through libc passed it in any file.

The alternatives:

- **The clock after every tick.** At 100,000 req/s a worker makes 81 to 109 ticks for each
  response, and 1.6 to 1.8 of them return events. A worker that polls spends that time anyway, so the CPU time a
  request does not move. Each poll that finds nothing takes one read longer. It differs from the
  proposal only for a response that a tick with no events completes.
- **Rotor reads the clock again after a call that returned completions and did not wait.** Time
  stays the loop's clock, as the request asks. `now_ns` must keep the reading at the tick's start:
  paila stamps its sends with it, and Rotor's decision 14, rule 6, starts each timer from it. So
  Rotor gives the second reading a name of its own, in its io_uring, epoll and kqueue loops. It
  costs the proposal's read in each tick of each Rotor program that returned events without a
  wait. It reaches paila in a release of colibri, which pins Rotor's commit.
- **The reading at the tick's start, as now.** The p50 at 100,000 req/s reads 4 to 8 µs low, and
  the least latency reads under a round trip. The floor check of `tools/run_check_floor.sh` fails.

Cost: one read takes 22 ns through libc, in 5 rounds of 10 million reads. The proposal adds 1.6 to
1.8 reads a response at 100,000 req/s, about 38 ns of the 19,900 ns that a response costs there. The
filter does not see it. In turns, six rounds of each build gave 19,895 ns a request for 0.4.0,
19,901 ns for the proposal, and 19,908 ns for the clock after every tick. Three rounds at 20,000
req/s gave 99,496, 99,593 and 99,507 ns. Two runs of one build differ by 2% to 4%. The send
lateness p50 was the same in each run of the three builds: 2.0 µs at 100,000 req/s and 3.0 µs at
20,000.
