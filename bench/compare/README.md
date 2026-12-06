# Load tools compared

This folder answers one question: is paila faster and more accurate than the other HTTP load
tools? It runs paila and six other tools in turns against `stall_server`, on one machine, with one
layout, and writes one Markdown report. Each number of the report comes from that run.

The tools:

| Tool | Loop | Its command here | Its latency counts from |
| --- | --- | --- | --- |
| paila | open | `paila -r <rate> -d <s>s -c <n> --cpus <cores> --format json` | the plan, one plan for all connections |
| oha | open | `oha --no-tui -z <s>s -q <rate> --latency-correction -c <n> --output-format json` | the plan, one plan for all connections |
| wrk2 | open | `wrk2 -t <t> -c <n> -d <s>s -R <rate> --latency` | the plan of each connection, at the rate divided by the connections |
| k6 | open | `k6 run` of `k6_constant_rate.js`: the constant-arrival-rate executor, with `<n>` virtual users | the send |
| vegeta | open | `vegeta attack -rate=<rate>/1s -duration=<s>s -connections=<n> -max-connections=<n>` | the instant a worker takes the request |
| h2load | open | `h2load --h1 -c <n> -t <t> -D <s> --rps=<rate / n>` | the send |
| wrk | closed | `wrk -t <t> -c <n> -d <s>s --latency` | the send |

Each runs on `<n>` connections, 32 by default, over h11 in cleartext, with one request at a time
on a connection. `<cores>` is the tool's cores of the measure, and `<t>` their count.
`stall_server` holds 128 connections at most.

## The files

- `compare.sh` runs each measure and calls the scripts below.
- `run_timed.py` runs one tool and writes its wall time and its CPU time, user and system.
- `pcap_latency.py` reads a capture of the loopback and gives the wire's latency of each request.
- `arrivals.py` reads the arrivals that each server kept, and gives how late each request reached
  the servers. It also holds the rows of the report's section on them.
- `tool_output.py` reads each tool's own output and writes the record of one run.
- `report.py` writes the report from the records. `report_frame.py` holds its sections that hold
  no measure: the machine, the layout, the versions and the limits.
- `chart.py` draws the charts of the run from the same records (see "The charts"). `chart_svg.py`
  draws their parts, and `chart_test.py` holds their test.
- `source.sh` names the version and the commit of the paila checkout, for `source.txt`.
- `k6_constant_rate.js` is k6's script.

## The measures

### Accuracy against the wire

Each open-loop tool runs at each rate of `RATES` (1,000, 10,000 and 50,000 req/s), once against a
server with no stall and once against `stall_server 50 1000`. The second server stops for 50 ms
of each second, and it reads and answers nothing while it stops. tcpdump captures the server's port
on the loopback.

`pcap_latency.py` matches the requests and the responses of each TCP connection in order, since
they alternate when a connection holds one request at a time. Each request then has:

- **From the send:** the packet with the request's first byte, to the packet with the response's
  last byte.
- **From the plan:** the i-th request in the order of the sends is planned at the plan's start
  plus i / rate, and its latency runs from that instant to the response's last byte. The plan's
  start is the latest instant that puts no send before its planned instant. None of these tools
  sends early, so that is the tool's own start, or later by the least lateness of all its sends.
  paila's preamble, one request on each connection before the plan, counts in neither.
- **From the plan of each connection:** the same for each connection apart, at the rate divided
  by the connections. wrk2 plans this way, and h2load's `--rps` does too.
- **Late by:** the packet with the request's first byte, less the request's planned instant, from
  the one plan and from each connection's. `late.svg` draws it for the runs with no stall.

The report holds each tool's p50, p99 and p99.9 to the wire's from the same kind of origin. A tool
that counts from the send is held to the wire from the send. The table also gives the wire's p99.9
from the other origin. For a tool that counts from the send, that column holds each wait before a
send, which its own figure leaves out. A stall shows it most: the requests that a stall makes wait
then hold its 50 ms.

