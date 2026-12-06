#!/usr/bin/env python3
"""arrivals.py: how late each request of a run reached the servers, with no capture.

Each `stall_server --arrivals <file>` of a run writes the instant and the connection of each
request that it answers: two u64, the count of arrivals and the count it did not keep, and then
two u64 for each arrival, its instant in nanoseconds and its connection. Each number has the
machine's byte order. The servers of a run read one clock, so their instants compare.

The lateness has the definitions of pcap_latency.py, from the instant a server's route starts
and not from the wire:

- From one plan: the i-th request in the order of the arrivals is planned at the plan's start
  plus i / rate. The first `--skip` requests, which a tool sends before its plan, do not count.
- From the plan of each connection: the k-th request of a connection is planned at that
  connection's start plus k / (rate / connections).
- A plan's start is the latest instant that puts no arrival before its planned instant.

An instant here is later than the wire's by the server's own wait, so the lateness reads a little
high, and far too high when a server stalls or is full. A server that did not keep an arrival
gives no lateness: the i-th arrival is then not the i-th request.

    arrivals.py <run-dir> --rate <rate> [--skip <requests>]    writes <run-dir>/arrivals.json
    arrivals.py --test

It also holds the rows of report.py's section on the arrivals, from the records of the runs.

It needs python3 alone.
"""

import argparse
import array
import glob
import json
import math
import os
import statistics
import struct
import sys
import tempfile

import pcap_latency

COUNTS = struct.Struct("=QQ")
NUMBER_BYTES = 8
NUMBERS_OF_ARRIVAL = 2


def read_file(path):
    """The instants and the connections of one server's file, and the count it did not keep."""
    with open(path, "rb") as file:
        data = file.read()
    if len(data) < COUNTS.size:
        raise ValueError(f"{path} holds no counts: its server did not write it")
    kept, lost = COUNTS.unpack_from(data)
    if len(data) != COUNTS.size + kept * NUMBERS_OF_ARRIVAL * NUMBER_BYTES:
        raise ValueError(f"{path} holds {len(data)} bytes, and its count names {kept} arrivals")
    numbers = array.array("Q")
    assert numbers.itemsize == NUMBER_BYTES
    numbers.frombytes(data[COUNTS.size :])
    return numbers[0::NUMBERS_OF_ARRIVAL], numbers[1::NUMBERS_OF_ARRIVAL], lost


def read_run(paths):
    """Each arrival of a run's servers in the order of the instants, as pcap_latency's exchange
    with no response, and the count that the servers did not keep."""
    arrivals, lost = [], 0
    for server, path in enumerate(paths):
        instants, connections, lost_here = read_file(path)
        lost += lost_here
        arrivals.extend((instant, None, (server, connection), 0, 0) for instant, connection in zip(instants, connections, strict=True))
    arrivals.sort(key=lambda arrival: arrival[0])
    return arrivals, lost


def summarize(arrivals, lost, servers, rate, skip):
    """The counts of a run's arrivals, and the lateness from both plans when the servers kept each."""
    planned = arrivals[skip:]
    summary = {
        "servers": servers,
        "arrivals": len(arrivals),
        "lost": lost,
        "skipped": min(skip, len(arrivals)),
        "requests": len(planned),
        "connections": len({arrival[2] for arrival in planned}),
        "rate": rate,
        "lateness": None,
        "connectionLateness": None,
    }
    if lost or not planned or rate <= 0:
        return summary
    lateness = []
    pcap_latency.plan_latencies(planned, pcap_latency.NANOSECONDS, rate, lateness, [])
    summary["lateness"] = pcap_latency.percentiles(lateness)
    lateness = []
    pcap_latency.connection_plan_latencies(planned, rate, lateness, [])
    summary["connectionLateness"] = pcap_latency.percentiles(lateness)
    return summary


# The lateness from a tool's own kind of plan, by the record's `wirePlanKey`.
LATE_KEYS = {"fromPlan": "lateness", "fromConnectionPlan": "connectionLateness"}
# A ceiling run holds its rate only when the p99 of its requests reaches the servers this many
# seconds late at most, by the tool's own kind of plan (decision 35 as amended).
LATE_MOST = 20e-3
# The lower limits that the ceiling's table tries in its place, in seconds.
LIMITS = (1e-3, 10e-3)


def late(record, name, source="arrivals"):
    """A percentile of how late a run's requests were, from the tool's own kind of plan: at the
    servers, or at the capture with the source `wire`. None when the run has no such count."""
    counts = record.get(source)
    if not counts:
        return None
    return (counts.get(LATE_KEYS[record["wirePlanKey"]]) or {}).get(name)


