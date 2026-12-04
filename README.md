# paila

[![CI](https://github.com/c4milo/paila/actions/workflows/ci.yml/badge.svg)](https://github.com/c4milo/paila/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)
[![Zig 0.16](https://img.shields.io/badge/zig-0.16.0-f7a41d.svg)](https://ziglang.org/download/)

**paila is an HTTP load generator that reports the latency your users would see.** Many load tools
time a request from the moment they send it. When the server stalls, they send less, and the stall
disappears from their numbers. paila times each request from the moment it was due, so every wait
counts. Its report also tells you whether the server or paila itself limited the run.

![One run against a server that stops for 50 ms each second: the p99 is 41.0 ms from the plan and 628 µs from the send](docs/media/stall.gif)

*One run against a server that stops for 50 ms each second. Timed from when each request was due,
the p99 latency is 41.0 ms. Timed from when each request was sent, as many tools time it, the p99
is 628 µs, as if the server never stopped.*

The 41.0 ms is the number to expect. 5% of the requests come due inside the stall, and each waits
for the stall's end. The 1% that wait longest come due in its first 10 ms, so they wait 40 ms or
more.

- **Latency with every wait in it.** paila plans every request before the run starts. A request
  that waits for a busy connection still counts its whole wait. Connection setup is not in it:
  each connection opens before the plan starts.
- **A verdict on each run.** The report says whether the server or paila was the limit, and the
  numbers behind that answer.
- **HTTP/1.1, HTTP/2, HTTP/3 and gRPC**, in cleartext and over TLS 1.3. paila calls the three
  versions h11, h2 and h3.
- **Four load shapes:** a steady rate, bursts, a ramp, or random arrivals.
- **A report for people and one for scripts.** A colored report in a terminal, and JSON that keeps
  the field names of [oha](https://github.com/hatoo/oha).

paila is written in Zig 0.16, on the HTTP client of [colibri](https://github.com/c4milo/colibri)
and the event loop of [Rotor](https://github.com/c4milo/rotor). It is the instrument of colibri's
latency benchmark. [Watch the whole walkthrough](docs/media/walkthrough.mp4) (3 min 19 s, MP4).

## Contents

- [When to use paila](#when-to-use-paila)
- [Install](#install)
- [Quick start](#quick-start)
- [How paila measures](#how-paila-measures)
- [Usage](#usage)
- [The report](#the-report)
- [Flags](#flags)
- [Limits](#limits)
- [Comparing load tools](#comparing-load-tools)
- [Design documents](#design-documents)
- [Development](#development)
- [License](#license)

## When to use paila

Use paila to answer: *at this request rate, what latency does my server give, and can I trust the
number?*

- It measures latency at a rate that you choose, with the queueing that a stall causes.
- It tells you when the result measured paila and not your server, so you can move paila to other
  cores or lower the rate.
- It finds the rate where latency turns, in one run, with a ramp.
- It finds the highest rate whose p99 stays under a bound, in one run, with a ladder of rates on
  the same connections.

Use another tool when:

- You want the most requests a second that a server can answer, and the latency does not matter. A
  closed-loop tool such as [wrk](https://github.com/wg/wrk) sends as fast as the server answers.
- You need scripted scenarios, several hosts in one run, or streaming gRPC calls. paila sends the
  same request, to one host, at planned instants.
- Your responses are longer than 16 KiB. paila ends a longer response as failed (see
  [Limits](#limits)).
- Your server's name resolves to several addresses. paila resolves the name once, at the start,
  and every connection goes to the first address.
- You can spare no core for the load. Each worker polls for 200 µs before each send, so from 5,000
  requests a second its core reads busy all the time (see [Workers](#workers)).

Other tools plan their requests at a rate too. They differ in the instant that a latency counts
from. In [bench/compare/](bench/compare), k6 and h2load count it from the send, vegeta from the
instant a worker takes the request, and wrk2 from a plan of each connection. oha with
`--latency-correction` counts it from one plan, as paila does. Beside the latency, paila gives a
verdict on which side was the limit, which keeps its own lateness apart from the server's waits,
and a ladder of rates on kept connections.

## Install

paila builds with [Zig 0.16.0](https://ziglang.org/download/) and runs on Linux. It uses io_uring,
or epoll where the kernel refuses io_uring. Rotor, its event loop, also runs on macOS, but no test
of paila runs there.

```sh
git clone https://github.com/c4milo/paila
cd paila
zig build -Drelease
```

The program is `zig-out/bin/paila`. The examples below call it `paila`, as if `zig-out/bin` were on
your `PATH`. The first build fetches the packages that `build.zig.zon` names: colibri, stdx, Rotor,
cocuyo and pepegrillo, and chapulin through stdx. `-Drelease` builds ReleaseSafe, with every
assertion on. A build without it is about 20 times slower, and paila warns you before each run.

## Quick start

The repository holds `stall_server`, a test server that answers `GET /ok` and can stop for a time
each period. Start it on port 8090, with a stall of 50 ms each 1,000 ms:

```sh
zig build stall-server -Drelease
zig-out/bin/stall_server --port 8090 50 1000 &
```

Then send 2,000 requests a second for 5 seconds, on 2 connections:

```sh
paila -r 2000 -d 5s -c 2 http://127.0.0.1:8090/ok
```

![A first run, with the live progress line and the report in color](docs/media/first-run.gif)

Read the `latency` and `from send` rows: the first holds the stall, and the second does not.
[The report](#the-report) explains each line.

## How paila measures

### Open loop and closed loop

A load tool runs a **closed loop** when each connection waits for a response before it sends the
next request. The server then sets the pace of the tool. When the server stops for 50 ms, the tool
stops too, and it never sends the requests that it would have sent in those 50 ms. No measurement
holds that wait. The result is called **coordinated omission**: the numbers look best exactly when
the server is worst.

paila runs an **open loop**. It computes the instant of every request before the run starts, and
no response changes that schedule. When the server stops, requests keep coming due. They wait for
a free connection, and each one's latency counts from the instant it was due, wait included.

### The plan

The schedule of a run is its **plan**. By default request `i` is due at `start + i / rate`. The
other [load shapes](#load-shapes) plan bursts, a ramp or random instants. paila computes each
instant from the command line and the start alone, so no event of the run can move it.

![The plan of a run, and a server that stalls](docs/media/plan.gif)

### Latency, lateness and the queue

```text
time  ------------------------------------------------------------------->

plan        o     o     o     o     o     o     o     o     o     o
server            |<------ stalls for 50 ms ------>|
                        o request due here
                        |<------ waits ------------->o sent
                                                     |<-- from send -->|  answered
                        |<---------------- latency ------------------->|
```

- **Latency**: from the instant the request was due to the end of its response. This is the
  number paila reports first.
- **From send**: from the instant the request was sent to the end of its response. A closed-loop
  tool reports this number.
- **Send lateness**: from the instant the request was due to the instant it was sent.
- **The window**: the requests that one connection may have in flight at once, set by `-s`. Over
  HTTP/2 and HTTP/3 they are streams. Over HTTP/1.1 they are a pipeline.
- **The queue**: a request that comes due while its connections have no free stream waits in a
  queue, oldest first. The queue holds 262,144 requests at most.

### Sizing the window

paila models a client with a fixed pool: `-c` connections, `-s` requests in flight on each, and the
queue behind them. A service that calls another through a pool of connections works this way.
paila opens no connection during the plan to make room for more requests.

By Little's law, the requests in flight equal the rate times the latency. So give the window at
least the rate times the latency that you expect, with room to spare:

- 40,000 requests a second at 2 ms need 80 requests in flight: `-c 8 -s 16` over h2, or `-c 80`
  over h11.
- 2,000 requests a second at 100 µs need 0.2 requests in flight. The quick start's 2 connections
  are enough until the server stalls.

When the window is too small, requests wait for a stream, `waited` rises, and the verdict names the
server. The verdict is right about the pool that you gave: at that rate, the server's latency
needs more requests in flight than the pool holds. To measure the server and not the pool, make
the window larger, and read the `queue` line.

Over h11, `-s` above 1 sends the requests of a connection as a pipeline. Few clients do that, and
some servers answer a pipeline slowly or close the connection. Keep `-s 1` over h11 unless the
server is built for pipelines.

### Percentiles

Each worker counts each time in its own histograms. paila adds the workers' histograms before it
reads a percentile, so a percentile covers every request of the run.

- A histogram has counters 1 µs wide up to 2,047 µs. Above that, a counter is at most 1/1,024 of
  its value wide: three significant digits.
- It counts times up to 60 s. A longer time counts as 60 s.
- A percentile is the upper edge of its counter, and never more than the greatest time. So the
  JSON's `0.000102999` reads as 103 µs.

### How each request ends

Each planned request ends in exactly one of four ways, and the report counts each:

| End | Meaning |
| --- | --- |
| answered | A response arrived whole. Its HTTP status counts in `status`. |
| failed | The exchange ended with no response, for example a reset or a timeout of `-t`. |
| refused | The queue was full when the request came due. |
| unanswered | No response came within 5 s after the last planned instant. |

The four counts always add up to the planned requests. If they do not, paila stops with an error
and writes no report.

### Which side was the limit

A load test measures the slower of two sides: the server, or the load tool. paila reads two shares
and names the side in its `limit` line:

- **late**: of the requests that found a free stream when they came due, the share that paila sent
  100 µs late or more. That delay is paila's own, and the report calls it the tool's own
  lateness. The `lateness` line covers every request, and so holds the queue's waits too.
- **waited**: of the planned requests, the share that found no free stream or no open connection
  when they came due. They waited for the server.

| late reaches 10% | waited reaches 10% | `limit` says |
| --- | --- | --- |
| yes | any | the tool was the limit |
| no | yes | the server was the limit |
| no | no | none: neither share reached its limit |

A share under 10% names no side, and the report still prints it. When paila was not the limit but
its own send lateness reaches 100 µs at p99.9, a `tail` line warns that the latency past p99 holds
some of paila's own delay.

![The verdict of three runs: none, the server and the tool](docs/media/limit.gif)

### Before and after the plan

- **The preamble.** Before the plan starts, each connection sends one request and waits for its
  answer. Every connection is then open, and every TLS handshake done, when the measured requests
  start. The preamble counts in no number.
- **The warm-up.** `--warmup <time>` runs the plan for that time first. Its requests count in their
  own rows of the JSON, and in no percentile.
- **The drain.** After the last planned instant, paila waits up to 5 s for the requests in flight
  and in the queue. It does not cut them off at the deadline.

### Workers

paila runs one worker on each core it may use, and never more workers than connections. A worker
owns its event loop, its connections, its queue and its histograms. Workers share nothing.

- `--cpus 2,3` holds each worker to one core. Keep the server on other cores, so that neither
  side takes time from the other.
- A thread that sleeps until an instant can wake late: on a virtual machine, a sleep of 2.5 ms woke
  121 µs late at the median. So each worker wakes 200 µs before each planned instant, and polls
  until it. Sends leave on time, at a cost in CPU. From 5,000 requests a second on one worker, the
  worker polls all the time, and its CPU share reads near 1.
- That CPU share is mostly a wait, so it does not tell how much more paila can send. paila's own
  send lateness tells it, and the verdict reads it. On a virtual machine of 4 cores, over h2 on 32
  connections of 16 streams, two workers sent up to 910,000 requests a second. Their own send
  lateness was 23 µs at p50 at 100,000 requests a second, and 102 µs at 200,000
  ([docs/performance.md](docs/performance.md#the-tools-ceiling)).
- `--busy-poll` makes each worker poll all the time, at any rate.

## Usage

```text
paila -r <rate> -d <time> -c <connections> [flags] <url>
paila -r <rate> -d <time> -c <connections> [flags] --urls <file>
paila --bursts <n>/<time> -d <time> -c <connections> [flags] <url>
paila -r <rate>,<rate>,... -d <time> -c <connections> --bound <percentile>=<time> [flags] <url>
```

A rate is a number of requests a second, with `k` or `M` for thousands or millions: `40000`,
`40k`, `1.5M`. A time is a number and a unit: `us`, `ms`, `s`, `m` or `h`. `-d` and `--warmup` take
whole seconds, and a bare number means seconds: paila refuses `-d 500ms`.

The examples load a server on `127.0.0.1:8080` in cleartext, and on `localhost:8443` over TLS. To
run them as they are written, start the test server on both ports, on core 1, and trust its test
identity in this shell:

```sh
taskset -c 1 zig-out/bin/stall_server --port 8080 &
taskset -c 1 zig-out/bin/stall_server --tls --port 8443 &
export SSL_CERT_FILE=$PWD/tools/testdata/tls/identity.bundle.pem
```

The second server serves HTTP/1.1 and HTTP/2 over TLS, and HTTP/3 on the same UDP port, under a
test identity for `localhost` and 127.0.0.1. Its private key is public, so run
`unset SSL_CERT_FILE` when you are done. [Protocols and trust](#protocols-and-trust) says what
`SSL_CERT_FILE` does.

paila runs a worker on each core it may use, and from 5,000 requests a second a worker polls all
the time (see [Workers](#workers)). On one machine, keep paila off the server's core, or the
report measures paila's load on the server too. On 4 cores or more, add `--cpus 2,3` to each
command, as the first one below does.

### Rate, time and connections

```sh
# 40,000 requests a second for 30 s, on 32 connections, from workers on cores 2 and 3.
paila -r 40k -d 30s -c 32 --cpus 2,3 http://127.0.0.1:8080/

# The same over HTTP/2, with 16 streams on each connection: 512 requests in flight at most.
paila -r 40k -d 30s -c 32 -s 16 --http-version 2 http://127.0.0.1:8080/

# A warm-up of 10 s first, and a timeout of 500 ms from each send.
paila -r 40k -d 30s -c 32 --warmup 10s -t 500ms http://127.0.0.1:8080/
```

### Load shapes

By default the requests are evenly spaced. Three other shapes change when they come due. paila
calls each shape a *pattern*, and the JSON names it in `paila.pattern`.

```sh
# Bursts: 100 requests at one instant, each 250 ms: 400 requests a second on average.
paila --bursts 100/250ms -d 30s -c 16 http://127.0.0.1:8080/

# A ramp: the rate grows in a line from 1,000 to 20,000 requests a second over the run.
paila -r 1k --ramp-to 20k -d 60s -c 32 http://127.0.0.1:8080/

# Random arrivals, a Poisson process: the same seed plans the same instants.
paila -r 5k --arrivals random --seed 7 -d 30s -c 16 http://127.0.0.1:8080/
```

A ramp shows, in one run, about where the latency turns. Each row of `perSecond` in its JSON holds
one second: its requests, and its mean and greatest latency, but no percentile. For a percentile
at each rate, run a [ladder](#a-ladder-of-rates).

### A ladder of rates

A list of rising rates is a ladder. Each rate is a step of `-d`, on the connections that the
preamble opened, after the responses of the step before it. `--bound` judges each step, and the
ladder stops after the first step that does not hold. A step holds when:

- each request got a response with a status under 400;
- it reached 95% of its rate;
- the bound's percentile, `p50`, `p90`, `p99` or `p99.9`, is at most the bound's time;
- the verdict does not name paila as the limit.

```sh
# The highest of five rates whose p99 stays under 10 ms: 10 s each, on the same 32 connections.
paila -r 2k,5k,10k,20k,40k -d 10s -c 32 --bound p99=10ms http://127.0.0.1:8080/
```

The report adds a row for each step, and a line that names the highest rate held. Its other
numbers describe that step, or the first step when none held. When the verdict names paila, the
rate held is a floor, marked `≥`. `--warmup` runs once, before the first step. Without `--bound`
each step runs, and none is judged.

### Protocols and trust

`--http-version` picks h11 (HTTP/1.1), h2 or h3:

```sh
paila -r 10k -d 10s -c 8 http://localhost:8080/                             # h11
paila -r 10k -d 10s -c 8 -s 16 --http-version 2 http://localhost:8080/      # h2 in cleartext
paila -r 10k -d 10s -c 8 -s 16 --http-version 2 https://localhost:8443/     # h2 over TLS 1.3
paila -r 10k -d 10s -c 8 -s 16 --http-version 3 https://localhost:8443/     # h3
```

paila checks an `https` URL against the system's trust store, or the file that `SSL_CERT_FILE`
names. Three flags change that:

- `--cacert <file>` names a PEM bundle to use in place of the system's.
- `--pin <sha256>` also requires the server's key: the SHA-256 of its SubjectPublicKeyInfo, in hex.
- `--pin-only` checks no chain, date or name, and trusts the pinned keys alone. A URL whose host is
  an IP address needs it, because paila checks a chain against a host name.

paila resolves a host name once, at the start: first in `/etc/hosts`, then through the name
servers of `/etc/resolv.conf`.

### Method, headers and body

```sh
paila -r 2k -d 10s -c 8 -X PUT -H "authorization: Bearer x" \
  --content-type application/json --body '{"name":"paila"}' http://127.0.0.1:8080/items
```

A run with a body and no `-X` sends a POST. `--body-file <file>` reads the body from a file. Every
request of a run carries the same method, headers and body, including the preamble's.

### gRPC

A gRPC server answers 200 to a call that failed, and puts the call's status in the `grpc-status`
header. Counted by HTTP status alone, each failed call looks like a success. With `--grpc`, paila:

- sends each request as a gRPC call: a POST over h2, or over h3 with `--http-version 3`, with
  `content-type: application/grpc` and `te: trailers`;
- wraps the body of `--body` or `--body-file` as one gRPC message. Give it the serialized protobuf
  message: paila reads no `.proto` schema;
- reads each response's `grpc-status`, from its trailers, or from its headers when the server sent
  no trailers, and counts each code in a `grpc` line.

```sh
# A server of your own, such as connect-zig's ELIZA example, whose CA is in ca.pem.
paila -r 2k -d 30s -c 8 --grpc --body-file request.bin --cacert ca.pem \
  https://host:8443/connectrpc.eliza.v1.ElizaService/Say

# The test server answers each call at /grpc with the status OK.
paila -r 2k -d 10s -c 8 --grpc --body hello https://localhost:8443/grpc
```

![Two gRPC runs: one answered OK, one UNAVAILABLE](docs/media/grpc.gif)

A server that speaks the Connect protocol needs no `--grpc`: Connect puts its error codes in the
HTTP status, which paila counts.

### Several URLs

```sh
paila -r 10k -d 30s -c 16 --urls urls.txt
```

The file holds one URL a line, each with the same scheme, host and port. Request `i` asks for URL
`i` modulo the number of URLs.

## The report

In a terminal the report is in color. Through a pipe, or with `NO_COLOR` set, it is plain text. This
is the run of the quick start, on a virtual machine of 4 cores:

```text
paila 0.3.0 (ReleaseSafe): h11, 2 connections, 2 workers, io_uring

  offered    2,000 req/s for 5 s: 10,000 requests
  reached    2,000 req/s: 10,000 answered, 0 failed, 0 refused, 0 unanswered

  latency    p50 109 µs   p99 41.0 ms   p99.9 49.3 ms   max 50.0 ms
  from send  p50 89.9 µs   p99 332 µs   p99.9 6.60 ms   max 50.0 ms
  lateness   p50 13.9 µs   p99 40.0 ms   p99.9 48.3 ms   max 49.1 ms
  queue      633 requests waited, p99 48.7 ms

  status     200: 10,000
  errors     none
  connected  2 at the start, 0 after it

  workers    CPU 0.24, 0.24 of the plan's time
  limit      none: 6.3% of the requests waited for a stream or a connection, and 0.9% of the tool's own sends left late
  tail       the tool's own lateness is 2.09 ms at p99.9, so the latency past p99 holds it

  machine    Linux 6.18.44-fc-v1252 x86_64, Intel(R) Xeon(R) Processor @ 2.10GHz, 4 cores
```

| Line | What it says |
| --- | --- |
| `offered` | The plan: its rate, its time and its requests. |
| `reached` | The rate of the requests that ended, and how each request ended. |
| `latency` | From the instant each request was due to the end of its response. |
| `from send` | From the send to the end of the response. |
| `lateness` | From the instant each request was due to its send, for every request: the queue's waits count. |
| `queue` | The requests that waited for a free stream, and how long. |
| `status` | The responses of each HTTP status. |
| `grpc` | With `--grpc`, the calls of each gRPC status. |
| `errors` | The requests with no response, by cause. |
| `connected` | The connections opened at the start, and later when a server closed one. |
| `workers` | The CPU time of each worker, as a share of the plan's time. |
| `limit` | Which side was the limit, and the two shares behind the answer. |
| `tail` | A warning that paila's own lateness, of the sends that found a free stream, reaches 100 µs at p99.9, so the latency past p99 holds some of it. |
| `ladder` | With a list of rates, a row for each step: its rate, the rate reached, three percentiles, and whether it held. |
| `highest` | With `--bound`, the highest rate held under the bound. |
| `machine` | The system, the CPU and its cores. |

### JSON

`--format json` writes one JSON object. Its first fields keep the names and the units of oha's
JSON, so a script that reads oha's output reads paila's too. Times are in seconds. This is the
quick start's run for 2 s, with `-d 2s --format json`:

```json
{
  "summary": { "successRate": 1.0, "total": 2.000000000, "requestsPerSec": 2000.000 },
  "latencyPercentiles": { "p50": 0.000102999, "p99": 0.040703999, "p99.9": 0.049215999 },
  "statusCodeDistribution": { "200": 4000 },
  "errorDistribution": {},
  "paila": {
    "requests": { "planned": 4000, "sent": 4000, "answered": 4000, "failed": 0, "refused": 0, "unanswered": 0, "queued": 266 },
    "fromSendPercentiles": { "p50": 0.000085999, "p99": 0.000351999, "p99.9": 0.013823999, "max": 0.050038651 },
    "limit": "none",
    "limitSignals": { "lateShare": 0.006, "lateShareMax": 0.100, "waitedShare": 0.066, "waitedShareMax": 0.100 }
  }
}
```

The example leaves out some fields. The `paila` object holds what oha's JSON does not:

- `requests`: the four ends, and the requests that waited in the queue;
- the percentiles from the send, of the send lateness, and of the wait in the queue;
- `grpcStatusDistribution`, which is `null` without `--grpc`;
- `limit`, the verdict, and `limitSignals`, the numbers it read;
- `perSecond`, one row for each second of the plan, warm-up included, with its step;
- `ladder`, which is `null` for one rate: the bound, the highest rate held, and each step. A step
  holds how it ended, `started`, its first measured instant in seconds since 1970, and its own
  statuses, errors, percentiles, verdict and workers' CPU time, under the names that the run uses;
- `histograms`, the counts of each latency histogram, to merge runs or to draw them;
- `environment`: the build, the command line, the system, the CPU and the workers' cores.

```sh
paila -r 20k -d 30s -c 16 --format json http://127.0.0.1:8080/ | jq '.paila.limit, .latencyPercentiles["p99"]'
```

### Progress

When stderr is a terminal, paila draws one line there and redraws it ten times a second, as the
quick start's GIF shows:

- While the connections open, the line shows how many are ready and how many failed, so a
  server that is slow to answer shows at once.
- During the plan, it holds the seconds of the plan, and for the last second the rate, the
  answers, and the bound under which 99% of the latencies fell.
- After the plan, it says that paila waits for the last responses, for 5 s at most.

When stderr is a pipe or a file, paila prints no progress, so a script reads the report alone.

- `--progress none` prints no progress, in a terminal too.
- `--progress live` asks for the live line. Where stderr is no terminal, or one that takes no
  color, paila prints one line a second instead.
- `--progress lines` prints one plain line a second to stderr, in a terminal too.

Each plain line holds the seconds since the start, the requests sent and answered, the rate of
the last second, and paila's own send lateness in that second: its mean, and the bound under
which 99.9% of the sends left. When the connections take a second or more to open, a line of
them comes first each second, as `  1 s  connecting  0 of 32 connections ready`.

```text
  3 s  sent 300  answered 300  98 req/s  lateness mean 19.8 µs, 99.9% under 1.00 ms
```

### Exit status

| Status | Meaning |
| --- | --- |
| 0 | The plan ran, and paila wrote the report. |
| 1 | The plan could not start: no connection answered its preamble. |
| 2 | An argument was wrong. paila names the flag, the reason and the form the flag takes. |
| 3 | The plan ran and paila wrote the report, but no request got a response. |

## Flags

| Flag | Meaning |
| --- | --- |
| `-r`, `--rate <rate>` | Requests a second, for all workers together. A list of rising rates, 32 at most, is a ladder. |
| `--bound <percentile>=<time>` | Stop a ladder after the first step that does not hold: `p99=10ms`. |
| `-d`, `--duration <time>` | The time of the plan, a day at most. |
| `-c`, `--connections <n>` | The connections, 1,024 at most. |
| `-s`, `--streams <n>` | Requests in flight on each connection: 100 at most over HTTP/2 and HTTP/3, and 16 over HTTP/1.1. |
| `-t`, `--timeout <time>` | End a request this long after its send, from 1 ms to 1 h. |
| `--warmup <time>` | Time before the measured seconds, 10 minutes at most. |
| `--bursts <n>/<time>` | `n` requests at one instant, each `time`. Not with `-r`. |
| `--arrivals <even \| random>` | Evenly spaced, or random gaps from `--seed`. |
| `--seed <n>` | The seed of `--arrivals random`, 1 by default. |
| `--ramp-to <rate>` | The rate at the end: it changes in a line from `-r`. |
| `--http-version <1.1 \| 2 \| 3>` | The protocol: h11 by default, and h2 with `--grpc`. |
| `--urls <file>` | One URL a line, in place of one URL. |
| `-X`, `--method <method>` | The method: GET, or POST with a body. |
| `-H`, `--header "<name>: <value>"` | A header of each request. It may repeat: 16 headers at most, `--content-type` included. |
| `--content-type <type>` | The `content-type` header. |
| `--body <text>` | The body of each request. |
| `--body-file <file>` | The body of each request, from a file of 1 MiB at most. |
| `--grpc` | Send each request as a gRPC call, and count each `grpc-status`. |
| `--cacert <file>` | A PEM bundle in place of the system's trust store. |
| `--pin <sha256>` | The SHA-256 of a server key's SubjectPublicKeyInfo. It may repeat, 8 times at most. |
| `--pin-only` | Trust the pinned keys alone. |
| `--workers <n>` | The workers to run: one a core at most. |
| `--cpus <list>` | The core of each worker, as `2,3` or `2-5`. Not with `--workers`. |
| `--busy-poll` | The workers never sleep. |
| `--format <text \| json>` | The report's format, text by default. |
| `--color <auto \| always \| never>` | Color in a terminal, unless `NO_COLOR` is set. |
| `--progress <live \| lines \| none>` | A live line, one line a second, or none, on stderr. A terminal gets the live line by default. |
| `-h`, `--help` | Print the help: the usage, examples and each flag. `paila` with no argument prints it too. |
| `-V`, `--version` | Print the version. |

paila refuses an unknown flag, a flag given twice, and a value outside its limits. It never
ignores an argument.

## Limits

paila is at version 0. Each limit below is a named constant, and
[docs/design.md](docs/design.md) gives its reason.

- One origin a run: one scheme, host and port, with up to 4,096 URLs.
- 100 requests in flight on a connection over HTTP/2 and HTTP/3, and 16 over HTTP/1.1, the depth
  of colibri's pipeline. When `-s` is 16 or less, each colibri client holds 16 requests and not
  100, so it maps less memory. paila maps each connection's memory at the start. On x86-64 a
  connection maps about 1.4 MB over TCP, and over QUIC 3.7 MB when `-s` is 16 or less and 5.2 MB
  otherwise, and 25 KB more for each request of `-s`. The kernel gives a page memory when paila
  first writes it: a run of 64 h3 connections at `-s 1` held 33 MB.
- A response body of 16 KiB at most. A longer body ends the request as failed, `too_large`. When
  the preamble's response is that long, the plan does not start, and paila exits with status 1.
- 10,000,000 requests a second, and a plan of one day, at most.
- No closed loop, no scripted scenarios, and no streaming gRPC calls.

## Comparing load tools

[bench/compare/](bench/compare) runs paila beside oha, wrk2, k6, vegeta, h2load and wrk against
`stall_server` over h11. It captures the loopback with tcpdump, and compares the latency each tool
reports with the latency on the wire. Its table says from which instant each tool counts a
latency. It also measures each tool's CPU time a request and the highest rate each one holds. The
`Compare` workflow runs it on GitHub's x86-64 and arm64 runners when a person starts it.
[Its README](bench/compare/README.md) says what each measure means and what it cannot show.

The charts below come from the latest run of `Compare` that a person published, on the arm64
runner. The first line under each title names the version and the commit of paila that the run
measured. A runner is no named machine, so read the order of the tools and not a speed. The CPU
chart gives each tool's time as a multiple of paila's, and the accuracy chart an error share.
The x86-64 runner's charts are on the branch
[`charts`](https://github.com/c4milo/paila/tree/charts).

![Bars of each load tool's p99.9 error against the wire's, at each rate, with no stall and with a stall of the server, on the arm64 runner](https://raw.githubusercontent.com/c4milo/paila/charts/accuracy-arm64.svg)

![Bars of each load tool's CPU time a request as a multiple of paila's, at each rate, on the arm64 runner](https://raw.githubusercontent.com/c4milo/paila/charts/cpu-arm64.svg)

![Bars of the highest rate each load tool holds, on the arm64 runner](https://raw.githubusercontent.com/c4milo/paila/charts/rate-arm64.svg)

## Design documents

- [docs/design.md](docs/design.md): what paila measures, the module graph, the command line, the
  output, the named limits, and the build plan with the check of each step.
- [docs/decisions.md](docs/decisions.md): each decision, with the alternatives it beat.
- [docs/performance.md](docs/performance.md): what a request costs, the baselines and the
  pitfalls.
- [tools/walkthrough/](tools/walkthrough): the recorder and the renderer of the walkthrough.

## Development

```sh
zig build test          # the lint, the unit tests, and the five protocol checks
zig build test-worker   # one module's tests alone
zig build h2-check      # one protocol check: paila against stall_server over h2
zig build lint          # the lint rules alone
python3 tools/readme_check.py   # each command of this README, as a reader runs it
```

The protocol checks run paila against `stall_server` over h11, h2, h11 over TLS, h2 over TLS and
h3, and check the JSON of each run. They need bash and python3, and take about 30 s each. The README
check builds paila as [Install](#install) does, starts the servers the README starts, and runs each
command of each `sh` block. It needs python3 and jq.
[CLAUDE.md](CLAUDE.md) holds the rules for the code and the commits: each test is proved by
mutation, and each limit has a name.

## License

paila is licensed under the [Apache License 2.0](LICENSE).
