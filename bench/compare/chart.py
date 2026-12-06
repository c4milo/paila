#!/usr/bin/env python3
"""chart.py: draws the charts of a run of bench/compare/compare.sh (bench/compare/README.md).

It reads what report.py reads, and writes four charts into <charts-dir>, <out-dir>/charts by
default:

- `accuracy.svg`: with each stall of the server, each open-loop tool's reported p99 and p99.9
  divided by the wire's from the tool's plan, on a logarithmic axis. At 1× the tool reports the
  wait of a request from its planned instant.
- `late.svg`: with no stall, the p99 of how late each open-loop tool sends a request after its
  planned instant, on a logarithmic axis. Lower is better.
- `cpu.svg`: the cores that each open-loop tool keeps busy at the rates of the ceiling. Lower is
  better.
- `rate.svg`: each open-loop tool's highest rate held, as a share of the rate that wrk reaches
  with a closed loop in the same run. Higher is better.

A runner is no named machine, so the accuracy chart gives a ratio, the CPU chart cores, and the
rate chart a share. The late chart alone gives a time: its tools differ by a factor of 100 and
more, which no runner's speed changes. The first line under each title names paila's version and
commit from <out-dir>/source.txt, as `paila v0.3.2, commit 8c167f9`. A chart exits when source.txt
names no version of that form. chart_svg.py draws the parts, and chart_test.py holds the test.

    chart.py <out-dir> [<charts-dir>]
    chart.py --test

It needs python3 alone.
"""

import math
import os
import pathlib
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import arrivals  # noqa: E402
import report  # noqa: E402
from chart_svg import LINE_MOST, MAX_SERIES, draw, linear, logarithmic  # noqa: E402

# A version: a release tag, or a tag and the count of commits after it.
VERSION = re.compile(r"v\d+\.\d+\.\d+(\+\d+)?")
# The accuracy chart's axis. A tool that reports 1/1,000 of the wire's wait reads at its low end.
RATIO_LOW, RATIO_HIGH = 0.001, 10.0
# The late chart's axis, in seconds: paila sends a few microseconds late, and a tool past its
# limit seconds late.
LATE_LOW, LATE_HIGH = 1e-6, 10.0
# The wire's lateness of the sends, for each plan that the wire's latency counts from.
LATE_KEYS = {"fromPlan": "lateness", "fromConnectionPlan": "connectionLateness"}
# A time reads in the next unit from this many of a unit, which two digits round to 1,000.
UNIT_END = 995
TAIL = ("p99", "p99.9")
# A tool sent short of its plan when the wire holds under this share of the planned requests.
SHORT_SHARE = 0.99
ORIGIN_NOTES = {
    "send": "from the send",
    "plan": "from the plan",
    "dispatch": "from its dispatch",
    "plan of each connection": "each connection's plan",
}


def source_line(out_dir):
    """The first line under each title, as `paila v0.3.2, commit 8c167f9`, or an exit."""
    path = os.path.join(out_dir, "source.txt")
    source = dict(line.split("=", 1) for line in report.read_lines(path) if "=" in line)
    version, commit = source.get("version", ""), source.get("commit", "")
    if not VERSION.fullmatch(version):
        sys.exit(f"chart.py: {path} names no version of paila, as v0.3.2 or v0.3.2+4: {version!r}")
    if not re.fullmatch(r"[0-9a-f]{7,40}", commit):
        sys.exit(f"chart.py: {path} names no commit: {commit!r}")
    return f"paila {version}, commit {commit}"


def cpu_list(text):
    """The CPUs of a list, as taskset takes it and as Linux names the threads of a core: `2,3` or `0-2`."""
    cpus = set()
    for part in str(text or "").split(","):
        low, _, high = part.strip().partition("-")
        if low.isdigit():
            cpus.update(range(int(low), int(high if high.isdigit() else low) + 1))
    return cpus


def cores_name(count):
    return f"{count} core{'' if count == 1 else 's'}"


def tool_cores(data, measure):
    """The CPUs of the tool and of the servers in the runs of a measure, from its first record."""
    first = next((record for record in data["records"] if record["measure"] == measure), {})
    return cpu_list(first.get("toolCores")), cpu_list(first.get("serverCores"))


