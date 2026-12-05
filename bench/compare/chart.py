#!/usr/bin/env python3
"""chart.py: draws the charts of a run of bench/compare/compare.sh (bench/compare/README.md).

It reads what report.py reads, and writes three charts into <charts-dir>, <out-dir>/charts by
default:

- `accuracy.svg`: each open-loop tool's p99.9 error against the wire from its plan, as a share of
  the wire's, at each rate, with no stall and with each stall. Lower is better.
- `cpu.svg`: each open-loop tool's CPU time a request at each rate of the ceiling, as a multiple
  of paila's at that rate. Lower is better.
- `rate.svg`: each open-loop tool's highest rate held, the median of the rounds. Higher is better.

A runner is no named machine, so no chart gives a time: the CPU chart gives multiples of paila's,
the accuracy chart a share, and each chart says to read the order of the tools. The first line
under each title names paila's version and commit from <out-dir>/source.txt, as
`paila v0.3.2, commit 8c167f9`. A chart exits when source.txt names no version of that form.

    chart.py <out-dir> [<charts-dir>]
    chart.py --test

It needs python3 alone.
"""

import html
import json
import math
import os
import pathlib
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import report  # noqa: E402

# A version: a release tag, or a tag and the count of commits after it.
VERSION = re.compile(r"v\d+\.\d+\.\d+(\+\d+)?")
WIDTH = 840
PAD = 24
# The left of each bar, past the tools' names, and the room past the longest bar for its label.
BAR_LEFT = 120
LABEL_ROOM = 150
BAR_H, BAR_GAP, ROW_GAP = 10, 2, 12
# A bar past the axis's end stops there, with an arrow, and its label gives its value.
ERROR_MAX = 1.0
RATIO_MAX = 4.0
SERIES = ("--s1", "--s2", "--s3", "--s4", "--s5", "--s6", "--s7")
STYLE = """<style>
svg { --surface:#fcfcfb; --ink:#0b0b0b; --ink2:#52514e; --grid:#e4e3df;
  --s1:#2a78d6; --s2:#eb6834; --s3:#1baf7a; --s4:#eda100; --s5:#e87ba4; --s6:#7a5bd6; --s7:#6b6a64; }
@media (prefers-color-scheme: dark) {
  svg { --surface:#1a1a19; --ink:#f0efec; --ink2:#c3c2b7; --grid:#33332f;
    --s1:#3987e5; --s2:#d95926; --s3:#199e70; --s4:#c98500; --s5:#d55181; --s6:#8f74e0; --s7:#8f8e86; }
}
text { font-family: -apple-system, "Segoe UI", Helvetica, Arial, sans-serif; fill: var(--ink); }
.title { font-size: 16px; font-weight: 600; } .sub { font-size: 12.5px; fill: var(--ink2); }
.panel { font-size: 13px; font-weight: 600; } .row, .val, .legend, .tick { font-size: 11.5px; }
.val, .tick { fill: var(--ink2); }
</style>"""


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


def run_line(data):
    """The line that names the runner and the rounds, and how to read the chart."""
    machine = dict(line.split(": ", 1) for line in data["machine"] if ": " in line)
    host = machine.get("host", "an unnamed host")
    rounds = data["settings"].get("ROUNDS", "?")
    return (
        f"One run of compare.sh on {host}, {machine.get('cpu', 'an unknown CPU')}, {rounds} rounds."
        " A shared runner: read the order of the tools, not a speed."
    )


def tools_in_order(keys):
    """paila first, then the other tools in the order of their first run."""
    tools = list(dict.fromkeys(key[0] for key in keys))
    return sorted(tools, key=lambda tool: tool != "paila")


def head(title, lines, height, description):
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {height}" width="{WIDTH}" '
        f'height="{height}" role="img" aria-labelledby="t d">',
        f'<title id="t">{html.escape(title)}</title>',
        f'<desc id="d">{html.escape(description)}</desc>',
        STYLE,
        f'<rect width="{WIDTH}" height="{height}" rx="8" fill="var(--surface)"/>',
        f'<text class="title" x="{PAD}" y="34">{html.escape(title)}</text>',
    ]
    for index, line in enumerate(lines):
        parts.append(f'<text class="sub" x="{PAD}" y="{56 + index * 18}">{html.escape(line)}</text>')
    return parts, 56 + len(lines) * 18


