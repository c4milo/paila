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
bench/filter.sh zig-out/bin/paila zig-out/bin/stall_server 100000 32 4 h2 "--http2 -p 16"

zig build -Drelease -Dcpu=x86_64_v3 --prefix /tmp/paila-v3
zig cc -O2 -o /tmp/no_uring bench/no_uring.c
/tmp/no_uring valgrind --tool=callgrind /tmp/paila-v3/bin/paila -q 1000 -z 4s -c 16 <url>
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
| h11, a pipeline of 16 | no pipeline | 500,000 req/s |
| h2 in cleartext | 160,000 req/s, and 198,128 of 200,000 | 500,000 req/s |
| h2 over TLS | 160,000 req/s, and 229,399 of 240,000 | 320,000 req/s |
| h3 | not built with h3 here | 160,000 req/s, where the server's core fills |

## Pitfalls

| Symptom | Cause | Rule |
| --- | --- | --- |
| Half of the tool's instructions were in `memset`. | On Linux a Zig 0.16 program runs compiler_rt's `memset`, one byte a step. | A program exports `stdx.platform.memset` from its root, as `paila.zig` and `stall_server.zig` do. |
| 22,500 instructions a request filled a buffer that nothing read. | `slot.* = .{ ..., .body = undefined }` fills the 16 KiB body with 0xAA in a safe build. | On a hot path, assign the small fields one by one. |
| A change of the worker's data moved no number. | Lists in place of scans over each connection, and the bodies out of the slots: the scans were never a cost. | Count before a change. This one was removed. |
| Each worker's CPU share is near 1 well below the top rate. | A worker with a send to hand over does not block (decision 5). | Read the send lateness, and not the share, for the tool's limit ([design §16](design.md#16-rulings-and-open-questions) question 10). |
| The server's core is three times busier under the tool than under oha at one rate. | The tool sends each request at its planned instant, in a read of its own. oha sends in groups. | Compare a server's limit under one tool alone. |
| A run failed check 2's times under `zig build test`. | A module compiled on the same cores. | The protocol checks run after each other step. |