def run_lines(data, measure):
    """The last lines of each chart: what each run of a measure holds, a core that the tool shares
    with a server if machine.txt names one, and the runner and how to read it. A runner with a long
    name takes a line of its own."""
    setting = data["settings"]
    machine = dict(line.split(": ", 1) for line in data["machine"] if ": " in line)
    tool, servers = tool_cores(data, measure)
    lines = [
        f"Each run: {setting.get('RUN_SECONDS', '?')} s over HTTP/1.1 on the loopback, on {setting.get('CONNECTIONS', '?')}"
        f" connections with one request at a time. The tool has {cores_name(len(tool))}, the server{'' if len(servers) == 1 else 's'} {len(servers)}."
    ]
    threads = [cpu_list(core) for core in machine.get("threads of each core", "").split()]
    if any(core & tool and core & servers for core in threads):
        lines.append("A CPU of this runner is one thread of a core, and the tool shares a core with a server, which slows both.")
    rounds = setting.get("ROUNDS", "?")
    runner = (f"One run of compare.sh on {machine.get('host', 'an unnamed host')}, {machine.get('cpu', 'an unknown CPU')},"
              f" {rounds} round{'' if rounds == '1' else 's'}.")
    read = "A shared runner: read the order of the tools, not a speed."
    return lines + ([f"{runner} {read}"] if len(runner) + 1 + len(read) <= LINE_MOST else [runner, read])


def tools_in_order(keys):
    """paila first, then the other tools in the order of their first run."""
    tools = list(dict.fromkeys(key[0] for key in keys))
    return sorted(tools, key=lambda tool: tool != "paila")


def ratio_name(value):
    return f"{value:.2g}×"


def time_name(seconds):
    """A time to two digits, as `2.8 µs`, `21 µs`, `9.9 ms` or `1.9 s`."""
    for unit, name in ((report.MICROSECOND, "µs"), (report.MILLISECOND, "ms"), (1.0, "s")):
        if seconds / unit < UNIT_END or name == "s":
            return f"{float(f'{seconds / unit:.2g}'):g} {name}"


def late_values(records, name):
    """Each round's lateness of the sends on the wire, from the plan that the tool keeps."""
    lates = [(record.get("wire") or {}).get(LATE_KEYS.get(record.get("wirePlanKey"), "")) for record in records]
    return [late[name] for late in lates if late and late.get(name) is not None]


def sent_short(records, rate):
    """Whether the wire holds fewer requests than the tool's plan, as when k6 drops iterations.
    The wire's i-th send then stands for a later planned request, and its wait reads too high."""
    requests = report.median([(record.get("wire") or {}).get("requests") for record in records])
    seconds = report.median([record.get("seconds") for record in records])
    return requests is not None and seconds is not None and requests < rate * seconds * SHORT_SHARE


def accuracy_chart(data, version):
    groups = report.group(data["records"], "accuracy")
    stalls = [stall for stall in report.stalls_in_order(groups) if stall != "none"]
    if not stalls:
        sys.exit("chart.py: the run holds no accuracy measure with a stall")
    rates = sorted({key[1] for key in groups})[:MAX_SERIES]
    title = "What each load tool reports when the server stalls, against the wire"
    lines = [
        version,
        "Each bar is the latency that a tool reports, divided by the wire's latency from a capture of the loopback.",
        "The wire counts from the tool's planned instant, so it holds each wait before a send. At 1× the tool reports that wait.",
        "Left of 1×, the tool leaves a wait out. wrk2 and h2load plan each connection apart, so their wire does too.",
        "† The tool sent under 99% of its plan, so its wire reads too high. ◂ The bar is past the axis's end.",
    ] + run_lines(data, "accuracy")
    panels = []
    for stall in stalls:
        for name in TAIL:
            rows = []
            for tool in tools_in_order(groups):
                bars = []
                for rate in rates:
                    records = groups.get((tool, rate, stall), [])
                    own, wire = report.tool_value(records, name), report.wire_value(records, "wirePlanKey", name)
                    if not own or not wire:
                        bars.append(None)
                        continue
                    short = " †" if sent_short(records, rate) else ""
                    bars.append({"value": own / wire, "label": ratio_name(own / wire) + short})
                origins = [record.get("origin") for key, records in groups.items() if key[0] == tool for record in records]
                rows.append((tool, ORIGIN_NOTES.get(origins[0], origins[0]) if origins else None, bars))
            panels.append((f"The {name}, with {report.stall_title(stall)}", rows))
    scale = logarithmic(RATIO_LOW, RATIO_HIGH, 1.0)
    powers = range(round(math.log10(RATIO_LOW)), round(math.log10(RATIO_HIGH)) + 1)
    ticks = [(scale(10.0**power)[1], ratio_name(10.0**power), power == 0) for power in powers]
    return draw(title, lines, [f"{rate:,} req/s" for rate in rates], panels, scale, ticks)


