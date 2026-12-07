# paila

[![CI](https://github.com/c4milo/paila/actions/workflows/ci.yml/badge.svg)](https://github.com/c4milo/paila/actions/workflows/ci.yml)
[![License: Apache 2.0](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)
[![Zig 0.16](https://img.shields.io/badge/zig-0.16.0-f7a41d.svg)](https://ziglang.org/download/)

**paila is an HTTP load generator that reports the latency your users would see.** Many load tools
time a request from the moment they send it. When the server stalls, they send less, and the stall
disappears from their numbers. paila times each request from the moment it was due, so every wait
counts.

![The latency at each percentile of one run against a server that stops for 50 ms each second, timed from the plan and from the send](docs/media/stall.svg)

- **Latency with every wait in it.** paila plans every request before the run starts, and no
  response moves the plan.
- **A verdict on each run.** The report says whether the server or paila was the limit.
- **HTTP/1.1, HTTP/2, HTTP/3 and gRPC**, in cleartext and over TLS 1.3.
- **Load shapes and ladders:** a steady rate, bursts, a ramp, random arrivals, or the highest of
  several rates whose p99 stays under a bound.
- **Text or JSON.** The JSON keeps the field names of [oha](https://github.com/hatoo/oha).

paila is written in Zig 0.16, on the HTTP client of [colibri](https://github.com/c4milo/colibri)
and the event loop of [Rotor](https://github.com/c4milo/rotor).
[Watch the walkthrough](docs/media/walkthrough.mp4) (3 min 19 s, MP4).

## When to use another tool

paila has no mode for these cases:

- **A server's top rate with no rate to name.** A closed-loop tool such as
  [wrk](https://github.com/wg/wrk) sends as fast as the server answers. paila sends at the rates
  you name: a [ladder](docs/guide.md#a-ladder-of-rates) such as
  `-r 100k,200k,300k --bound p99=10ms` finds the highest one that holds.
- **Scripted scenarios, or several hosts in one run.** paila asks for up to 4,096 URLs of one
  scheme, host and port, in a fixed order. [k6](https://github.com/grafana/k6) runs a script.
- **Streaming gRPC calls.** paila sends unary calls, and counts each `grpc-status`.
- **Responses longer than 16 KiB.** paila ends such a request as failed.
- **A load that shares a core with the server.** Each worker polls so that its sends leave on
  time. From 5,000 requests a second, a worker takes a whole core.

The [guide](docs/guide.md#limits) lists each limit.

## Install

paila builds with [Zig 0.16.0](https://ziglang.org/download/) and runs on Linux, with io_uring or
epoll.

```sh
git clone https://github.com/c4milo/paila
cd paila
zig build -Drelease
```

The program is `zig-out/bin/paila`. The examples call it `paila`, as if `zig-out/bin` were on your
`PATH`. A build without `-Drelease` is about 20 times slower, and paila warns you before each run.

## Quick start

Start `stall_server`, the repository's test server, on port 8090. It stops for 50 ms each 1,000 ms:

```sh
zig build stall-server -Drelease
zig-out/bin/stall_server --port 8090 50 1000 &
```

Then send 2,000 requests a second for 5 seconds, on 2 connections:

```sh
paila -r 2000 -d 5s -c 2 http://127.0.0.1:8090/ok
```

In a terminal the report is in color. Through a pipe it is plain text. On a virtual machine of 4
cores the quick start printed:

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

The `latency` line holds the stall, and the `from send` line does not. The
[guide](docs/guide.md#the-report) explains each line.

## Usage

```text
paila -r <rate> -d <time> -c <connections> [flags] <url>
paila -r <rate> -d <time> -c <connections> [flags] --urls <file>
paila --bursts <n>/<time> -d <time> -c <connections> [flags] <url>
paila -r <rate>,<rate>,... -d <time> -c <connections> --bound <percentile>=<time> [flags] <url>
```

`paila --help` lists each flag. The [guide](docs/guide.md) holds the rest:

- [How paila measures](docs/guide.md#how-paila-measures): the plan, the queue and the verdict.
- [Usage](docs/guide.md#usage): an example of each load shape, protocol and option.
- [The report](docs/guide.md#the-report): each line, the JSON and the exit statuses.
- [Flags](docs/guide.md#flags) and [limits](docs/guide.md#limits).

## Comparing load tools

[bench/compare/](bench/compare) runs paila beside oha, wrk2, k6, vegeta, h2load and wrk. It
compares the latency that each tool reports with the latency on the wire, and how late each tool
sends. The charts come from the latest published run of the `Compare` workflow, on GitHub's arm64
runner. A runner is no named machine, so read the order of the tools and not a speed. The x86-64
charts are on the branch [`charts`](https://github.com/c4milo/paila/tree/charts).

![Bars of the p99 and the p99.9 that each load tool reports, divided by the wire's, with a stall of the server, on the arm64 runner](https://raw.githubusercontent.com/c4milo/paila/charts/accuracy-arm64.svg)

![Dots of how late each load tool sends a request after its planned instant, with no stall, on the arm64 runner](https://raw.githubusercontent.com/c4milo/paila/charts/late-arm64.svg)

![Bars of the cores that each load tool keeps busy, at each rate, on the arm64 runner](https://raw.githubusercontent.com/c4milo/paila/charts/cpu-arm64.svg)

![Bars of the highest rate each load tool holds on one core, as a share of wrk's rate with a closed loop, on the arm64 runner](https://raw.githubusercontent.com/c4milo/paila/charts/rate-arm64.svg)

## Development

```sh
zig build test          # the lint, the unit tests, and the five protocol checks
zig build test-worker   # one module's tests alone
zig build h2-check      # one protocol check: paila against stall_server over h2
zig build lint          # the lint rules alone
python3 tools/readme_check.py   # each command of the README and the guide, as a reader runs it
```

[docs/design.md](docs/design.md), [docs/decisions.md](docs/decisions.md) and
[docs/performance.md](docs/performance.md) hold the design. [CLAUDE.md](CLAUDE.md) holds the rules
for the code and the commits.

## License

paila is licensed under the [Apache License 2.0](LICENSE).
