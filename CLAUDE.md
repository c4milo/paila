# paila rules

paila is an open-loop HTTP load generator in Zig 0.16, on colibri's client and Rotor's loop. It
is the instrument of colibri's latency benchmark. Home: github.com/c4milo/paila.

It keeps the conventions of colibri, Rotor and pepegrillo. Read their `CLAUDE.md` before a change
to how paila uses them.

## Read before changing behaviour

- `docs/design.md`: what the tool measures, the module graph, the command line, the output, the
  named limits and the numbered build plan. Cite sections by number ("design §7").
- `docs/decisions.md`: numbered decisions, each with what it beat. An entry marked **owner** waits
  for a ruling.
- pepegrillo's `docs/performance/`, before a change that claims a speed, and then
  `docs/performance.md`, paila's appendix to it: the instruments, the admission rule, what a
  request costs, the baselines and the pitfalls.

If you are about to do something a document refused, say so and stop. Do not reverse it in code.

## Non-negotiables

1. **The plan never moves.** Request `i` has the planned instant
   `start_ns + i * 10^9 / rate`. No event of a run changes it, and each latency counts from it.
2. **Nothing is skipped silently.** Each planned request ends answered, failed, refused or
   unanswered, and the output counts each (design §2, INV-1).
3. **An instant is a value.** `histogram`, `plan`, `arguments`, `urls`, `verdict` and `report`
   read no clock, make no system call and allocate nothing. A worker takes each instant from its
   loop, and reads the loop's clock again after a tick that returned events, for the end of each
   response (decision 36). The `determinism` lint rule names the files that may read a clock or a
   random source: three read a clock, and one holds the entropy of the TLS sessions.
4. **No allocation after the start.** The main thread maps each worker's memory once. The
   `heap` lint rule names the one file that maps.
5. **Workers share nothing.** A worker owns its loop, its connections, its queue and its
   histograms. The main thread only loads a worker's counters.
6. **colibri's public API alone.** paila imports the module `colibri` of a release, by URL and
   hash. It never reaches into colibri's source. When paila needs what colibri lacks, open an
   issue on colibri and stop.
7. **TigerStyle.** Every loop bounded. Every limit a named constant in its module's
   `constants.zig`, with a doc comment. About two assertions a function, for programmer error
   only. Bad input returns an error value.

## Tests are proved by mutation

A test must fail when the code it covers is broken. When you add a check, break it on purpose and
confirm a test fails. Report `CAUGHT` or `NOT CAUGHT` for each mutation in the commit body. A
`NOT CAUGHT` means a test is missing; write it. Measure a mutation against `zig build
test-<module>`.

## Conventions

- Zig 0.16. One program, `paila`, and a test-only `stall_server`.
- **Use the standard term.** Before you name a thing, look up its term in the kernel, an RFC,
  PostgreSQL or nginx: `idle_timeout_ns`, and not `silence_ns`. Make up a word only when no term
  exists. The lint rule `standard-terms` refuses the words that it knows, and a review asks about
  each new name.
- Names spell words out. One-letter names only for loop indices. `_ns` is nanoseconds, `_len`
  and `_bytes` count bytes, `_max` names a limit.
- Functions stay at cognitive complexity 15 or less, `test` blocks included. Split the function;
  never raise the threshold.
- A hand-written file stays at or under 500 lines, its tests included. Split the file, and name
  each piece after the file it came from.
- Tests belong in the file they test.
- A global of a struct type states its alignment: `var x: T align(@alignOf(T)) = undefined;`.
- Write prose in active voice with plain words: short sentences, one idea each, no metaphors.
  Say **bytes**. A number that was recalled and not measured says so.
- Every Markdown file renders on GitHub as written: real list markers, fenced code blocks with a
  language, pipes in a table cell escaped as `\|`.
- Every GitHub issue reference carries its full URL.

### Commits

- A Conventional Commit: `type(scope): description`. Types: `feat`, `fix`, `docs`, `test`,
  `refactor`, `perf`, `build`, `ci`, `chore`. Scopes: `histogram`, `plan`, `arguments`, `urls`,
  `verdict`, `report`, `worker`, `paila`, `tools`.
- The description is imperative, lowercase, with no final period. The subject stays at or under
  72 columns. The body says why, in at most 4 paragraphs and 150 words, lines at or under 100
  columns.
- Stage by explicit path. Never `git add -A` or `git add .`.
- Camilo Aguilar is the author and the committer of every commit. A session holds no key of the
  owner's, so it signs no commit.
- A commit message and a pull request description name no AI tool. They carry no
  `Co-Authored-By` trailer for one, no `Claude-Session` trailer and no "Generated with" line.
