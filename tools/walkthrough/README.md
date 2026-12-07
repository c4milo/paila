# Walkthrough

A video of paila's command line, about three minutes and a quarter long, 1920 by 1080 at 30 frames a second.
Each number, each line of output and each chart in it comes from a real run that the recorder
makes. [HyperFrames](https://github.com/heygen-com/hyperframes) 0.10.7 renders it.

```sh
python3 tools/walkthrough/walkthrough.py <paila> <stall_server> [--out <dir>]
```

The command runs each command of the session with the two programs, and writes what they printed
to [session.json](session.json). Then it draws that file into `<dir>/stall.svg`, and renders it
into `<dir>/walkthrough.mp4`. `<dir>` is `zig-out/walkthrough` when absent.

`stall.svg` is a still chart: the latency at each percentile of one run against a server that
stalls, timed from the plan and from the send. The repository's README opens on it, and the guide
shows it too. The README links the MP4. After a change to what the walkthrough shows, record and
render with `--out docs/media`, and commit `session.json` and the two files of `docs/media`.
HyperFrames renders about 22 MiB, and FFmpeg encodes the MP4 again at a quality that holds the
text, about 6 MiB. Build both programs with `zig build -Drelease` and `zig build stall-server
-Drelease`, then pass `zig-out/bin/paila` and `zig-out/bin/stall_server`.

- `--record-only` records, and renders nothing.
- `--render-only` draws and renders the `session.json` that is there, with no programs.
- `--render-only --snapshot 30,61.5` writes a PNG of each second named, in place of the video.
- `--stills-only` draws `stall.svg` from the `session.json` that is there, and renders nothing.

## The parts

| File | What it holds |
| --- | --- |
| [walkthrough.py](walkthrough.py) | The command line. |
| [record.py](record.py) | The servers and the runs of the session, and the checks of what it keeps. |
| [plan.py](plan.py) | The planned instants of each pattern, written again from `src/plan/pattern.zig`. |
| [chapters.py](chapters.py) | Each chapter's title, its seconds, its captions and the marks its pictures follow. |
| [render.py](render.py) | The page that HyperFrames renders, and the render. |
| [stills.py](stills.py) | The still chart, `stall.svg`. |
| [composition/](composition) | The page: its HTML, its CSS and its scripts. |
| [session.json](session.json) | The recorded session. |

## How the recorder works

- Each server starts on port 0. The recorder reads `listening on port <port>`, as
  `tools/run_check.sh` does, and stops each server when the session ends. The servers are
  `stall_server`, with no stall, with a stall of 50 ms or of 300 ms each second, with `--tls`,
  and held to core 0 by `taskset -c 0`, and `python3 tools/closing_server.py --silent`, which
  answers the first request that it reads and then none.
- One server stops as soon as it prints its port, so its port has no server. The video shows
  `kill %1` for that stop.
- Each command runs from the repository's root, with `paila` and `stall_server` on the PATH. So
  the text on screen is the command that ran. A command that ends with `; echo "exit $?"` runs
  under `sh -c`, and its output holds the exit status that the shell printed.
- A text run runs on a pseudo-terminal through `tools/tty_run.py`, with `NO_COLOR` unset and
  `TERM=xterm-256color`, as a person's terminal runs it. So paila writes its report in color
  and its live line itself (decision 29), and the run keeps its stdout and stderr as one stream.
  A JSON run keeps its JSON, and the histograms only where a chart reads them. The run of
  `--cpus` also keeps the lines of the JSON as paila wrote them.
- The run with `--progress live` keeps each frame of its live line apart from its report: paila
  draws each frame after `\r` and the escape that erases the line. The video plays the frames
  ten a second, as paila drew them.
- The composition draws paila's escape codes in xterm's 256 colors, and adds no color to
  paila's output. It colors each typed command, as a shell does, and each line of JSON.
- Each verdict card wants a run whose `limit` is `none`, `server` or `tool`. The recorder tries
  the commands of that card in turn. When none gives the verdict, it keeps the last run and says
  so on stderr. The card shows the verdict that the run wrote.
- The recorder refuses a JSON run where INV-1 does not hold, and a run whose output lacks the
  line that its step expects, as `errors timeout` or `exit 3`. It reads each output with its
  escape codes left out.
- The run gives no planned instant. So `plan.py` computes each instant from the run's flags, and
  the recorder refuses a plan whose count in each second differs from the run's `perSecond`.
- The random pattern passes `--seed` with `RANDOM_SEED` of `record.py`. The recorder refuses a
  run whose reported seed differs from the command's.

A recording takes about 55 s. The numbers depend on the machine and on what else runs on it, so
record on a quiet machine.

## The chapters

1. The plan: `start + i / rate`, a stall of the server, and the latency from the plan beside
   the latency from the send. The instants come from `-r` of the stall run and the stall from
   the server's command.
2. A first run: the live line of `--progress live`, then the report in color, with a note on each
   part.
3. A server that stalls: the text report of a run against `stall_server 50 1000` with
   `--warmup 1s`. Then the same command with `--format json`, drawn as its `perSecond`
   rows, its latency histogram beside the histogram from the send, and the latency at each
   percentile from the plan and from the send.
4. Which side was the limit: three runs whose verdicts are `none`, `server` and `tool`, with the
   two shares of decision 21 and their limits.
5. Four patterns of arrival: the planned instants of even, bursts, ramp and random, and the
   requests each run planned in each second.
6. Method, headers and body: `--header`, `--content-type` and `--body` against the route
   `/post`.
7. h11, h2, h2 over TLS, and h3: each against the route that answers its version alone, with
   `--http-version`.
8. gRPC calls: `--grpc` against the test server's `/grpc`, which answers grpc-status 0 in its
   trailers, and `/grpc-unavailable`, which answers 14 in its head alone (decision 31).
9. Where the workers run: `--cpus`, and the JSON's `environment`.
10. A worker that never sleeps: two runs at 400 req/s against a server held to core 0, the
    workers on two other cores, one by default and one with `--busy-poll` (decision 28), side
    by side with their lateness, their latency and their CPU.
11. When no answer comes: `-t 100ms` against a server that stops for 300 ms each second, with
    its `errors` and `connected` lines. Then three runs and their exit status: a value past its
    limits, a port with no server, and a server that answers once.

The closing card shows `paila --help` in two windows.

## When the command line changes

- A command of the session is a line of `RUNS` in `record.py`.
- A caption is a line of `chapters.py`.
- A note on a line of the report finds its line by its text with the escape codes left out, as
  `│ latency` or `LIMIT ·`, in `composition/scenes_story.js`, `scenes_stall.js`,
  `scenes_features.js`, `scenes_busy.js`, `scenes_grpc.js` and `scenes_answer.js`.

Then record and render again. The page draws each frame from the time alone, so HyperFrames may
render the frames in any order.

## What it needs

- Python 3, to record.
- Node 22 or later and `npx`, FFmpeg, and a Chrome that HyperFrames can start, to render.
- The network: `npx` fetches HyperFrames, and the page loads GSAP from cdn.jsdelivr.net and its
  fonts from Google Fonts.

HyperFrames runs with its telemetry off (`HYPERFRAMES_NO_TELEMETRY` and `DO_NOT_TRACK`) and
installs no skill (`HYPERFRAMES_SKIP_SKILLS`). A render of the 199 s video on 4 cores took
about 10 minutes.