def on_time(record):
    """Whether a ceiling run's requests reached the servers on time. A run of another measure has
    no such rule, and a ceiling run with no count of its lateness is not on time."""
    if record["measure"] != "ceiling":
        return True
    p99 = late(record, "p99")
    return p99 is not None and p99 <= LATE_MOST


def short_run(record):
    """Whether a ceiling run sent for a part of its seconds: it is on time and not complete. wrk2
    does so when its loop waits 1 s at its start (decision 35 as amended)."""
    return record["measure"] == "ceiling" and not record.get("complete") and on_time(record)


def late_run(record):
    """Whether a ceiling run was complete and late. The ladder goes on past such a run."""
    p99 = late(record, "p99")
    return record["measure"] == "ceiling" and bool(record.get("complete")) and p99 is not None and p99 > LATE_MOST


def late_note(record, format_time):
    """Why a run that completed its rate did not hold it, for the report's notes."""
    p99 = late(record, "p99")
    if p99 is None:
        return "complete, with no count of its lateness"
    return f"complete, and its p99 was {format_time(p99)} late"


def median(values):
    values = [value for value in values if value is not None]
    return statistics.median(values) if values else None


def calibration_rows(records):
    """For each tool and rate of the accuracy runs with no stall, in the order of the first runs:
    the tool, the rate, and the median p99 late at the wire and at the servers."""
    groups = {}
    for record in records:
        if record["measure"] == "accuracy" and record["stall"] == "none" and record.get("arrivals"):
            groups.setdefault((record["tool"], record["rate"]), []).append(record)
    return [
        (tool, rate, median([late(record, "p99", "wire") for record in runs]), median([late(record, "p99") for record in runs]))
        for (tool, rate), runs in groups.items()
    ]


def held_under(records, limit):
    """The low median of the rounds' highest rate that a tool held with a p99 late of `limit` at
    most at the servers, or None. A late rate below it does not count, as in the ladder."""
    by_round = {}
    for record in records:
        by_round.setdefault(record["round"], []).append(record)
    rates = []
    for _, runs in sorted(by_round.items()):
        under = [record["rate"] for record in runs if record.get("held") and (late(record, "p99") or math.inf) <= limit]
        rates.append(max(under, default=0))
    return statistics.median_low(rates or [0]) or None


def late_at(records, rate):
    """At one rate: the median over the rounds of the p99 late at the servers, and the worst
    arrival of each round."""
    runs = [record for record in records if record["rate"] == rate]
    worst = [late(record, "max") for record in runs]
    return median([late(record, "p99") for record in runs]), max((value for value in worst if value is not None), default=None)


def write_file(path, arrivals, lost=0):
    """A server's file, for the test: `arrivals` holds (instant, connection)."""
    with open(path, "wb") as file:
        file.write(COUNTS.pack(len(arrivals), lost))
        for instant, connection in arrivals:
            file.write(COUNTS.pack(instant, connection))