def legend(names, top):
    parts, x = [], PAD
    for index, name in enumerate(names):
        parts.append(f'<rect x="{x}" y="{top - 10}" width="12" height="12" rx="2" fill="var({SERIES[index]})"/>')
        parts.append(f'<text class="legend" x="{x + 18}" y="{top}">{html.escape(name)}</text>')
        x += 18 + 7 * len(name) + 24
    return parts


def panel(name, rows, series_count, top, scale):
    """One panel: a row for each tool, and in it a bar for each series. `rows` holds (tool,
    [(value, label) or None]), and `scale` gives a bar's width from its value, at most its end."""
    plot_w = WIDTH - BAR_LEFT - LABEL_ROOM
    parts = [f'<text class="panel" x="{PAD}" y="{top}">{html.escape(name)}</text>']
    y = top + 12
    for tool, bars in rows:
        row_h = series_count * (BAR_H + BAR_GAP) - BAR_GAP
        parts.append(f'<text class="row" x="{BAR_LEFT - 10}" y="{y + row_h / 2 + 4:.1f}" text-anchor="end">{tool}</text>')
        for index, bar in enumerate(bars):
            bar_y = y + index * (BAR_H + BAR_GAP)
            if bar is None:
                parts.append(f'<text class="val" x="{BAR_LEFT + 4}" y="{bar_y + 9}">-</text>')
                continue
            value, label = bar
            share, past = scale(value)
            width = max(share * plot_w, 1)
            parts.append(
                f'<rect x="{BAR_LEFT}" y="{bar_y}" width="{width:.1f}" height="{BAR_H}" fill="var({SERIES[index]})"/>'
            )
            mark = " ▸" if past else ""
            parts.append(f'<text class="val" x="{BAR_LEFT + width + 6:.1f}" y="{bar_y + 9}">{label}{mark}</text>')
        y += row_h + ROW_GAP
    return parts, y


def linear(end):
    return lambda value: (min(value, end) / end, value > end)


def rule(at, end, top, bottom, text):
    """A dashed line at the value `at` of an axis that ends at `end`, with its name."""
    x = BAR_LEFT + at / end * (WIDTH - BAR_LEFT - LABEL_ROOM)
    return [
        f'<line x1="{x:.1f}" y1="{top}" x2="{x:.1f}" y2="{bottom}" stroke="var(--ink2)" stroke-dasharray="3 3"/>',
        f'<text class="tick" x="{x:.1f}" y="{top - 2}" text-anchor="middle">{text}</text>',
    ]


def accuracy_chart(data, version):
    groups = report.group(data["records"], "accuracy")
    if not groups:
        sys.exit("chart.py: the run holds no accuracy measure")
    rates = sorted({key[1] for key in groups})
    tools = tools_in_order(groups)
    title = "The p99.9 each load tool reports, against the wire's"
    lines = [
        version,
        "Each bar is a tool's error: the distance of its p99.9 from the wire's from its plan, as a share of the",
        f"wire's, from a capture of the loopback. Lower is better. A bar past {ERROR_MAX:.0%} stops there with ▸.",
        run_line(data),
    ]
    panels = []
    for stall in report.stalls_in_order(groups):
        rows = []
        for tool in tools:
            errors = [report.accuracy_errors(groups, stall, rate, "wirePlanKey").get(tool) for rate in rates]
            rows.append((tool, [None if error is None else (error, report.percent(error)) for error in errors]))
        panels.append((f"Server with {report.stall_title(stall)}", rows))
    return draw(title, lines, [f"{rate:,} req/s" for rate in rates], panels, linear(ERROR_MAX), None)


def cpu_chart(data, version):
    groups = report.group(data["records"], "ceiling")
    rates = cpu_rates(sorted({key[1] for key in groups if key[0] == "paila"}))
    if not rates:
        sys.exit("chart.py: the run holds no ceiling run of paila")
    title = "The CPU time a request of each load tool, as a multiple of paila's"
    lines = [
        version,
        "Each bar is a tool's user and system time over the requests it completed, divided by paila's at the same rate.",
        "paila is the dashed line at 1×, so it has no bars. Left of the line, a tool uses less CPU time a request than paila.",
        f"Lower is better. paila polls before each send (decision 28), so its time falls as the rate rises. A bar past {RATIO_MAX:g}× stops with ▸.",
        "The rates are those of the ceiling that are 1, 2 or 5 times a power of ten.",
        run_line(data),
    ]
    rows = []
    for tool in tools_in_order(groups):
        if tool == "paila":
            continue  # Each of paila's bars would be 1.00×, which a reader can take for a CPU load of 100%.
        bars = []
        for rate in rates:
            own = report.median([r.get("cpuPerRequest") for r in groups.get(("paila", rate, "none"), [])])
            value = report.median([r.get("cpuPerRequest") for r in groups.get((tool, rate, "none"), [])])
            bars.append(None if not own or value is None else (value / own, f"{value / own:.2f}×"))
        rows.append((tool, bars))
    extra = (1.0 / RATIO_MAX, "paila, 1×")
    return draw(title, lines, [f"{rate:,} req/s" for rate in rates], [("CPU time a request", rows)], linear(RATIO_MAX), extra)