def late_chart(data, version):
    groups = {key: records for key, records in report.group(data["records"], "accuracy").items() if key[2] == "none"}
    if not any(late_values(records, "p99") for records in groups.values()):
        sys.exit("chart.py: the run holds no accuracy measure with no stall")
    rates = sorted({key[1] for key in groups})[:MAX_SERIES]
    title = "How late each load tool sends, with no stall"
    lines = [
        version,
        "Each dot is the p99 of how late a request's first byte is on the wire, after its instant in the tool's plan.",
        "The server does not stall in these runs, so a late send is the tool's own. Lower is better. Each label adds the worst send.",
        "The axis is logarithmic: each line is 10 times the last. wrk2 and h2load plan each connection apart, so their plan is that one.",
        "† The tool sent under 99% of its plan, so its time reads too high. ◂ ▸ The dot is past the axis's end.",
    ] + run_lines(data, "accuracy")
    rows = []
    for tool in tools_in_order(groups):
        bars = []
        for rate in rates:
            records = groups.get((tool, rate, "none"), [])
            late = report.median(late_values(records, "p99"))
            if late is None:
                bars.append(None)
                continue
            worst = max(late_values(records, "max"), default=None)
            name = time_name(late) + ("" if worst is None else f", worst {time_name(worst)}")
            bars.append({"value": late, "label": name + (" †" if sent_short(records, rate) else ""), "stem": True})
        of_tool = [record for key, records in groups.items() if key[0] == tool for record in records]
        apart = any(record.get("wirePlanKey") == "fromConnectionPlan" for record in of_tool)
        rows.append((tool, "each connection's plan" if apart else None, bars))
    scale = logarithmic(LATE_LOW, LATE_HIGH, LATE_LOW)
    powers = range(round(math.log10(LATE_LOW)), round(math.log10(LATE_HIGH)) + 1)
    ticks = [(scale(10.0**power)[1], time_name(10.0**power), False) for power in powers]
    panel = ("The p99 of the time from a request's planned instant to its send", rows)
    return draw(title, lines, [f"{rate:,} req/s" for rate in rates], [panel], scale, ticks)


def cpu_rates(rates):
    """The ceiling's rates that are 1 or 5 times a power of ten, or each rate if none is, at most one for each color."""
    on_series = [rate for rate in rates if str(rate).rstrip("0") in ("1", "5")]
    return (on_series or rates)[:MAX_SERIES]


def cpu_chart(data, version):
    groups = report.group(data["records"], "ceiling")
    rates = cpu_rates(sorted({key[1] for key in groups if key[0] == "paila"}))
    if not rates:
        sys.exit("chart.py: the run holds no ceiling run of paila")
    cores = len(tool_cores(data, "ceiling")[0]) or 1
    title = "The cores each load tool keeps busy"
    lines = [
        version,
        f"Each bar is a tool's user and system time over its wall time: how much of its {cores_name(cores)} it keeps busy.",
        "Lower is better. paila polls before each send, so that its sends leave on time (decision 28).",
        "So from 5,000 req/s a worker, paila reads busy at each rate.",
        "The rates are those of the ceiling that are 1 or 5 times a power of ten. – The tool did not run that rate.",
    ] + run_lines(data, "ceiling")
    rows = []
    for tool in tools_in_order(groups):
        records_of_tool = [record for key, records in groups.items() if key[0] == tool for record in records]
        held = report.held_median(records_of_tool) or 0
        bars = []
        for rate in rates:
            share = report.median([record.get("toolShare") for record in groups.get((tool, rate, "none"), [])])
            if share is None:
                bars.append(None)
                continue
            bars.append({"value": share * cores, "label": f"{share * cores:.2f}" + (", not held" if rate > held else "")})
        rows.append((tool, None, bars))
    # A tick at each core, or at each quarter of the one core.
    steps = 4 if cores == 1 else cores
    ticks = []
    for step in range(steps + 1):
        value = step * cores / steps
        name = "0" if step == 0 else cores_name(int(value)) if value == int(value) else f"{value:g}"
        ticks.append((value / cores, name, False))
    return draw(title, lines, [f"{rate:,} req/s" for rate in rates], [("Cores busy", rows)], linear(cores), ticks)