The first send as the plan's start was tried first and refused. In one run of paila at 1,000
req/s, on a virtual machine of 4 Xeon cores, the first planned request left about 240 µs later
than the others did. So every latency from the plan read that much too low, and the p50 read
below zero.

### CPU time a request

Each tool's user and system time, divided by the requests it completed. `run_timed.py` takes the
time from the kernel when the tool exits, so it holds each thread and each child of the tool. The
runs of this measure have no capture: a capture copies each packet in the kernel, on the core that
sends it, which adds to a tool's system time.

A paila worker polls its loop for the last 200 µs before each planned instant (decision 28 of
[docs/decisions.md](../../docs/decisions.md)). From 5,000 req/s a worker it never blocks, so its
cores read busy, and its time a request at that rate is mostly the poll. The report says so beside
the table.

wrk runs once a round as fast as it can, on the same connections. It plans nothing, and it shows
the least CPU time a request of a tool in C on epoll.

### The highest rate held

Each open-loop tool runs each rate of `CEILING_RATES`, from the lowest. A rate is held on two
conditions. The tool completes 99% of the requests that it offers, in the run's seconds or in its
own time if that is longer. Also, the p99 of its requests reaches the servers 20 ms late at most
("How late each tool sends, at the servers"). A tool that sends late and ends late so reaches a
lower rate. A round stops raising a tool's rate at the first rate that it does not complete. The
tool's rate held in that round is the highest rate that was complete and on time.

A round goes on past a run that was complete and late, since a tool's lateness need not rise with
its rate. h2load's p99 was 20 to 24 ms late at 1,000 and 2,000 req/s in two rounds of one run, and
10.3 ms at 90,000 in the third. In its 33 other runs at those rates, its p99 was 1 to 3 ms. The
report lists each late run below a rate that the same round held.

A run that is on time and not complete sent for a part of its seconds, and did not fall behind.
`compare.sh` keeps such a run as the measure `short`, which no ladder reads, and runs its rate
once more. The second run stands. wrk2 is the cause: its event loop waits up to 1 s when a timer
is due at the loop's first pass, and its stop instant does not move. A run of 10 s then sends for
9 s. The report names each such run, and the rate chart names its tool (decision 35 as amended).

The ladder does not stop when a tool's cores read full. A paila worker reads busy from 5,000
req/s, by decision 28, while it keeps its rate far above that
([docs/performance.md](../../docs/performance.md), "Pitfalls"). The report gives each tool's share
of its cores at the first rate that it does not hold, in the median round, as the rate chart
reads it.

One `stall_server` fills its core near 160,000 req/s over h11 (docs/performance.md,
"Baselines"). So the ceiling runs one server on each core of `CEILING_SERVER_CORES`, all on one
port, as `bench/ceiling.sh` does. The default is cores 0, 1 and 2, and the tool has core 3 alone
(`CEILING_TOOL_CORES`). With two servers and a tool on two cores, the servers were over 90% busy
at paila's and wrk2's first rate not held, so the ladder found the servers' limit. An open loop
does not complete 99% against servers that busy. Three servers hold about three times a tool's
rate on one core, so the ladder finds the tool's limit, as a rate for one core. Past what the
servers hold, the limit is theirs, and the column of the servers' cores says so.

The steps of `CEILING_RATES` are 10,000 req/s apart from 10,000 to 150,000. On two cores, k6 and
vegeta reached about 40,000 req/s at 50,000, and the ladder gave each 10,000. On one core, paila
and wrk2 each held 125,000 req/s and not 150,000, with no step between them. The steps at 2,000
and 5,000 are there since k6 on one core reached about 9,500 req/s at 10,000, and the ladder gave
it 1,000. Above 150,000 the steps are 25,000 or 50,000 req/s apart, for a faster runner (decision
35 as amended).

### How late each tool sends, at the servers

A count of completions does not show a tool that sends late in bursts and catches up before the
run ends. Such a tool completes a rate that it did not keep. The ceiling runs have no capture,
since a capture takes a core and loses packets at these rates. So each server keeps its own
record, and a rate is held only when the requests reach the servers on time.