def cpu_rates(rates):
    """The ceiling's rates on the 1-2-5 series, or each rate if none is on it, at most one for each color."""
    on_series = [rate for rate in rates if str(rate).rstrip("0") in ("1", "2", "5")]
    return (on_series or rates)[: len(SERIES)]


def rate_chart(data, version):
    groups = report.group(data["records"], "ceiling")
    by_tool = {}
    for (tool, _, _), records in groups.items():
        by_tool.setdefault(tool, []).extend(records)
    if "paila" not in by_tool:
        sys.exit("chart.py: the run holds no ceiling run of paila")
    rates = [report.held_median(by_tool[tool]) for tool in by_tool]
    top = max([rate for rate in rates if rate] + [1])
    title = "The highest rate each load tool holds"
    lines = [
        version,
        "A rate is held when the tool completes 99% of what it offers. Each bar is the median of the rounds. Higher is better.",
        "* marks a tool whose first rate not held filled the servers' cores, so the servers set the limit.",
        run_line(data),
    ]
    rows = []
    for tool in tools_in_order(groups):
        held = report.held_median(by_tool[tool])
        failed = [ladder[1] for ladder in report.ladders(by_tool[tool]) if ladder[1] is not None]
        mark = " *" if failed and report.server_full(failed[0]) else ""
        rows.append((tool, [None if held is None else (held, f"{report.format_count(held)} req/s{mark}")]))
    return draw(title, lines, None, [("Highest rate held", rows)], linear(top), None)


def draw(title, lines, series, panels, scale, line_at):
    """The chart's SVG text: its heading, the legend of its series, and its panels."""
    count = len(series) if series else 1
    row_h = count * (BAR_H + BAR_GAP) - BAR_GAP + ROW_GAP
    tops = 0 if not series else 28
    height = 56 + len(lines) * 18 + tops + sum(32 + len(rows) * row_h for _, rows in panels) + 16
    description = f"{title}. {lines[0]}. " + "; ".join(
        f"{name}: " + ", ".join(f"{tool} " + " ".join(bar[1] if bar else "-" for bar in bars) for tool, bars in rows)
        for name, rows in panels
    )
    parts, y = head(title, lines, height, description)
    if series:
        parts += legend(series, y + 8)
        y += tops
    for name, rows in panels:
        drawn, bottom = panel(name, rows, count, y + 16, scale)
        if line_at:
            drawn += rule(line_at[0], 1.0, y + 28, bottom - ROW_GAP, line_at[1])
        parts += drawn
        y = bottom + 4
    return "\n".join(parts + ["</svg>", ""])


CHARTS = {"accuracy": accuracy_chart, "cpu": cpu_chart, "rate": rate_chart}


def draw_all(out_dir, charts_dir):
    version = source_line(out_dir)
    data = report.load(out_dir)
    os.makedirs(charts_dir, exist_ok=True)
    for name, chart in CHARTS.items():
        pathlib.Path(charts_dir, f"{name}.svg").write_text(chart(data, version))


def record(measure, tool, rate, stall="none", round_number=1, **fields):
    base = {"measure": measure, "tool": tool, "rate": rate, "stall": stall, "round": round_number}
    return dict(base, **fields)


def test_records(server_cores="0", server_busy=0.99):
    """A run of two tools: paila and oha, each at two rates, with and with no stall."""
    records = []
    for tool, error in (("paila", 1.1), ("oha", 1.64)):
        for rate in (1000, 10000):
            for stall in ("none", "50/1000"):
                wire = {"fromPlan": {"p99.9": 0.001}, "fromSend": {"p99.9": 0.0009}}
                records.append(
                    record("accuracy", tool, rate, stall, latency={"p99.9": 0.001 * error}, wire=wire,
                           wireSameKey="fromPlan", wirePlanKey="fromPlan", wireOtherKey="fromSend")
                )
    for tool, cost in (("paila", 20e-6), ("oha", 50e-6)):
        for rate, held in ((1000, True), (10000, True), (50000, tool == "paila")):
            records.append(record("ceiling", tool, rate, cpuPerRequest=cost, held=held,
                                  serverCores=server_cores, serverCoresBusy=server_busy))
    return records