def median_round(records):
    """The median round: (rate held, first record not held). It has the low median of the highest
    rates held, and among the rounds with that rate, the low median of the rates reached after it.
    A round that held each rate of the ladder has no record not held, and counts as the highest."""
    rounds = sorted(report.ladders(records), key=lambda ladder: ladder[0] or 0)
    held = rounds[(len(rounds) - 1) // 2][0]
    same = [ladder for ladder in rounds if ladder[0] == held]
    same.sort(key=lambda ladder: math.inf if ladder[1] is None else ladder[1].get("reachedRate") or 0)
    return same[(len(same) - 1) // 2]


def rate_chart(data, version):
    groups = report.group(data["records"], "ceiling")
    by_tool = {}
    for (tool, _, _), records in groups.items():
        by_tool.setdefault(tool, []).extend(records)
    if "paila" not in by_tool:
        sys.exit("chart.py: the run holds no ceiling run of paila")
    closed_runs = [record for record in data["records"] if record["measure"] == "closed"]
    closed = report.median([record.get("reachedRate") for record in closed_runs])
    unit = closed or 1.0
    cores = len(tool_cores(data, "ceiling")[0]) or 1
    title = f"The highest rate each load tool holds on {cores_name(cores)}"
    late_most = report.format_time(arrivals.LATE_MOST)
    lines = [
        version,
        f"A rate is held when the tool completes 99% of what it offers, and 99% of its requests reach the servers {late_most} late at most.",
        "Each bar is the median round, and each dot one round. The light part runs to the rate reached at the first rate not held.",
        f"Higher is better. ≥ The tool held the ladder's top. ‡ Its first rate not held was complete, and more than {late_most} late.",
        "* Its first rate not held filled the servers' cores, so the servers set the limit.",
    ]
    short = sorted({record["tool"] for record in data["records"] if record["measure"] == "short"})
    if short:
        lines.append(f"{' and '.join(short)} ran a rate once more: a run on time and not complete sent for a part of its seconds.")
    if closed:
        # wrk's rate is the servers' limit when most of its runs filled the servers' cores, and wrk's own otherwise.
        full = sum(report.server_full(record) for record in closed_runs) * 2 > len(closed_runs)
        own = f"wrk has the same {'core' if cores == 1 else 'cores'} and a closed loop, so it keeps no plan."
        lines.insert(2, f"A share is of wrk's rate in the same run. {'wrk has a closed loop, and it filled the servers: their limit.' if full else own}")
    rows, values = [], [1.0 if closed else 0.0]
    for tool in tools_in_order(groups):
        held, failed = median_round(by_tool[tool])
        held = held or 0
        name = f"{report.format_count(held)} req/s" if held else "none"
        if closed and held:
            name = f"{held / closed:.0%} · {name}"
        if held and failed is None:
            name = f"≥ {name}"
        if failed and report.server_full(failed):
            name += " *"
        if failed and failed.get("complete") and arrivals.late(failed, "p99") is not None:
            name += " ‡"
        reached = (failed or {}).get("reachedRate") or 0
        dots = [(ladder[0] or 0) / unit for ladder in report.ladders(by_tool[tool])]
        bar = {"value": held / unit, "label": name, "dots": dots, "extent": reached / unit if reached > held else None}
        values += [bar["value"], bar["extent"] or 0] + dots
        rows.append((held, tool, bar))
    rows.sort(key=lambda row: -row[0])
    rows = [(tool, None, [bar]) for _, tool, bar in rows]
    ticks = [(share / max(values), f"{share:.0%}", False) for share in (0, 0.25, 0.5, 0.75, 1.0)] if closed else []
    return draw(title, lines + run_lines(data, "ceiling"), None, [("Highest rate held", rows)], linear(max(values) or 1.0), ticks, bar_h=14)


CHARTS = {"accuracy": accuracy_chart, "late": late_chart, "cpu": cpu_chart, "rate": rate_chart}


def draw_all(out_dir, charts_dir):
    version = source_line(out_dir)
    data = report.load(out_dir)
    os.makedirs(charts_dir, exist_ok=True)
    for name, chart in CHARTS.items():
        pathlib.Path(charts_dir, f"{name}.svg").write_text(chart(data, version))


def main(argv):
    if argv[1:] == ["--test"]:
        import chart_test

        return chart_test.run()
    if len(argv) not in (2, 3):
        print("usage: chart.py <out-dir> [<charts-dir>] | --test", file=sys.stderr)
        return 2
    draw_all(argv[1], argv[2] if len(argv) == 3 else os.path.join(argv[1], "charts"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