- Each commit goes to `main` (the owner's ruling of 2026-12-01).

## Layout

- `build.zig` stays short. `build/modules.zig` declares each module with its imports, and
  `build/lint.zig` makes the lint steps.
- `src/<module>/` is one Zig module, whose root is `src/<module>/<module>.zig`. The program's
  module, `paila`, is the one exception: its root is `src/main.zig`, and its files sit beside it
  in `src/` (the owner's ruling of 2026-12-02). Design §4 is the
  graph. A module can `@import` only what the build gives it.
- Each module owns its `constants.zig`.
- `tools/` holds paila's configuration of pepegrillo's lint, complexity score and commit linter,
  and the protocol checks with their test-only server and its TLS identity. The program never
  links it.
- `docs/` is the design set, and `docs/guide.md` the reference that the README links: how paila
  measures, the examples, the report, the flags and the limits. `docs/media/` holds the
  walkthrough's MP4 and its still chart `stall.svg`, which the README and the guide show and
  `tools/walkthrough/` writes.
  The lint skips it.
- `bench/` holds the filter of docs/performance.md: `filter.sh`, `ceiling.sh`, which runs
  several test servers on one port, `h3_full.sh`, which loads h3 with requests that fill a
  datagram, and `no_uring.c`, which runs the program on epoll for callgrind. No check runs them.
- `bench/ceiling_ladder.sh` and `bench/ceiling_ladder_report.py` measure check 4 of design §14,
  the tool's ceiling, against two test servers on one port. `.github/workflows/ceiling.yml` runs
  them on two `ubuntu-24.04-arm` runners when a person starts it.
- `bench/compare/` runs paila beside oha, wrk2, k6, vegeta, h2load and wrk, and holds each one's
  latency to a capture of the loopback. `.github/workflows/compare.yml` runs it on GitHub's
  x86-64 and arm64 runners when a person starts it.

## Ask before

- Changing a named limit, the command line, or a member of the JSON.
- Adding a dependency. paila has four: colibri, stdx at the commit colibri pins, Rotor at the
  commit colibri pins, and cocuyo, which resolves a URL's host name (decision 19). pepegrillo is
  tooling.
- Weakening an assertion or a check to make a test pass.
- Adding a module or an edge to the module graph.

## Commands

Change this section when a step adds or renames a command.

- Build: `zig build`. `-Drelease` builds ReleaseSafe; assertions stay on.
- Test: `zig build test` runs the lint, the format check, the hook check, each module's tests,
  the tools' own tests, the charts' and the arrivals' tests, and last the five protocol checks. `zig build test-<module>` and `zig
  build test-tools` run one target alone.
- Protocol checks: `zig build h11-check`, `h2-check`, `h11-tls-check`, `h2-tls-check` and
  `h3-check` build the program and `tools/stall_server.zig`, a test-only server on colibri's
  own loop, and run
  `tools/run_check.sh <paila> <stall_server> <protocol>`. The script runs the program over that
  protocol against the server and holds each run's JSON to `tools/run_check.py`: INV-1, each
  end of a request, the version spoken, a request with a method, headers and a body (decision
  24), and check 2 of design §14. Each answered run also holds each response's end to 1 µs or
  more after its send instant, and a run at 64,000 req/s on 64 connections holds the same
  (`tools/run_check_floor.sh`). Over TLS and h3 the server holds
  the test-only identity of `tools/testdata/tls/`, and the script runs the checks of the trust.
  Over h3 on Linux it also reads the kernel's UDP and ECN counters around two runs (decision 20).
  Over h11 in cleartext it runs against `tools/closing_server.py`, which closes each connection
  after 50 responses (decision 26), and runs the program on a pseudo-terminal through
  `tools/tty_run.py`, whose output must hold color and the live line or not (decision 29).
  It also runs a server with `--arrivals <file>`, ends it with SIGTERM, and holds the file of
  arrivals to the run through `tools/run_check_arrivals.py`.
  It needs bash and python3, binds ports that the system chooses, and takes about 30 s for each
  protocol. Each check runs after the one before it, and under `zig build test` after each
  other step, since check 2 holds a run to times. Measure a mutation of `src/worker` or
  the program's files in `src/` against the check of its protocol, or run the script on the installed programs.
  `zig build h11-check -Drelease` holds a rule that a Debug build's own slow sends cannot meet:
  a low rate's sends leave on time (decision 28). Measure a mutation of the worker's wait
  against it. `zig build stall-server` installs the server.
- Run: `zig build -Drelease` installs `zig-out/bin/paila`. A number comes from a `-Drelease`
  build alone, with the machine written beside it. The report names its build and its machine,
  and a build with no `-Drelease` says so on stderr first (decision 22).
- Lint: `zig build lint` scores cognitive complexity over `build.zig`, `build`, `src` and
  `tools`, then runs the rules of `tools/lint.zig`, each one pepegrillo's: heap, determinism,
  unbounded-loop, relative-import, markdown, file-length, magic-numbers, static-alignment,
  global-state, defer-order, unreleased-acquire, undefined-fill, denied-words,
  kept-options-pointer, type-function-suffix, slow-std and
  standard-terms. file-length reads the Python, shell and walkthrough page of `tools/` too. A
  canary tree in `build/lint.zig` proves that each rule runs.
- Format: `zig build fmt`, or `zig fmt build.zig build src tools` to rewrite.
- Comparison: `bench/compare/compare.sh <out-dir>` runs each tool it finds in turns against
  `stall_server` over h11, with tcpdump as root, and writes `<out-dir>/report.md`: each tool's
  latency against the wire's, its CPU time a request, and the highest rate it holds. Its
  README names its settings and its limits. The workflow `Compare` runs it on the runners, and
  `gh api -X POST repos/c4milo/paila/actions/workflows/compare.yml/dispatches -f ref=main`
  starts it. A runner is no named machine, so no document quotes its numbers as a speed.
- Comparison charts: `python3 bench/compare/chart.py <out-dir> [<charts-dir>]` draws
  `accuracy.svg`, `cpu.svg` and `rate.svg` from a comparison's records, and `compare.sh` runs it
  last. The first line under each title names paila's version and commit from `source.txt`, as
  `paila v0.3.2, commit 8c167f9`, and a chart with none exits. The input `publish` of `Compare`
  writes both runners' charts to the branch `charts`, which the README shows (decision 35).
  `python3 bench/compare/chart.py --test` checks them, and `zig build test-charts` runs it.
- Comparison arrivals: `stall_server --arrivals <file>` keeps each request's instant and
  connection, and `python3 bench/compare/arrivals.py <run-dir> --rate <rate>` gives how late each
  request reached a run's servers. `compare.sh` runs both. A ceiling run holds its rate only
  when it is complete and its p99 lateness there is `LATE_MOST` at most, 20 ms by decision 35.
  A ceiling run that is on time and not complete stays as the measure `short`, and its rate runs
  once more. A round stops at the first rate that a tool does not complete, and goes on past a late
  run.
  `python3 bench/compare/arrivals.py --test` checks the script and the rule, and `zig build
  test-arrivals` runs it.
- Ceiling: `bench/ceiling_ladder.sh <out-dir>` starts a `stall_server` on each core of
  `SERVER_CORES`, all on one port, and loads them at each rate of `RATES` over each protocol of
  `PROTOCOLS`, from the cores of `TOOL_CORES`. `python3 bench/ceiling_ladder_report.py <out-dir>
  <report.md>` writes check 4's report, and `--test` checks the report's rule. The workflow
  `Ceiling` runs both on two `ubuntu-24.04-arm` runners, the judge's runner, and `gh api -X POST
  repos/c4milo/paila/actions/workflows/ceiling.yml/dispatches -f ref=main` starts it.
- Report: `python3 tools/report_json_check.py src/report/testdata/result.json` reads the JSON
  of the report's fixed result as colibri's `bench/report_latency.py` reads oha's. `zig build
  test-report` holds the writers to the same bytes.
- Commit messages: `zig build hooks` once after cloning points `core.hooksPath` at `.githooks`;
  `zig build lint-commits` checks `origin/main..HEAD`. `.githooks/pre-push` is a copy of
  pepegrillo's hook, and `zig build test` fails when the two differ. Before a push, the hook also
  runs `zig build pre-push`: the format check and the lint.
- README: `python3 tools/readme_check.py` builds the program as the README's Install does,
  starts the servers that the guide starts, and runs each command of each `sh` block of README.md
  and docs/guide.md, with the test servers' ports and shorter times. Each command must be in its
  table, which says how the check runs it, so a command either file gains runs before it lands. It
  then holds the guide's sample report and JSON example to a run, and each exit status of its
  table. Keep the README short: a detail goes in the guide.
  It needs python3 and jq, and takes a few minutes past the build.
- CI: `.github/workflows/ci.yml` runs `zig build test` and `zig build h11-check -Drelease` on
  GitHub's x86-64 and arm64 Linux runners, on each push to main and each pull request to main,
  and the README check on x86-64 with no cache, as after a clone. A pull request also runs `zig
  build lint-commits`. A new check joins `zig build test`, or the README check for a command of
  the README, and never the workflow file.
- Packages: the first build fetches colibri, stdx, Rotor, cocuyo and pepegrillo into
  `zig-pkg/`. A bump is `zig fetch --save=<name> git+https://github.com/c4milo/<name>#<commit>`;
  keep `.lazy = true` on pepegrillo, and copy its new hook.

## Where the work stands

Progress is not tracked here. Design §13 records each step's check as the step meets it, and
design §16 holds the rulings and the open questions.