def write_run(folder, source="version=v0.3.2\ncommit=8c167f9\n", **servers):
    os.makedirs(os.path.join(folder, "runs", "1"), exist_ok=True)
    for index, item in enumerate(test_records(**servers)):
        os.makedirs(os.path.join(folder, "runs", str(index)), exist_ok=True)
        pathlib.Path(folder, "runs", str(index), "result.json").write_text(json.dumps(item))
    pathlib.Path(folder, "machine.txt").write_text("cpu: Neoverse-N2\nhost: ubuntu-24.04-arm\n")
    pathlib.Path(folder, "settings.env").write_text("ROUNDS=1\n")
    if source is not None:
        pathlib.Path(folder, "source.txt").write_text(source)


def headings(svg):
    return [html.unescape(text) for text in re.findall(r'<text class="(?:title|sub)" [^>]*>([^<]*)</text>', svg)]


def drawn(folder):
    draw_all(folder, os.path.join(folder, "charts"))
    return {name: pathlib.Path(folder, "charts", f"{name}.svg").read_text() for name in CHARTS}


def test_charts():
    with tempfile.TemporaryDirectory() as folder:
        write_run(folder)
        charts = drawn(folder)
        for name, svg in charts.items():
            assert headings(svg)[1] == "paila v0.3.2, commit 8c167f9", (name, headings(svg))
            assert svg.count("8c167f9") == 2, (name, "the line and its description name the commit")
            assert "read the order of the tools, not a speed" in svg and "µs" not in svg, name
            if name != "cpu":
                assert svg.index(">paila<") < svg.index(">oha<"), (name, "paila's row comes first")
        assert ">10%<" in charts["accuracy"] and ">64%<" in charts["accuracy"], charts["accuracy"]
        assert "Server with a stall of 50 ms every 1,000 ms" in charts["accuracy"]
        assert ">2.50×<" in charts["cpu"] and ">paila, 1×<" in charts["cpu"], charts["cpu"]
        assert ">paila<" not in charts["cpu"] and ">1.00×<" not in charts["cpu"], "paila is the line, with no row"
        assert ">50,000 req/s<" in charts["rate"] and ">10,000 req/s *<" in charts["rate"], charts["rate"]
    with tempfile.TemporaryDirectory() as folder:
        write_run(folder, "version=v0.3.2+4\ncommit=1a2b3c4\n")
        assert headings(drawn(folder)["cpu"])[1] == "paila v0.3.2+4, commit 1a2b3c4"


def test_two_servers():
    """Two servers are full at 1.9 cores busy, and not at 0.99."""
    for busy, mark, note in ((0.99, "", ""), (1.95, " *", "the servers' cores were full")):
        with tempfile.TemporaryDirectory() as folder:
            write_run(folder, server_cores="0,1", server_busy=busy)
            assert f">10,000 req/s{mark}<" in drawn(folder)["rate"], busy
        oha = [item for item in test_records("0,1", busy) if item["tool"] == "oha" and item["measure"] == "ceiling"]
        assert report.ceiling_row("oha", oha)[-1] == note, (busy, report.ceiling_row("oha", oha))
    one = [item for item in test_records() if item["tool"] == "oha" and item["measure"] == "ceiling"]
    assert report.ceiling_row("oha", one)[-1] == "the server's core was full", report.ceiling_row("oha", one)


def ladder_records(rates_by_round):
    """A ceiling in which paila holds each rate, and oha holds the rates of each round's tuple."""
    rates = sorted({rate for held in rates_by_round for rate in held} | {1000, 10000})
    return [
        record("ceiling", tool, rate, round_number=round_number, cpuPerRequest=20e-6,
               held=rate in (rates if tool == "paila" else held), serverCores="0,1", serverCoresBusy=1.0)
        for round_number, held in enumerate(rates_by_round, 1)
        for tool in ("paila", "oha")
        for rate in rates
    ]


def oha_held(rates_by_round):
    return [item for item in ladder_records(rates_by_round) if item["tool"] == "oha"]


def legend_names(svg):
    return re.findall(r'<text class="legend" [^>]*>([^<]*)</text>', svg)