def test():
    period = 1_000_000  # 1,000 req/s
    with tempfile.TemporaryDirectory() as folder:
        # Two servers. Requests 0 to 9 are on time but request 6, which is 300 µs late. Request i
        # is on connection i % 2 of server i % 2, so each connection's plan is 500 req/s.
        late = {6: 300_000}
        sends = [(5_000 + index * period + late.get(index, 0), index % 2) for index in range(10)]
        paths = [os.path.join(folder, f"arrivals-{server}.bin") for server in range(2)]
        for server, path in enumerate(paths):
            write_file(path, [(instant, 7) for instant, connection in sends if connection == server])
        arrivals, lost = read_run(paths)
        assert [arrival[0] for arrival in arrivals] == [instant for instant, _ in sends], arrivals
        assert {arrival[2] for arrival in arrivals} == {(0, 7), (1, 7)}, "one connection of each server"
        summary = summarize(arrivals, lost, 2, 1000, 0)
        assert (summary["arrivals"], summary["requests"], summary["connections"], summary["lost"]) == (10, 10, 2, 0), summary
        assert summary["lateness"]["max"] == 300e-6 and summary["lateness"]["p50"] == 0.0, summary["lateness"]
        assert summary["connectionLateness"]["max"] == 300e-6, summary["connectionLateness"]
        # A tool that starts one connection 400 µs after the other is late by one plan, and on
        # time by each connection's plan.
        shifted = [(5_000 + index * period + (400_000 if index % 2 else 0), index % 2) for index in range(10)]
        for server, path in enumerate(paths):
            write_file(path, [(instant, 7) for instant, connection in shifted if connection == server])
        summary = summarize(*read_run(paths), 2, 1000, 0)
        assert summary["lateness"]["max"] == 400e-6 and summary["connectionLateness"]["max"] == 0.0, summary
        # The first requests of a tool before its plan do not count: here two, 1 s before.
        for server, path in enumerate(paths):
            early = [(1_000 + server, 7)]
            write_file(path, early + [(10**9 + instant, 7) for instant, connection in sends if connection == server])
        summary = summarize(*read_run(paths), 2, 1000, 2)
        assert (summary["skipped"], summary["requests"], summary["lateness"]["max"]) == (2, 10, 300e-6), summary
        assert summarize(*read_run(paths), 2, 1000, 0)["lateness"]["max"] > 0.9, "with no skip the plan starts 1 s early"
        # A server that did not keep an arrival gives counts and no lateness, and so does no rate.
        write_file(paths[0], [(5_000, 7)], lost=3)
        summary = summarize(*read_run(paths), 2, 1000, 0)
        assert summary["lost"] == 3 and summary["lateness"] is None and summary["connectionLateness"] is None, summary
        write_file(paths[0], [(5_000, 7)])
        assert summarize(*read_run(paths), 2, 0, 0)["lateness"] is None, "a closed loop has no plan"
        # A file that its server did not finish is refused.
        with open(paths[0], "ab") as file:
            file.write(b"\0" * NUMBER_BYTES)
        try:
            read_run(paths)
        except ValueError as error:
            assert "its count names 1 arrivals" in str(error), error
        else:
            raise AssertionError("a file with half an arrival was read")
    test_rows()
    test_rule()
    test_verdict()
    test_wired()
    print("arrivals.py: ok")
    return 0


def run_record(measure, rate, round_number, p99, held=True, key="fromPlan", wire=None, worst=None):
    """A run's record, for the test, with a p99 late at the servers and one at the wire."""
    name, other = ("lateness", "connectionLateness") if key == "fromPlan" else ("connectionLateness", "lateness")
    record = {"measure": measure, "tool": "tool", "rate": rate, "stall": "none", "round": round_number, "held": held, "wirePlanKey": key}
    record["arrivals"] = None if p99 is None else {name: {"p99": p99, "max": worst or p99}, other: {"p99": 9.0, "max": 9.0}}
    record["wire"] = None if wire is None else {name: {"p99": wire}, other: {"p99": 9.0}}
    return record


def test_rows():
    # Each count comes from the tool's own kind of plan, and never from the other, which is 9 s.
    runs = [run_record("accuracy", 1000, 1, 2e-3, wire=1e-3), run_record("accuracy", 1000, 2, 4e-3, wire=3e-3),
            run_record("accuracy", 5000, 1, 5e-3, key="fromConnectionPlan", wire=4e-3)]
    stalled = dict(run_record("accuracy", 1000, 3, 7.0, wire=7.0), stall="50/1000")
    no_count = run_record("accuracy", 1000, 4, None, wire=7.0)
    rows = calibration_rows(runs + [stalled, no_count, run_record("ceiling", 1000, 1, 7.0)])
    assert rows == [("tool", 1000, 2e-3, 3e-3), ("tool", 5000, 4e-3, 5e-3)], rows
    # Round 1 holds 3,000 with a p99 late of 0.5 ms, 0.5 ms and 20 ms. Round 2 holds 2,000 with
    # 0.5 ms and 2 ms. Round 3 holds 3,000 with 0.5 ms each.
    late_of = {1: (0.5e-3, 0.5e-3, 20e-3), 2: (0.5e-3, 2e-3, None), 3: (0.5e-3, 0.5e-3, 0.5e-3)}
    ladder = [run_record("ceiling", rate, round_number, p99, held=p99 is not None, worst=p99 * 3 if p99 else None)
              for round_number, values in late_of.items() for rate, p99 in zip((1000, 2000, 3000), values, strict=True)]
    assert [held_under(ladder, limit) for limit in (1e-3, 10e-3, 100e-3)] == [2000, 2000, 3000], "the low median of the rounds"
    assert held_under(ladder, 0.5e-3) == 2000 and held_under(ladder, 0.4e-3) is None, "the limit itself is held"
    # A rate past one that was too late counts: a tool's lateness need not rise with its rate.
    assert held_under([run_record("ceiling", 1000, 1, 5e-3), run_record("ceiling", 2000, 1, 0.1e-3)], 1e-3) == 2000
    assert held_under([run_record("ceiling", 1000, 1, 0.1e-3), run_record("ceiling", 2000, 1, 5e-3)], 1e-3) == 1000
    assert held_under([run_record("ceiling", 1000, 1, None)], 1e-3) is None, "a run with no count is not held"
    # A rate that the tool did not hold does not count, even when it is on time.
    assert held_under([run_record("ceiling", 1000, 1, 0.1e-3), run_record("ceiling", 2000, 1, 0.1e-3, held=False)], 1e-3) == 1000
    # With two rounds, the low median is the lower round.
    assert held_under([run_record("ceiling", 1000, 1, 0.1e-3), run_record("ceiling", 2000, 1, 0.1e-3), run_record("ceiling", 1000, 2, 0.1e-3)], 1e-3) == 1000
    # At 3,000, round 2 has no count: the median of 20 ms and 0.5 ms, and the worst of 60 ms and 1.5 ms.
    assert late_at(ladder, 3000) == (statistics.median([20e-3, 0.5e-3]), 60e-3), late_at(ladder, 3000)
    assert late_at(ladder, 4000) == (None, None)


