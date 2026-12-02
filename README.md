# paila

[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)
[![Zig 0.16](https://img.shields.io/badge/zig-0.16.0-f7a41d.svg)](https://ziglang.org/download/)

paila is an HTTP load generator that sends requests at a fixed rate and measures each latency from
the instant the request was planned. It speaks h11 (HTTP/1.1), h2 and h3, in cleartext and over
TLS 1.3, and gRPC over h2 and h3. Its report also says whether the server or paila itself was the
limit of the run.

paila is written in Zig 0.16, on the HTTP client of [colibri](https://github.com/c4milo/colibri)
and the event loop of [Rotor](https://github.com/c4milo/rotor). It is the instrument of colibri's
latency benchmark.

![paila's walkthrough: the plan of a run, and a server that stalls](docs/media/walkthrough.gif)

The walkthrough above shows its first chapter. [Watch the whole walkthrough](docs/media/walkthrough.mp4)
(3 min 19 s, MP4): a first run, a server that stalls, the verdict, the patterns of arrival, the
protocols, gRPC, where the workers run, and what happens when no answer comes.

## Contents

- [Why paila](#why-paila)
- [How paila measures](#how-paila-measures)
- [Install](#install)
- [Quick start](#quick-start)
- [The report](#the-report)
- [Usage](#usage)
- [Flags](#flags)
- [Limits](#limits)
- [Comparing load tools](#comparing-load-tools)
- [Design documents](#design-documents)
- [Development](#development)
- [License](#license)

## Why paila

Many load tools run a *closed loop*: each connection sends a request, waits for the response, and
only then sends the next one. When the server stops for 50 ms, the tool stops too. The requests
that it would have sent in those 50 ms are never sent, so no measurement holds the wait. The
latency looks good exactly when the server is bad. This error is called *coordinated omission*.

paila runs an *open loop*. It plans every request before the run starts, at a fixed rate, and
counts each latency from the planned instant. A request that could not leave on time because the
server stalled still counts the whole wait.

Here is one run of 2,000 requests a second against a test server that stops for 50 ms each
second, on a virtual machine of 4 cores:

```text
  latency    p50 150 µs   p99 41.0 ms   p99.9 49.5 ms   max 50.4 ms
  from send  p50 123 µs   p99 373 µs   p99.9 3.47 ms   max 50.4 ms
```

- `latency` counts from the planned instant. 5% of the requests were planned during a stall, so
  the p99 shows the stall: 41.0 ms.
- `from send` counts from the instant each request left, as a closed-loop tool counts. Its p99 is
  373 µs, as if the server never stalled.

paila prints both, so you can see how much a count from the send hides.

## How paila measures

### The plan

Request `i` has the planned instant `start + i / rate`. paila computes every instant in integers
from the start, the rate and the duration alone. No event of the run moves it: not a slow
response, not a closed connection, not a stall of paila itself.

### Latency, lateness and the queue

```text
time  ------------------------------------------------------------------->

plan        o     o     o     o     o     o     o     o     o     o
server            |<------ stalls for 50 ms ------>|
                        o request planned here
                        |<------ waits ------------->o sent
                                                     |<-- from send -->|  answered
                        |<---------------- latency ------------------->|
```

- **Latency**: the instant the response ends, minus the planned instant.
- **From send**: the instant the response ends, minus the instant the request left. A closed-loop
  tool reports this number.
- **Send lateness**: the instant the request left, minus the planned instant.
- **The window**: the requests that a connection may have in flight at once, `-s`. Over h2 and h3
  they are streams. Over h11 they are a pipeline.
- **The queue**: when a request's planned instant comes and its connections have no free stream,
  the request waits in its worker's queue, oldest first. Its wait counts in its latency.

### How each request ends

Each planned request ends in exactly one of four ways, and the report counts each:

| End | Meaning |
| --- | --- |
| answered | A response arrived whole. Its status counts in `status`. |
| failed | The exchange ended with no response, for example a reset or a timeout of `-t`. |
| refused | The queue was full at the planned instant. |
| unanswered | No response came before the drain ended, 5 s after the last planned instant. |

The four counts always add up to the planned requests. The report stops with an error if they do
not.

### Which side was the limit

A load test measures the slower of two sides: the server, or the tool. paila reads two shares and
names the side in its `limit` line:

- **late**: of the requests that found a free stream at their planned instant, the share that
  paila itself sent 100 µs late or more. That delay is paila's own.
- **waited**: of the planned requests, the share that found no free stream or no open connection
  at their planned instant. They waited for the server.

| late reaches 10% | waited reaches 10% | `limit` says |
| --- | --- | --- |
| yes | any | the tool was the limit |
| no | yes | the server was the limit |
| no | no | none: neither share reached its limit |

A share under 10% names no side, and the report still prints it. When paila was not the limit and
its own lateness passes 100 µs at p99.9, a `tail` line says that the latency past p99 holds some
of paila's own lateness.

![The verdict of three runs: none, the server and the tool](docs/media/limit.gif)

### Before and after the plan

- **The preamble.** Before the start, each connection sends one request of the run and waits for
  its answer. So each connection is open, and its TLS handshake is done, when the plan starts. The
  preamble counts in no number.
- **The warm-up.** `--warmup <time>` runs the plan for that time before the measured seconds.
  Its requests count in their own rows and in no percentile.
- **The drain.** After the last planned instant, paila waits up to 5 s for the requests in flight
  and in the queue. It does not cut them off at the deadline.

### Workers

paila runs one worker on each core it may use, and never more workers than connections. A worker
owns its event loop, its connections, its queue and its histograms. The workers share nothing.

- `--cpus 2,3` holds each worker to a core. Put the server on other cores, so that neither side
  takes the other's time.
- A worker that sleeps until a planned instant can wake late. On a virtual machine a sleep of
  2.5 ms woke 121 µs late at the median. So each worker wakes 200 µs before each planned instant
  and polls until it. That keeps the sends on time, and costs CPU: from 5,000 requests a second on
  a worker, the worker polls all the time, and its CPU share reads near 1.
- `--busy-poll` makes each worker poll all the time, even at a low rate.

## Install

paila builds with [Zig 0.16.0](https://ziglang.org/download/) and runs on Linux. Rotor uses
io_uring, or epoll where the kernel refuses io_uring. Rotor also runs on macOS with kqueue, but no
check of paila runs there.

```sh
git clone https://github.com/c4milo/paila
cd paila
zig build -Drelease
```

The first build fetches colibri, stdx, Rotor and cocuyo. `-Drelease` builds ReleaseSafe, with the
assertions on. A build without it is about 20 times slower, and paila says so before each run.
The program is `zig-out/bin/paila`.

## Quick start

The repository holds `stall_server`, a test server that answers `GET /ok` and can stop for a time
each period:

```sh
zig build stall-server -Drelease
zig-out/bin/stall_server 50 1000 &
```

It prints `listening on port <port>`. With `50 1000` it stops for 50 ms each 1,000 ms. Then run
2,000 requests a second for 5 seconds on 2 connections:

```sh
zig-out/bin/paila -r 2000 -d 5s -c 2 http://127.0.0.1:<port>/ok
```

![A first run, with the live progress line and the report in color](docs/media/first-run.gif)

## The report

In a terminal the report is in color. Through a pipe, or with `NO_COLOR` set, it is plain text.
This is the run of the quick start, on a virtual machine of 4 cores:

```text
paila 0.0.0 (ReleaseSafe): h11, 2 connections, 2 workers, io_uring

  offered    2,000 req/s for 5 s: 10,000 requests
  reached    2,000 req/s: 10,000 answered, 0 failed, 0 refused, 0 unanswered

  latency    p50 150 µs   p99 41.0 ms   p99.9 49.5 ms   max 50.4 ms
  from send  p50 123 µs   p99 373 µs   p99.9 3.47 ms   max 50.4 ms
  lateness   p50 10.9 µs   p99 40.0 ms   p99.9 48.5 ms   max 49.5 ms
  queue      570 requests waited, p99 48.9 ms

  status     200: 10,000
  errors     none
  connected  2 at the start, 0 after it

  workers    CPU 0.22, 0.22 of the plan's time, on cores 2, 3
  limit      none: 5.7% of the requests waited for a stream or a connection, and 0.6% of the tool's own sends left late
  tail       the tool's own lateness is 958 µs at p99.9, so the latency past p99 holds it

  machine    Linux 6.18.44-fc-v1098 x86_64, Intel(R) Xeon(R) Processor @ 2.10GHz, 4 cores
```

| Line | What it says |
| --- | --- |
| `offered` | The plan: its rate, its time and its requests. |
| `reached` | The rate of the requests that ended, and how each request ended. |
| `latency` | From the planned instant to the end of the response. |
| `from send` | From the send to the end of the response. |
| `lateness` | From the planned instant to the send. |
| `queue` | The requests that waited for a free stream, and how long. |
| `status` | The responses of each HTTP status. |
| `grpc` | With `--grpc`, the calls of each gRPC status. |
| `errors` | The requests with no response, by cause. |
| `connected` | The connections opened at the start, and after it when a server closed one. |
| `workers` | The CPU time of each worker, as a share of the plan's time. |
| `limit` | Which side was the limit, and the two shares that say so. |
| `tail` | Present when paila's own lateness reaches the latency past p99. |
| `machine` | The system, the CPU and its cores. |

### JSON

`--format json` writes one JSON object. Its first members have the names and the units of
[oha](https://github.com/hatoo/oha)'s JSON, so a script that reads oha's output reads paila's:

```json
{
  "summary": { "successRate": 1.0, "total": 2.0, "requestsPerSec": 2000.0, "...": "..." },
  "latencyPercentiles": { "p50": 0.000128999, "p99": 0.041119999, "p99.9": 0.049599999, "...": "..." },
  "statusCodeDistribution": { "200": 4000 },
  "errorDistribution": {},
  "paila": {
    "requests": { "planned": 4000, "sent": 4000, "answered": 4000, "failed": 0, "refused": 0, "unanswered": 0, "queued": 210 },
    "fromSendPercentiles": { "p50": 0.000111999, "p99": 0.000328999, "p99.9": 0.000655999, "max": 0.050376764 },
    "sendLatenessPercentiles": { "p50": 0.000009999, "p99": 0.040127999, "p99.9": 0.048607999, "max": 0.049437848 },
    "limit": "none",
    "limitSignals": { "lateShare": 0.004, "lateShareMax": 0.1, "waitedShare": 0.052, "waitedShareMax": 0.1, "...": "..." },
    "perSecond": [{ "second": 1, "planned": 2000, "answered": 2000, "queued": 104, "latencyMax": 0.050307565, "...": "..." }],
    "...": "..."
  }
}
```

Times are in seconds. The `paila` object adds what paila measures and oha does not:

- the four ends of the requests, and the requests that waited in the queue;
- the percentiles from the send, of the send lateness and of the wait in the queue;
- `grpcStatusDistribution`, which is `null` without `--grpc`;
- the verdict, `limit`, and `limitSignals`, the numbers that it read;
- `perSecond`, one row for each second of the plan, warm-up included;
- `histograms`, the counts of each latency histogram, to merge runs or to draw them;
- `environment`: the build, the command line, the system, the CPU and the workers' cores.

```sh
paila -r 20k -d 30s -c 16 --format json http://127.0.0.1:8080/ | jq '.paila.limit, .latencyPercentiles["p99"]'
```

### Progress

`--progress live` draws one line on stderr, redrawn ten times a second in a terminal: the seconds
of the plan, and the last second's rate, its answers and the bound under which 99% of its
latencies fell. `--progress lines` prints one
plain line a second instead, as it does through a pipe.

### Exit status

| Status | Meaning |
| --- | --- |
| 0 | The plan ran, and the report was written. |
| 1 | The plan could not start: no connection answered its preamble. |
| 2 | An argument was wrong. paila prints the flag, the reason and the form it takes. |
| 3 | The plan ran and the report was written, but no request got a response. |

## Usage

```text
paila -r <rate> -d <time> -c <connections> [flags] <url>
paila -r <rate> -d <time> -c <connections> [flags] --urls <file>
paila --bursts <n>/<time> -d <time> -c <connections> [flags] <url>
```

A rate is a whole number, or one with `k` or `M`: `40000`, `40k` and `1.5M`. A time is a number and
a unit: `us`, `ms`, `s`, `m` or `h`. `-d` and `--warmup` take whole seconds, and a bare number is
seconds.

### Rate, time and connections

```sh
# 40,000 requests a second for 30 s, on 32 connections.
paila -r 40k -d 30s -c 32 http://127.0.0.1:8080/

# The same over h2, with 16 streams on each connection: 512 requests in flight at most.
paila -r 40k -d 30s -c 32 -s 16 --http-version 2 http://127.0.0.1:8080/

# A warm-up of 10 s first, and a timeout of 500 ms from each send.
paila -r 40k -d 30s -c 32 --warmup 10s -t 500ms http://127.0.0.1:8080/
```

`-s` sets the requests of each connection at once: the streams of h2 and h3, or the depth of an
h11 pipeline.

### Patterns of arrival

By default the requests are evenly spaced. Three other patterns change the planned instants, and
each is a function of the command line alone:

```sh
# Bursts: 100 requests at one instant, each 250 ms (400 req/s on average).
paila --bursts 100/250ms -d 30s -c 16 http://127.0.0.1:8080/

# A ramp: the rate grows in a line from 1,000 to 20,000 req/s over the run.
paila -r 1k --ramp-to 20k -d 60s -c 32 http://127.0.0.1:8080/

# Random gaps, a Poisson process, drawn from a seed: the same seed plans the same instants.
paila -r 5k --arrivals random --seed 7 -d 30s -c 16 http://127.0.0.1:8080/
```

A ramp finds the rate at which the latency turns in one run: read its `perSecond` rows.

### Protocols and trust

```sh
paila -r 10k -d 10s -c 8 http://host:8080/                                # h11
paila -r 10k -d 10s -c 8 -s 16 --http-version 2 http://host:8080/         # h2, prior knowledge
paila -r 10k -d 10s -c 8 -s 16 --http-version 2 https://host:8443/        # h2 over TLS 1.3
paila -r 10k -d 10s -c 8 -s 16 --http-version 3 https://host:8443/        # h3
```

An `https` URL is checked against the system's trust store, or the file that `SSL_CERT_FILE`
names. Three flags change that:

- `--cacert <file>` names a PEM bundle in place of the system's.
- `--pin <sha256>` also requires the server's key: the SHA-256 of its SubjectPublicKeyInfo, in
  hex.
- `--pin-only` checks no chain, date or name, and trusts the pinned keys alone. A URL whose host is
  an IP address needs it, since a chain is checked against a name.

paila resolves a host name once, at the start: first in `/etc/hosts`, then through the name
servers of `/etc/resolv.conf`.

### Method, headers and body

```sh
paila -r 2k -d 10s -c 8 -X PUT -H "authorization: Bearer x" \
  --content-type application/json --body '{"name":"paila"}' http://127.0.0.1:8080/items
```

A run with a body and no `-X` sends a POST. `--body-file <file>` reads the body from a file. Each
request of the run, the preamble's too, carries the same method, headers and body.

### gRPC

```sh
paila -r 2k -d 30s -c 8 --grpc --body-file request.bin --cacert ca.pem \
  https://host:8443/connectrpc.eliza.v1.ElizaService/Say
```

A gRPC server answers 200 to a call that failed, and puts the call's status in `grpc-status`. So
the HTTP status alone counts each failed call as a success. With `--grpc`, paila:

- sends each request as a gRPC call: a POST over h2, or over h3 with `--http-version 3`, of
  `content-type: application/grpc` with `te: trailers`;
- frames the body of `--body` or `--body-file` as one gRPC message: give it the serialized
  protobuf message, since paila reads no schema;
- reads each response's `grpc-status`, from its trailers, or from its head when the server sent no
  trailers, and counts each code in a `grpc` line.

![Two gRPC runs: one answered OK, one UNAVAILABLE](docs/media/grpc.gif)

A server that answers with the Connect protocol needs no `--grpc`: Connect puts its error codes in
the HTTP status, which paila counts.

### Several URLs

```sh
paila -r 10k -d 30s -c 16 --urls urls.txt
```

The file holds one URL a line. Each URL names the same scheme, host and port. Request `i` asks for
URL `i` modulo the URL count.

## Flags

| Flag | Meaning |
| --- | --- |
| `-r`, `--rate <rate>` | Requests a second, for all workers together. |
| `-d`, `--duration <time>` | The time of the plan, a day at most. |
| `-c`, `--connections <n>` | The connections, 1,024 at most. |
| `-s`, `--streams <n>` | Requests of each connection at once, 16 at most. |
| `-t`, `--timeout <time>` | End a request this long after its send, from 1 ms to 1 h. |
| `--warmup <time>` | Time before the measured seconds, 10 minutes at most. |
| `--bursts <n>/<time>` | `n` requests at one instant, each `time`. Not with `-r`. |
| `--arrivals <even \| random>` | Evenly spaced, or random gaps from `--seed`. |
| `--seed <n>` | The seed of `--arrivals random`, 1 by default. |
| `--ramp-to <rate>` | The rate at the end: it changes in a line from `-r`. |
| `--http-version <1.1 \| 2 \| 3>` | The protocol. h11 by default, and h2 with `--grpc`. |
| `--urls <file>` | One URL a line, in place of one URL. |
| `-X`, `--method <method>` | The method: GET, or POST with a body. |
| `-H`, `--header "<name>: <value>"` | A header of each request. It may repeat, 16 times at most. |
| `--content-type <type>` | The header `content-type`. |
| `--body <text>` | The body of each request. |
| `--body-file <file>` | The body of each request, from a file of 1 MiB at most. |
| `--grpc` | Each request is a gRPC call, and each `grpc-status` counts. |
| `--cacert <file>` | A PEM bundle in place of the system's trust store. |
| `--pin <sha256>` | The SHA-256 of a server key's SubjectPublicKeyInfo. It may repeat. |
| `--pin-only` | Trust the pinned keys alone. |
| `--workers <n>` | The workers asked for: one a core at most. |
| `--cpus <list>` | The core of each worker, as `2,3` or `2-5`. Not with `--workers`. |
| `--busy-poll` | The workers never sleep. |
| `--format <text \| json>` | The report's form, text by default. |
| `--color <auto \| always \| never>` | Color in a terminal, unless `NO_COLOR` is set. |
| `--progress <live \| lines>` | A live line in a terminal, or one line a second, on stderr. |
| `-h`, `--help` | The flags. |
| `-V`, `--version` | The version. |

paila refuses an unknown flag, a flag given twice, and a value outside its limits. It never
ignores an argument.

## Limits

paila is version 0. Each limit below is a named constant, and
[docs/design.md](docs/design.md) gives its reason:

- One origin a run: one scheme, host and port, with up to 4,096 URLs.
- 16 requests at once on a connection. colibri v0.25.0's client holds 16. colibri's main lets a
  program set the count, and paila raises its limit once a release of colibri holds that.
- A response body of 16 KiB at most. A longer body ends the request as failed, `too_large`.
- 10,000,000 requests a second, and a day of plan, at most.
- No closed loop, and no streaming calls of gRPC.

## Comparing load tools

[bench/compare/](bench/compare) runs paila beside oha, wrk2, k6, vegeta, h2load and wrk against
`stall_server` over h11. It captures the loopback with tcpdump and compares each tool's reported
latency with the latency on the wire. It also measures each tool's CPU time a request, and the
highest rate each one holds. The workflow `Compare` runs it on GitHub's x86-64 and arm64 runners
when a person starts it. Read [its README](bench/compare/README.md) for what each measure means
and what it does not show.

## Design documents

- [docs/design.md](docs/design.md): what paila measures, the module graph, the command line, the
  output, the named limits and the build plan with the check of each step.
- [docs/decisions.md](docs/decisions.md): each decision, with the alternatives it beat.
- [docs/performance.md](docs/performance.md): the cost of a request, the baselines and the
  pitfalls.
- [tools/walkthrough/](tools/walkthrough): the recorder and the renderer of the walkthrough.

## Development

```sh
zig build test          # the lint, the unit tests, and the five protocol checks
zig build test-worker   # one module's tests alone
zig build h2-check      # one protocol check: paila against stall_server over h2
zig build lint          # the lint rules alone
```

The protocol checks run paila against `stall_server` over h11, h2, h11 over TLS, h2 over TLS and
h3, and check each run's JSON. They need bash and python3, and take about 30 s each.
[CLAUDE.md](CLAUDE.md) holds the rules of the code and of the commits: tests are proved by
mutation, and every limit is named.

## License

paila is licensed under the [Apache License 2.0](LICENSE).