def test_ladder():
    """The CPU chart keeps the 1-2-5 rates, and a round that held no rate counts as 0 in the median."""
    ladder = (1000, 10000, 50000, 100000, 125000, 150000, 175000, 200000, 250000, 300000)
    with tempfile.TemporaryDirectory() as folder:
        accuracy = [item for item in test_records() if item["measure"] == "accuracy"]
        for index, item in enumerate(accuracy + ladder_records([ladder[:4], ladder, ()])):
            os.makedirs(os.path.join(folder, "runs", str(index)))
            pathlib.Path(folder, "runs", str(index), "result.json").write_text(json.dumps(item))
        pathlib.Path(folder, "source.txt").write_text("version=v0.3.2\ncommit=8c167f9\n")
        charts = drawn(folder)
    rates = ["1,000", "10,000", "50,000", "100,000", "200,000"]
    assert legend_names(charts["cpu"]) == [f"{rate} req/s" for rate in rates], legend_names(charts["cpu"])
    assert ">100,000 req/s<" in charts["rate"], charts["rate"]
    row = report.ceiling_row("oha", oha_held([ladder[:4], ladder, ()]))
    assert row[1] == "100,000 (rounds: 100,000, 300,000, none)", row
    assert report.held_median(oha_held([ladder[:4], ladder])) == 100000
    assert report.held_median(oha_held([ladder[:4], (), ()])) is None
    assert report.ceiling_row("oha", oha_held([(), ()]))[1] == "none (rounds: none, none)"
    off_series = [30000, 40000, 60000, 70000, 80000, 90000, 300000, 400000]
    assert cpu_rates(off_series) == off_series[: len(SERIES)]


def test_refused():
    sources = {
        "no source.txt": None,
        "unknown": "version=unknown\ncommit=8c167f9\n",
        "a commit": "version=8c167f9\ncommit=8c167f9\n",
        "describe's form": "version=v0.3.2-4-g1a2b3c4\ncommit=1a2b3c4\n",
        "no commit": "version=v0.3.2\ncommit=unknown\n",
    }
    for name, source in sources.items():
        with tempfile.TemporaryDirectory() as folder:
            write_run(folder, source)
            try:
                draw_all(folder, os.path.join(folder, "charts"))
            except SystemExit as error:
                assert "source.txt" in str(error), (name, error)
            else:
                raise AssertionError(f"a run with {name} drew a chart")
            assert not os.path.exists(os.path.join(folder, "charts")), name


def checkout_source(folder):
    script = os.path.join(os.path.dirname(os.path.abspath(__file__)), "source.sh")
    result = subprocess.run(["bash", "-c", f'source "{script}"; paila_source "$0"', folder],
                            capture_output=True, text=True, check=True)
    return dict(line.split("=", 1) for line in result.stdout.split())


def test_source():
    """source.sh names a release tag, a tag and the commits after it, or `unknown`."""
    with tempfile.TemporaryDirectory() as folder:
        assert checkout_source(folder) == {"version": "unknown", "commit": "unknown"}
        git = ["git", "-C", folder, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false",
               "-c", "tag.gpgsign=false"]
        subprocess.run(["git", "init", "-q", folder], check=True)
        subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "a"], check=True)
        assert checkout_source(folder)["version"] == "unknown"
        subprocess.run(git + ["tag", "v0.3.2"], check=True)
        head_commit = subprocess.run(git + ["rev-parse", "--short", "HEAD"], capture_output=True, text=True).stdout.strip()
        assert checkout_source(folder) == {"version": "v0.3.2", "commit": head_commit}
        for _ in range(3):
            subprocess.run(git + ["commit", "-q", "--allow-empty", "-m", "b"], check=True)
        subprocess.run(git + ["tag", "nightly"], check=True)
        assert checkout_source(folder)["version"] == "v0.3.2+3", checkout_source(folder)
    compare = pathlib.Path(__file__).with_name("compare.sh").read_text()
    assert 'paila_source "$here" >"$out/source.txt"' in compare and 'python3 "$here/chart.py"' in compare


def main(argv):
    if argv[1:] == ["--test"]:
        test_charts()
        test_two_servers()
        test_ladder()
        test_refused()
        test_source()
        print("chart.py: ok")
        return 0
    if len(argv) not in (2, 3):
        print("usage: chart.py <out-dir> [<charts-dir>] | --test", file=sys.stderr)
        return 2
    draw_all(argv[1], argv[2] if len(argv) == 3 else os.path.join(argv[1], "charts"))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