def test_rule():
    """A ceiling run is on time with a p99 late of LATE_MOST at most, by the tool's own kind of plan."""
    assert LATE_MOST == 20e-3, "the owner's ruling: decision 35 as amended"
    assert on_time(run_record("ceiling", 1000, 1, LATE_MOST, worst=1.0)), "the limit itself is on time, and the worst does not count"
    assert not on_time(run_record("ceiling", 1000, 1, LATE_MOST * 1.01))
    assert on_time(run_record("ceiling", 1000, 1, 5e-3, key="fromConnectionPlan")), "the other plan's 9 s does not count"
    assert not on_time(run_record("ceiling", 1000, 1, None)), "a ceiling run with no count is not on time"
    assert on_time(run_record("accuracy", 1000, 1, None)) and on_time(run_record("accuracy", 1000, 1, 7.0)), "the rule is the ceiling's"

    # A ceiling run that is on time and not complete sent for a part of its seconds.
    short = dict(run_record("ceiling", 1000, 1, 2e-3), complete=False)
    assert short_run(short) and not short_run(dict(short, complete=True)) and not short_run(dict(short, measure="accuracy"))
    assert not short_run(dict(run_record("ceiling", 1000, 1, 0.5), complete=False)), "late, so the tool fell behind"
    assert not short_run(dict(run_record("ceiling", 1000, 1, None), complete=False)), "no count, so no second run"
    complete = dict(run_record("ceiling", 1000, 1, LATE_MOST * 1.01), complete=True)
    assert late_run(complete) and not late_run(dict(complete, complete=False)) and not late_run(dict(complete, measure="accuracy"))
    assert not late_run(dict(run_record("ceiling", 1000, 1, LATE_MOST), complete=True)), "the limit itself is on time"
    assert not late_run(dict(run_record("ceiling", 1000, 1, None), complete=True)), "no count, so the ladder stops"

    def show(seconds):
        return f"{seconds * 1e3:g} ms"

    assert late_note(run_record("ceiling", 1000, 1, 0.03), show) == "complete, and its p99 was 30 ms late"
    assert late_note(run_record("ceiling", 1000, 1, None), show) == "complete, with no count of its lateness"


def test_verdict():
    """tool_output.py holds a run's rate when the run is complete and, in the ceiling, on time."""
    import tool_output

    def verdict(measure, completed, p99, rate=1000):
        with tempfile.TemporaryDirectory() as folder:
            run = {"measure": measure, "tool": "paila", "rate": rate, "stall": "none", "round": 1, "seconds": 10}
            numbers = {"latency": {}, "completed": completed, "errors": 0, "duration": 10.0, "notes": []}
            kept = {"lateness": {"p99": p99, "max": p99}, "connectionLateness": {"p99": 9.0, "max": 9.0}}
            for name, values in (("run.json", run), ("tool.json", numbers), ("arrivals.json", kept)):
                if name != "arrivals.json" or p99 is not None:
                    with open(os.path.join(folder, name), "w") as file:
                        json.dump(values, file)
            record = tool_output.build_record(folder)
            with open(os.path.join(folder, "result.json"), "w") as file:
                json.dump(record, file)
            name = tool_output.verdict_of(record)
            tool_output.set_aside(folder)
            for kept_name in ("run.json", "result.json"):
                with open(os.path.join(folder, kept_name)) as file:
                    aside = json.load(file)
                assert aside["measure"] == "short" and aside["rate"] == rate and aside["tool"] == "paila", aside
            return record["complete"], record["held"], name

    assert verdict("ceiling", 9900, 20e-3) == (True, True, "held"), "99% of the plan, and the limit itself"
    assert verdict("ceiling", 10000, 21e-3) == (True, False, "late"), "complete and late: the ladder goes on"
    assert verdict("ceiling", 9899, 1e-3) == (False, False, "short"), "on time and not complete"
    assert verdict("ceiling", 9000, 0.5) == (False, False, "not-held"), "late and not complete"
    assert verdict("ceiling", 10000, None) == (True, False, "not-held"), "a ceiling run with no count of its lateness"
    assert verdict("ceiling", 9000, None) == (False, False, "not-held"), "no count, so no second run"
    assert verdict("accuracy", 10000, None) == (True, True, "held") and verdict("accuracy", 9899, None) == (False, False, "not-held")
    assert verdict("closed", 10000, None, rate=0) == (False, False, "not-held"), "a closed loop has no rate to hold"