`stall_server --arrivals <file>` keeps the instant and the connection of each request, when its
route starts, and writes them when `compare.sh` ends it. `arrivals.py` reads the files of a run's
servers, which share one clock. It gives each request's lateness with the definitions of
`pcap_latency.py`: from one plan, and from each connection's plan.

- The servers keep their arrivals in each ceiling run, and in each accuracy run with no stall. A
  stall holds a request before its route, so a stalled server's instants are not the tool's.
- An arrival is later than the send by the server's own wait. So this lateness reads a little
  high. The report holds it to the wire's lateness in the accuracy runs with no stall.
- A server keeps 4,000,000 arrivals. It counts each one past that, and a run with such a count has
  no lateness.
- A ceiling run is on time when its p99 lateness is 20 ms at most, by the tool's own kind of
  plan (`LATE_MOST` in `arrivals.py`). A ceiling run with no count of its lateness is not on time.
- The report gives each tool's p99 and worst lateness at the highest rate that it held. It also
  gives the highest rate that the tool holds with a limit of 1 ms and of 10 ms. Its notes name a
  first rate not held that was complete and late.

The limit is twice the coarsest timer of the tools (decision 35 as amended). h2load's p99 is near
10 ms late at each rate from 5,000 req/s, which reads as a send in ticks of 10 ms. So a limit of
10 ms gives h2load 2,000 req/s on its timer alone. The p99 of each other tool but paila is 1 to 2
ms late at a low rate, so a limit of 1 ms holds no tool but paila. In Compare run 47572465154, oha
completed 130,000 req/s on the x86-64 runner with a p99 of 49.5 ms late, and the limit gives it
100,000.

## The layout

- In the accuracy runs the server runs on core 0 (`SERVER_CORES`), tcpdump on core 1
  (`CAPTURE_CORE`) and each tool on cores 2 and 3 (`TOOL_CORES`).
- In the ceiling runs one server runs on each of cores 0, 1 and 2 (`CEILING_SERVER_CORES`), and
  each tool on core 3 (`CEILING_TOOL_CORES`). wrk runs there too.
- Each tool runs under `taskset`. wrk, wrk2 and h2load run one thread on each of their cores, and
  paila one worker on each, with `--cpus`. oha, k6 and vegeta take the cores that `taskset` gives
  them.
- Each run starts a new server, so each run's stall starts with it.
- Each round runs the tools in turns, and starts from the next tool each round.
- `machine.txt` names the CPUs that share each core, as `threads of each core: 0,2 1,3`. Where two
  CPUs share a core, give the servers and the tool no CPUs of one core, with `SERVER_CORES`,
  `CEILING_SERVER_CORES`, `TOOL_CORES` and `CEILING_TOOL_CORES`. A chart says so when the tool
  shares a core with a server.
- `machine.txt` names what runs the machine, as `virtualization: microsoft`, from
  `systemd-detect-virt`. Each run records its steal time: the CPU time that the hypervisor kept
  from the machine's CPUs while the tool ran, from the `cpu` line of `/proc/stat`. The report gives
  the sum of the runs and the run with the most. A hypervisor that reports no steal time reads as
  none.
- Each tool runs on the same 32 connections, with one request at a time, so that each tool loads
  the server in one way. k6 and vegeta can open more connections, and this folder does not
  measure that.
- Each run lasts 10 s. wrk2 calibrates 10 s after its start, and 5 ms later for each connection of
  a thread, and then empties its latency histogram. So a run of 10 s keeps each latency of wrk2,
  and a longer run keeps only those after the calibration.

## The charts

`chart.py <out-dir> [<charts-dir>]` draws four charts into `<out-dir>/charts`, and `compare.sh`
runs it last:

- `accuracy.svg`: with each stall of the server, each open-loop tool's reported p99 and p99.9,
  divided by the wire's from the tool's plan. The axis is logarithmic, from 0.001× to 10×. At 1×
  the tool reports the wait of a request from its planned instant, and left of 1× it leaves a
  wait out. Each row names what the tool's latency counts from. A `†` marks a run in which the
  tool sent under 99% of its plan, so the wire's latency from the plan reads too high. The chart
  leaves out the runs with no stall, which `late.svg` shows.
- `late.svg`: with no stall, how late each open-loop tool sends. Each dot is the p99 of the time
  from a request's planned instant to its first byte on the wire, and its label adds the worst
  send of all rounds. The server answers in under a millisecond in these runs, so a late send is
  the tool's own. The plan is the one that the tool keeps: each connection's for wrk2 and h2load.
  The axis is logarithmic, from 1 µs to 10 s, and a value on it is a dot on a thin line, since
  the axis has no zero for a bar to start from.
- `cpu.svg`: the cores that each open-loop tool keeps busy, its user and system time over its wall
  time, at the rates of the ceiling that are 1 or 5 times a power of ten. paila's row reads near
  full from 10,000 req/s, since its workers poll. A bar reads `not held` at a rate past the tool's
  highest rate held.
- `rate.svg`: each open-loop tool's highest rate held, the highest first. Each bar is the median
  round, and each dot is one round. A round that held no rate counts as 0. The light part of a bar
  runs to the rate that the tool reached at its first rate not held, since the ladder's step hides
  what lies between. A dot past a bar's end stays on a thin line from it. Each rate reads also as
  a share of the rate that wrk reached with a closed loop in the same run, on the same cores,
  which takes the runner's speed out of the comparison. wrk keeps no plan, so its rate is what a
  tool reaches there with no plan to keep. The chart says so, or that wrk filled the servers'
  cores, and then its rate is the servers' limit. A `≥` marks a tool that held the ladder's top,
  and a `*` a tool whose first rate not held filled the servers' cores. A `‡` marks a tool whose
  first rate not held was complete, and more than 20 ms late at the servers. A line names each
  tool that ran a rate once more. The title names the tool's cores.

The series of a chart are rates. A rate has an order, so the series take one hue from light to
dark, 5 at most. Each chart names what each run holds: its seconds, its connections, and the
tool's and the servers' cores in the runs that it draws. A runner with a long name takes a line
of its own, so that no line runs past the chart's edge.

Each chart says to read the order of the tools, since a runner is no named machine. So the
accuracy chart gives a ratio, the CPU chart cores and the rate chart a share. `late.svg` alone
gives a time. Its tools differ by a factor of 100 and more, which no runner's speed changes. The
first line under each title names paila's version and commit, as
`paila v0.3.2, commit 8c167f9`, from `source.txt`. A run past a tag names the tag and the count of
commits after it, as `paila v0.3.2+4, commit 1a2b3c4`. A chart exits when `source.txt` names no
version of that form. `python3 bench/compare/chart.py --test` checks the charts on synthetic
records, and `zig build test` runs it.

## Run it here

Build paila and the test server, then run the script from the repository's root:

```sh
zig build -Drelease install stall-server
bench/compare/compare.sh /tmp/compare-out
```

The script needs bash, python3, `taskset` and `timeout`, and a machine of 4 cores at least. The
accuracy measure needs tcpdump, run as root or through `sudo -n`. On Ubuntu, tcpdump's AppArmor
profile writes no capture under a hidden folder of the home folder, so name an output folder
elsewhere.

A tool whose program it does not find is left out and named in the report. Each variable below
names a program or a setting, with its default:

| Variable | Default |
| --- | --- |
| `PAILA`, `STALL_SERVER` | `zig-out/bin/paila`, `zig-out/bin/stall_server` |
| `OHA`, `WRK2`, `K6`, `VEGETA`, `H2LOAD`, `WRK`, `TCPDUMP` | the name of each, on the path |
| `TOOLS` | `paila oha wrk2 k6 vegeta h2load wrk` |
| `MEASURES` | `accuracy ceiling` |
| `RATES` | `1000 10000 50000` |
| `STALLS` | `none 50/1000`: a stall in ms and its period in ms |
| `CEILING_RATES` | `1000 2000 5000 10000 20000 30000 40000 50000 60000 70000 80000 90000 100000 110000 120000 130000 140000 150000 175000 200000 250000 275000 300000 325000 350000 400000` |
| `RUN_SECONDS`, `CONNECTIONS`, `ROUNDS` | `10`, `32`, `1` |
| `SERVER_CORES`, `CAPTURE_CORE`, `TOOL_CORES` | `0`, `1`, `2,3` |
| `CEILING_SERVER_CORES`, `CEILING_TOOL_CORES` | `0,1,2`, `3` |
| `KEEP_RAW` | `0`; `1` keeps each capture and each tool's file of requests |

A short check that the scripts work, of about a minute:

```sh
TOOLS="paila wrk" RATES=1000 CEILING_RATES="1000 10000" RUN_SECONDS=3 \
  bench/compare/compare.sh /tmp/compare-smoke
```

The output folder holds `report.md`, `charts/`, `machine.txt`, `settings.env`, `source.txt`,
`versions.txt`, `missing.txt`, and a folder of each run under `runs/`. A run's folder holds the
tool's output, its `cpu.json`, its `run.json`, its `result.json` and, with a capture, its
`wire.json`. `report.py <out-dir> <report.md>` writes the report again from them, and `chart.py
<out-dir>` the charts.

## Run it on GitHub's runners

The workflow `Compare`, `.github/workflows/compare.yml`, runs `compare.sh` on `ubuntu-24.04`, an
x86-64 runner, and on `ubuntu-24.04-arm`, an arm64 one. A person starts it from the Actions tab,
and its inputs set the rates, the stalls, the seconds, the connections, the rounds, the tools and
the server's cores. Each job installs each tool at a pinned version, checked by its SHA-256 or by
its commit, and keeps its output folder, the charts included, as the artifact `compare-<machine>`.
Its report is also the job's summary. A tool whose install fails is left out of the job's report
and named in it. With the input `publish`, once both jobs passed, the job `charts` writes both
runners' charts as the one commit of the branch `charts`, as `<chart>-<machine>.svg`, and the
README shows the arm64 ones from it. That job alone may write to the repository.

GitHub's hosted runners are neither quiet nor the same machine from one run to the next. So a
report gives each tool's order on that runner, and no document quotes its numbers as a tool's
speed.

## The limits

- The wire's instants are those of tcpdump's tap on the loopback. A tool's own clock reads later on
  a response and earlier on a send. So a tool that counts from the same origin should report a
  little more than the wire, and never less.
- The capture adds a copy of each packet in the kernel, and the instants of the capture core's
  wakes. The accuracy runs are slower than the others for this reason.
- tcpdump loses the packets of the kernel's last block when it stops, and the kernel hands a block
  over after 1 s at most. So `compare.sh` waits 1.5 s after a run before it stops tcpdump. The
  report names a run whose capture dropped packets.
- The wire matches h11 alone, with one request at a time on a connection. It matches no pipeline,
  no h2 and no h3.
- A tool that drops a request, as k6 does when every virtual user is busy, sends fewer requests
  than its plan. The i-th send is then not the i-th planned request, and the wire's latency from
  the plan reads too high. The report names such a run.
- vegeta counts from the instant a worker takes a request. That is after its pacer's own delay and
  before the wait for a free connection, so neither origin of the wire is its own. The report holds
  it to the wire from the plan.
- wrk2 resets its latency 10 s after each thread starts, as its calibration. A run of 10 s or less
  keeps every request. A longer run keeps the requests after the first 10 s alone, and the wire
  keeps them all.
- A run is one sample. Two runs of one build on the filter's machine differ by 2% to 4% in CPU
  time a request, and by far more past the p50 (docs/performance.md, "The admission rule"). Use
  `ROUNDS` of 3 or more, and read the range.
