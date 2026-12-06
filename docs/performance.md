# paila's performance appendix

This file is paila's appendix to pepegrillo's performance method, which `zig build guide` does not
install here yet: read it in pepegrillo's `docs/performance/`. This file holds the instruments, the
admission rule, the baselines, the costs and the pitfalls that paila paid for.

## The instruments

- **The judge** is the machine of colibri's latency benchmark: a GitHub `ubuntu-24.04-arm`
  runner, 4 Neoverse N2 cores, with the server on core 1 and the tool on cores 2 and 3. Step 10
  of [design §13](design.md#13-build-plan) runs the tool there. No run has been made on it yet,
  so no number of this file is the judge's.
- **The filter** is any Linux machine. `bench/filter.sh` runs the tool against the test server on
  cores of their own, and prints the rate reached, the tool's CPU time a request, the send
  lateness, the latency and the server's share of its core. Its numbers order two builds. They
  are not published as the tool's speed.
- **The count** is callgrind's count of the instructions of each function, in user mode.
  Valgrind does not follow io_uring, so `bench/no_uring.c` runs the tool with `io_uring_setup`
  refused, and Rotor runs on epoll. Valgrind decodes no AVX-512, so the build names a CPU
  without it.

```sh
zig build -Drelease stall-server install
bench/filter.sh zig-out/bin/paila zig-out/bin/stall_server 100000 32 4 h2 "--http-version 2 -s 16"

zig build -Drelease -Dcpu=x86_64_v3 --prefix /tmp/paila-v3
zig cc -O2 -o /tmp/no_uring bench/no_uring.c
/tmp/no_uring valgrind --tool=callgrind /tmp/paila-v3/bin/paila -r 1000 -d 4s -c 16 <url>
```

## The admission rule

- A change that claims a speed states the count before and after, or the filter's runs of both
  builds in turns, with the machine.
- A change that measures flat is removed, with its code.
- The filter's machine so far is a container: 4 x86-64 cores of an Intel Xeon at 2.1 GHz, Linux
  6.18.44, a virtual machine. Two runs of one build differ by 2% to 4% in CPU time a request, and
  by far more in each percentile past the p50. So a p99 of the filter admits nothing.

## What a request costs

Over h11 with one request on a connection, at 1,000 req/s on epoll, the worker's cycle takes
42,100 instructions a request:

| Part | Instructions a request | Share |
| --- | ---: | ---: |
| colibri's client: four turns, and the calls between them | 31,600 | 75% |
| Rotor's ticks | 3,750 | 9% |
| `memset`, in colibri's client | 2,540 | 6% |
| paila's own code | 4,300 | 10% |

This count is from colibri v0.25.0, and no count on the container has followed it. colibri v0.26.4
cut the worker's count at 1,000 req/s from 35,009 to 25,558 instructions a request, over 32
connections ([colibri v0.26.4](https://github.com/c4milo/colibri/releases/tag/v0.26.4)). That count
is from a Linux arm64 container on an Apple M1 Pro. So it orders the two releases, and it replaces
no row.

- A request takes four turns of its client and two events, a send and a receive. A turn takes
  about 7,000 instructions. colibri's contract asks for each turn (its decision 159).
- At 20,000 req/s a request also takes four ticks, two of which block. On the container a
  request then costs 55 µs of the tool's CPU, against 12 µs at 160,000 req/s, where one tick in
  eight blocks.
- The cost falls as the rate rises, since the requests of one cycle share a tick, a send and a
  turn: 17 µs a request at 100,000 req/s over h2, 6.1 µs at 320,000 and 4.0 µs at 500,000. From
  240,000 req/s the workers do not block, so the figure is two cores divided by the rate.
- wrk, on the same server over h11, takes 7.0 µs a request, 5.9 µs of it in the kernel. oha
  takes 12.7 µs.

So the tool's own code is a tenth of its user time. The next gain is in colibri's client, or in
fewer turns of it.

## Baselines

oha 1.16.0, on the container, against `stall_server`. Steps 5 to 8 of
[design §13](design.md#13-build-plan) hold each run.

| Load | oha keeps pace to | The tool keeps pace to |
| --- | ---: | ---: |
| h11, one request a connection | 60,000 req/s, and 97,880 of 100,000 | 160,000 req/s, where the server's core fills |
| h11, a pipeline of 16 | no pipeline | 500,000 req/s, with the server's core at 0.93 |
| h2 in cleartext | 160,000 req/s, and 198,128 of 200,000 | 500,000 req/s against one server, and 600,000 to 800,000 against two |
| h2 over TLS | 160,000 req/s, and 229,399 of 240,000 | 320,000 req/s, with the server's core at 0.95 |
| h3 | not built with h3 here | 160,000 req/s, where the server's core fills |

## The tool's ceiling

One test server fills its core before the tool fills its two: from 240,000 req/s over h2 the
server's core is at 0.95. So a run against one server finds the server's limit. colibri's listener
shares its port, so `bench/ceiling.sh` runs two servers on one port, on cores 0 and 1, with the
tool on cores 2 and 3. Over h2 in cleartext, on 32 connections of 16 streams, on the container:

| Rate, req/s | Reached | Requests that waited | Lateness p50, not queued | Lateness p99, not queued | Servers' cores |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 100,000 | 99,998 | 0% | 23 µs | 205 µs | 0.98 |
| 200,000 | 199,987 | 0% | 102 µs | 436 µs | 1.38 |
| 400,000 | 399,970 | 1% | 203 µs | 644 µs | 1.60 |
| 600,000 | 599,938 | 17% | 223 µs | 663 µs | 1.57 |
| 800,000 | 799,879 | 28% | 294 µs | 509 µs | 1.55 |
| 1,000,000 | 907,329 | all | 304 µs | 586 µs | 1.40 |
| 1,200,000 | 856,078 | all | 209 µs | 306 µs | 1.41 |

- **The most the tool sends** is 850,000 to 910,000 req/s on 32 connections, and 1,016,398 on 64
  with 2,000,000 offered. The servers have room then: 1.4 to 1.5 of their 2 cores. So this limit
  is the tool's.
- **The tool keeps its rate** to 800,000 req/s, where it is at its edge: in a second run 64% of
  the requests waited, and the latency p50 was 2.1 ms. At 600,000 req/s 17% waited. Past
  800,000 the queue fills.
- **Its sends are on time at lower rates alone.** The lateness of the requests that did not wait
  is the tool's own. Its p50 passes 100 µs at 200,000 req/s on 32 connections. On 8 connections it
  is 33 µs at 200,000 req/s and 58 µs at 400,000, with a p99 of 108 µs and 189 µs. A cycle turns
  each connection's client, so more connections make a longer cycle, and a request waits for the
  cycle's end.
- The target of a p99.9 under 100 µs is met at no rate on the container, whose own noise is
  larger. Step 10 measured it on the judge's runner, against two servers on one port, and set
  check 4's targets from it ([design §13](design.md#13-build-plan), step 10).

### One server on one core

The layout of the judge, on the container: one server on core 1, and the tool's two workers on
cores 2 and 3, one each. Over h2 in cleartext:

| Rate, req/s | Shape | Reached | Requests that waited | Lateness p50, not queued | Latency p50 | Latency p99 | Server's core |
| ---: | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 100,000 | 8 × 16 | 99,998 | 0.6% | 23 µs | 66 µs | 711 µs | 0.79 |
| 200,000 | 8 × 16 | 199,996 | 1.1% | 26 µs | 89 µs | 741 µs | 0.95 |
| 400,000 | 8 × 16 | 399,984 | 17% | 44 µs | 187 µs | 16.8 ms | 0.95 |
| 600,000 | 8 × 16 | 599,965 | 61% | 58 µs | 294 µs | 160 ms | 0.95 |
| 800,000 | 8 × 16 | 672,480 | all | 315 µs | 406 ms | 737 ms | 0.93 |
| 200,000 | 32 × 16 | 199,971 | 0.9% | 30 µs | 282 µs | 2.14 ms | 0.95 |
| 400,000 | 32 × 16 | 399,962 | 4.6% | 131 µs | 471 µs | 3.47 ms | 0.95 |
| 600,000 | 32 × 16 | 590,592 | 48% | 176 µs | 827 µs | 63.1 ms | 0.92 |
| 800,000 | 32 × 16 | 797,250 | 77% | 206 µs | 13.3 ms | 99.7 ms | 0.94 |

- The server's core is at 0.95 from 200,000 req/s. From there the server sets each latency, and
  past 400,000 req/s it sets the rate: the requests wait for a stream.
- The tool keeps its rate to about 600,000 req/s in this layout, and few requests wait up to
  400,000.

### What the UDP adapter's batches change

Decision 20 gave the h3 adapter ECN, segmented sends and coalesced receives. On the container,
with the server on core 1 and the tool on cores 2 and 3, two rounds each, in turns with a build
of the commit before it:

- **GET requests with a short path, on 8 connections of 16 streams:** no change. The lateness
  p50 of the requests that did not wait is 31 µs to 35 µs before and 30 µs to 38 µs after. The
  latency p50 is 85 µs and 90 µs at 50,000 req/s both ways, and 121 µs and 122 µs before against
  122 µs and 125 µs after at 100,000 req/s. Each request is one datagram and each response is
  one: the kernel delivered 2.0 datagrams a request at 50,000 req/s.
- **ECN:** before, 16 of about 498,000 packets carried ECT(0), 2 for each connection. After,
  each packet carries it.

`bench/h3_full.sh` offers 2,000,000 req/s with a path of 900 bytes, so a connection's turn has
several datagrams to send:

| Shape | Before, req/s | Server's core | After, req/s | Server's core |
| --- | ---: | ---: | ---: | ---: |
| 1 × 16 | 116,813 and 119,561 | 0.92 and 0.95 | 71,625 and 67,979 | 0.52 and 0.53 |
| 8 × 16 | 120,223 and 121,251 | 0.98 | 140,300 and 148,173 | 0.97 and 0.98 |
| 16 × 16 | 116,422 and 115,916 | 0.97 | 138,218 and 141,060 | 0.97 and 0.96 |

- **On 8 and 16 connections the server answers 17% to 22% more.** Its core is full both ways, so
  the gain is the server's: it takes a batch in one receive. On 1 × 16 the kernel delivered
  61,591 datagrams for 492,672 requests after, and 487,205 for 637,666 before.
- **On one connection the rate falls 40%, and the server's core is half idle.** A batch arrives
  whole. The server answers all of it while the client waits, and then the client builds the
  next batch while the server waits. With one datagram a send the two overlap. Each feature
  alone shows it: ECN alone answers 114,043 to 119,374 req/s, ECN with coalescing 108,206 to
  111,614, and ECN with segments 66,830 to 67,589. Against a server whose socket does not
  coalesce, the full adapter answers 115,599 and 120,051.

## Pitfalls

| Symptom | Cause | Rule |
| --- | --- | --- |
| Half of the tool's instructions were in `memset`. | On Linux a Zig 0.16 program runs compiler_rt's `memset`, one byte a step. | A program exports `stdx.platform.memset` from its root, as `paila.zig` and `stall_server.zig` do. |
| 22,500 instructions a request filled a buffer that nothing read. | `slot.* = .{ ..., .body = undefined }` fills the 16 KiB body with 0xAA in a safe build. | On a hot path, assign the small fields one by one. |
| 64 h3 connections held 419 MB of memory, and 39 MB once nothing filled it. | `page_allocator.alloc` fills each byte with 0xAA in a safe build, so each page of each client was written at the start. | Map with `rawAlloc`, as `src/memory.zig` does (decision 14 as amended). |
| A change of the worker's data moved no number. | Lists in place of scans over each connection, and the bodies out of the slots: the scans were never a cost. | Count before a change. This one was removed. |
| Each worker's CPU share is near 1 well below the top rate. | A worker with a send to hand over does not block (decision 5). | Read the send lateness, and not the share, for the tool's limit ([design §16](design.md#16-rulings-and-open-questions) question 10). |
| A run named a ceiling of 500,000 req/s over h2 that was the server's. | One test server fills its core at 240,000 req/s. | Find the tool's limit with `bench/ceiling.sh`, against servers that have room. |
| The server's core is three times busier under the tool than under oha at one rate. | The tool sends each request at its planned instant, in a read of its own. oha sends in groups. | Compare a server's limit under one tool alone. |
| A run failed check 2's times under `zig build test`. | A module compiled on the same cores. | The protocol checks run after each other step. |
| At 80,000 req/s, 8% to 49% of paila 0.3.0's sends were late, and 1% of paila 0.1.0's. | Each colibri client held 100 requests, and colibri's client reads each of its slots at each event. | A run whose `-s` is 16 or less holds clients of 16 (decision 2 as amended on 2026-12-04), and colibri v0.26.3 reads a client's slots up to the last one held ([colibri#175](https://github.com/c4milo/colibri/issues/175)). After a change of colibri's client, compare the tool's own lateness with the release before. |