def test_wired():
    """compare.sh keeps the arrivals of each run with a plan and no stall, and a record holds them."""
    here = os.path.dirname(os.path.abspath(__file__))
    with open(os.path.join(here, "compare.sh")) as file:
        compare = file.read()
    assert '[ "$stall" = none ] && kept="$dir"\n  servers_start "$stall" "$SERVER_CORES" "$kept" ||' in compare, "accuracy"
    assert '[ "$measure" = ceiling ] && kept="$dir"\n  servers_start none "$CEILING_SERVER_CORES" "$kept" ||' in compare, "ceiling"
    assert '[ -z "$folder" ] || kept=(--arrivals "$folder/arrivals-0.bin")' in compare, "the first server"
    assert '[ -z "$folder" ] || kept=(--arrivals "$folder/arrivals-$index.bin")' in compare, "each other server"
    assert compare.count('"$STALL_SERVER" "${kept[@]}"') + compare.count('--port "$port" "${kept[@]}"') == 2, "each server's flags"
    assert '[ -z "$kept" ] || python3 "$here/arrivals.py" "$dir" --rate "$rate" --skip "$skip" 2>' in compare, "accuracy's lateness"
    assert ('[ -z "$kept" ] || python3 "$here/arrivals.py" "$dir" --rate "$rate" \\\n'
            '    --skip "$(python3 "$here/tool_output.py" skip "$dir")" 2>') in compare, "ceiling's lateness"
    again = ('  ceiling_run "$@"\n  [ "$verdict" = short ] || return 0\n  dir="$out/runs/$measure-$tool-$rate-none-r$round"\n'
             '  python3 "$here/tool_output.py" short "$dir"\n  mv "$dir" "$out/runs/short-$tool-$rate-none-r$round"\n'
             '  ceiling_run "$@"\n  [ "$verdict" != short ] || verdict=not-held\n}')
    assert again in compare, "a short run stays as the measure `short`, and its rate runs once more and no more"
    assert '      case "$verdict" in held | late) next+=("$tool") ;; esac\n' in compare, "the ladder goes on past a late run"
    ceiling = compare[compare.index("ceiling_run() {") :]
    steps = ['python3 "$here/arrivals.py"', 'python3 "$here/tool_output.py" result "$dir"', 'verdict="$(python3 "$here/tool_output.py" verdict "$dir")"']
    assert [ceiling.index(step) for step in steps] == sorted(ceiling.index(step) for step in steps), "the verdict reads the lateness"
    with open(os.path.join(here, "tool_output.py")) as file:
        assert 'record["arrivals"] = read_json(arrivals_path) if os.path.exists(arrivals_path) else None' in file.read()


def main():
    if sys.argv[1:] == ["--test"]:
        return test()
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("run_dir")
    parser.add_argument("--rate", type=int, required=True)
    parser.add_argument("--skip", type=int, default=0)
    arguments = parser.parse_args()
    paths = sorted(glob.glob(os.path.join(arguments.run_dir, "arrivals-*.bin")))
    if not paths:
        print(f"arrivals.py: no arrivals-*.bin in {arguments.run_dir}", file=sys.stderr)
        return 1
    try:
        arrivals, lost = read_run(paths)
    except (OSError, ValueError) as error:
        print(f"arrivals.py: {error}", file=sys.stderr)
        return 1
    summary = summarize(arrivals, lost, len(paths), arguments.rate, arguments.skip)
    with open(os.path.join(arguments.run_dir, "arrivals.json"), "w") as file:
        json.dump(summary, file, indent=1)
        file.write("\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
