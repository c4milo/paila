"""chart_test.py: chart.py's own test, which `chart.py --test` and `zig build test` run.

It draws each chart from synthetic records, and holds what each chart says: its version line, its
panels, its marks and its refusals. It also runs source.sh on a scratch repository.

It needs python3 and git.
"""

import html
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import chart  # noqa: E402
import chart_svg  # noqa: E402
import report  # noqa: E402

STALL = "50/1000"
SOURCE = "version=v0.3.2\ncommit=8c167f9\n"


def record(measure, tool, rate, stall="none", round_number=1, **fields):
    base = {"measure": measure, "tool": tool, "rate": rate, "stall": stall, "round": round_number, "seconds": 10}
    return dict(base, **fields)


def accuracy_records(plan_key="fromPlan"):
    """paila reports the wire's wait, and sends 5 µs late. oha reports 1/100 of its p99 and half of
    its p99.9, sends 1.1 ms late, and at 10,000 req/s sends 90% of its plan. Each tool's worst
    send is 100 times its p99, in its second round alone."""
    records = []
    for tool, origin, p99, p999, late in (("paila", "plan", 1.0, 1.0, 5e-6), ("oha", "send", 0.01, 0.5, 1.1e-3)):
        for rate in (1000, 10000):
            for stall in ("none", STALL):
                for round_number, worst in ((1, late * 2), (2, late * 100)):
                    sent = rate * 10 * (0.9 if (tool, rate) == ("oha", 10000) else 1.0)
                    lateness = {"p99": late, "max": worst}
                    wire = {"requests": sent, "fromPlan": {"p99": 0.04, "p99.9": 0.05}, "fromSend": {"p99": 0.0004, "p99.9": 0.025},
                            "lateness": lateness, "connectionLateness": dict(lateness, p99=late * 2)}
                    records.append(
                        record("accuracy", tool, rate, stall, round_number, origin=origin, latency={"p99": 0.04 * p99, "p99.9": 0.05 * p999},
                               wire=wire, wireSameKey="fromPlan" if origin == "plan" else "fromSend", wirePlanKey=plan_key,
                               toolCores="2,3", serverCores="0")
                    )
    return records


def ceiling_records(server_cores="0", server_busy=0.99, tool_cores="2,3"):
    """paila holds each rate with its cores busy. oha holds 10,000 req/s and reaches 30,000 at
    50,000. wrk reaches 100,000 with a closed loop."""
    records = [record("closed", "wrk", 0, reachedRate=100000.0, serverCores=server_cores, serverCoresBusy=server_busy)]
    for tool, share in (("paila", 0.99), ("oha", 0.25)):
        for rate, held in ((1000, True), (10000, True), (50000, tool == "paila")):
            records.append(record("ceiling", tool, rate, held=held, toolShare=share, toolCores=tool_cores, serverCores=server_cores,
                                  reachedRate=float(rate if held else 30000), serverCoresBusy=server_busy))
    return records


def write_run(folder, records, source=SOURCE, threads=None, cpu="Neoverse-N2"):
    for index, item in enumerate(records):
        os.makedirs(os.path.join(folder, "runs", str(index)), exist_ok=True)
        pathlib.Path(folder, "runs", str(index), "result.json").write_text(json.dumps(item))
    machine = f"cpu: {cpu}\nhost: ubuntu-24.04-arm\n" + (f"threads of each core: {threads}\n" if threads else "")
    pathlib.Path(folder, "machine.txt").write_text(machine)
    pathlib.Path(folder, "settings.env").write_text("ROUNDS=1\nRUN_SECONDS=10\nCONNECTIONS=32\nTOOL_CORES=2,3\n")
    if source is not None:
        pathlib.Path(folder, "source.txt").write_text(source)


def drawn(records, source=SOURCE, threads=None, cpu="Neoverse-N2"):
    with tempfile.TemporaryDirectory() as folder:
        write_run(folder, records, source, threads, cpu)
        chart.draw_all(folder, os.path.join(folder, "charts"))
        return {name: pathlib.Path(folder, "charts", f"{name}.svg").read_text() for name in chart.CHARTS}


def texts(svg, kind):
    """The texts of one class of a chart: title, sub, panel, row, tick, val or legend."""
    return [html.unescape(text) for text in re.findall(rf'<text class="{kind}" [^>]*>([^<]*)</text>', svg)]


def test_charts():
    charts = drawn(accuracy_records() + ceiling_records())
    for name, svg in charts.items():
        lines = texts(svg, "sub")
        assert lines[0] == "paila v0.3.2, commit 8c167f9", (name, lines)
        assert svg.count("8c167f9") == 2, (name, "the line and its description name the commit")
        assert lines[-1].endswith(", Neoverse-N2, 1 round. A shared runner: read the order of the tools, not a speed."), (name, lines)
        assert ("µs" in svg) == (name == "late"), name
        assert lines[-2].startswith("Each run: 10 s over HTTP/1.1 on the loopback, on 32 connections"), (name, lines)
        assert lines[-2].endswith("The tool has 2 cores, the server 1."), (name, lines)
        assert all(len(line) <= chart_svg.LINE_MOST for line in lines), (name, [line for line in lines if len(line) > chart_svg.LINE_MOST])
        assert texts(svg, "row") == ["paila", "oha"] * (2 if name == "accuracy" else 1), (name, texts(svg, "row"))
    accuracy = charts["accuracy"]
    stall = "with a stall of 50 ms every 1,000 ms"
    assert texts(accuracy, "panel") == [f"The p99, {stall}", f"The p99.9, {stall}"], texts(accuracy, "panel")
    assert texts(accuracy, "val") == ["1×", "1×", "0.01×", "0.01× †", "1×", "1×", "0.5×", "0.5× †"], texts(accuracy, "val")
    assert texts(accuracy, "tick")[:5] == ["0.001×", "0.01×", "0.1×", "1×", "10×"], texts(accuracy, "tick")
    assert "from the plan" in texts(accuracy, "tick") and "from the send" in texts(accuracy, "tick")
    assert texts(accuracy, "legend") == ["1,000 req/s", "10,000 req/s"]
    late = charts["late"]
    assert texts(late, "panel") == ["The p99 of the time from a request's planned instant to its send"], texts(late, "panel")
    assert texts(late, "val") == ["5 µs, worst 500 µs", "5 µs, worst 500 µs", "1.1 ms, worst 110 ms", "1.1 ms, worst 110 ms †"], texts(late, "val")
    assert texts(late, "tick") == ["1 µs", "10 µs", "100 µs", "1 ms", "10 ms", "100 ms", "1 s", "10 s"], texts(late, "tick")
    assert late.count("<circle") == 4 and "<path" not in late and "each connection's plan" not in late, "a dot for each value, and no bar"
    assert late.count(f'<line x1="{chart_svg.at(0):.1f}"') == 5, "each of the 4 thin lines starts at the axis's start, as its first tick"
    apart = drawn(accuracy_records("fromConnectionPlan") + ceiling_records())["late"]
    assert texts(apart, "val")[0] == "10 µs, worst 500 µs" and texts(apart, "tick").count("each connection's plan") == 2, texts(apart, "val")
    cpu = charts["cpu"]
    assert texts(cpu, "val") == ["1.98", "1.98", "1.98", "0.50", "0.50", "0.50, not held"], texts(cpu, "val")
    assert texts(cpu, "tick") == ["0", "1 core", "2 cores"], texts(cpu, "tick")
    rate = charts["rate"]
    assert texts(rate, "val") == ["≥ 50% · 50,000 req/s", "10% · 10,000 req/s *"], texts(rate, "val")
    assert texts(rate, "tick") == ["0%", "25%", "50%", "75%", "100%"], texts(rate, "tick")
    assert texts(rate, "title") == ["The highest rate each load tool holds on 2 cores"], texts(rate, "title")
    assert "wrk has a closed loop, and it filled the servers: their limit." in texts(rate, "sub")[2], texts(rate, "sub")
    assert rate.count("<circle") == 2 and rate.count('opacity="0.35"') == 1, "a dot a round, and oha's light part"
    assert headings_version(drawn(accuracy_records() + ceiling_records(), "version=v0.3.2+4\ncommit=1a2b3c4\n")["cpu"])


def headings_version(svg):
    return texts(svg, "sub")[0] == "paila v0.3.2+4, commit 1a2b3c4"


def test_no_closed_loop():
    """A run with no wrk gives each rate in req/s, with no share and no axis of shares."""
    records = [item for item in accuracy_records() + ceiling_records() if item["measure"] != "closed"]
    rate = drawn(records)["rate"]
    assert texts(rate, "val") == ["≥ 50,000 req/s", "10,000 req/s *"], texts(rate, "val")
    assert texts(rate, "tick") == [] and "closed loop" not in rate


def test_one_core():
    """A tool on one core against three servers: the charts of the ceiling name the cores of its runs."""
    charts = drawn(accuracy_records() + ceiling_records("0,1,2", 1.2, "3"))
    for name in ("cpu", "rate"):
        assert texts(charts[name], "sub")[-2].endswith("The tool has 1 core, the servers 3."), texts(charts[name], "sub")
    assert texts(charts["late"], "sub")[-2].endswith("The tool has 2 cores, the server 1."), "the accuracy runs keep their cores"
    assert texts(charts["rate"], "title") == ["The highest rate each load tool holds on 1 core"]
    assert "wrk has the same core and a closed loop, so it keeps no plan." in texts(charts["rate"], "sub")[2], texts(charts["rate"], "sub")
    assert texts(charts["rate"], "val") == ["≥ 50% · 50,000 req/s", "10% · 10,000 req/s"], "the servers have room, so no mark"
    assert texts(charts["cpu"], "tick") == ["0", "0.25", "0.5", "0.75", "1 core"], texts(charts["cpu"], "tick")
    assert texts(charts["cpu"], "val") == ["0.99", "0.99", "0.99", "0.25", "0.25", "0.25, not held"], texts(charts["cpu"], "val")
    assert "how much of its 1 core it keeps busy" in texts(charts["cpu"], "sub")[1], texts(charts["cpu"], "sub")


def test_shared_core():
    """A chart says so when machine.txt puts a CPU of the tool and a CPU of a server on one core."""
    shared = "A CPU of this runner is one thread of a core, and the tool shares a core with a server, which slows both."
    records = accuracy_records() + ceiling_records("0,1,2", 1.2, "3")
    for threads, charts_with in (("0,2 1,3", ["accuracy", "late", "cpu", "rate"]), ("0-1 2-3", ["cpu", "rate"]), ("0 1 2 3", []),
                                 ("unknown", []), (None, [])):
        charts = drawn(records, threads=threads)
        assert [name for name, svg in charts.items() if shared in texts(svg, "sub")] == charts_with, threads
    assert chart.cpu_list("0-2,5") == {0, 1, 2, 5} and chart.cpu_list("3") == {3} and chart.cpu_list(None) == set()


def test_long_runner():
    """A runner with a long name takes a line, and how to read the chart takes the next one."""
    for name, svg in drawn(accuracy_records() + ceiling_records(), cpu="AMD EPYC 9V74 80-Core Processor").items():
        lines = texts(svg, "sub")
        assert lines[-2:] == ["One run of compare.sh on ubuntu-24.04-arm, AMD EPYC 9V74 80-Core Processor, 1 round.",
                              "A shared runner: read the order of the tools, not a speed."], (name, lines[-2:])
        assert all(len(line) <= chart_svg.LINE_MOST for line in lines), name


def test_rate_order():
    """The rate chart has the highest rate first, and the CPU chart keeps paila first."""
    names = {"paila": "oha", "oha": "paila"}
    records = [dict(item, tool=names.get(item["tool"], item["tool"])) for item in ceiling_records()]
    charts = drawn(accuracy_records() + records)
    assert texts(charts["rate"], "row") == ["oha", "paila"] and texts(charts["cpu"], "row") == ["paila", "oha"]
    assert texts(charts["rate"], "val") == ["≥ 50% · 50,000 req/s", "10% · 10,000 req/s *"], texts(charts["rate"], "val")


def test_two_servers():
    """Two servers are full at 1.9 cores busy, and not at 0.99."""
    for busy, mark, note in ((0.99, "", ""), (1.95, " *", "the servers' cores were full")):
        records = ceiling_records("0,1", busy)
        assert texts(drawn(accuracy_records() + records)["rate"], "val")[1] == f"10% · 10,000 req/s{mark}", busy
        oha = [item for item in records if item["tool"] == "oha"]
        assert report.ceiling_row("oha", oha)[-1] == note, (busy, report.ceiling_row("oha", oha))
    one = [item for item in ceiling_records() if item["tool"] == "oha"]
    assert report.ceiling_row("oha", one)[-1] == "the server's core was full", report.ceiling_row("oha", one)


def test_late_rate():
    """A tool whose first rate not held was complete and late has a mark in the rate chart, and a
    note in the report. A run with no count of its lateness has the note alone."""
    for cores, busy, mark, full in (("0,1,2", 1.2, "", ""), ("0", 0.99, " *", "the server's core was full; ")):
        records = ceiling_records(cores, busy, "3")
        oha = [item for item in records if item["tool"] == "oha"]
        oha[-1].update(complete=True, reachedRate=49990.0, wirePlanKey="fromPlan",
                       arrivals={"lateness": {"p99": 0.0298, "max": 0.05}, "connectionLateness": {"p99": 9.0, "max": 9.0}})
        rate = drawn(accuracy_records() + records)["rate"]
        assert texts(rate, "val")[1] == f"10% · 10,000 req/s{mark} ‡", texts(rate, "val")
        assert rate.count('opacity="0.35"') == 1, "the light part runs to the rate that oha reached, late"
        assert report.ceiling_row("oha", oha)[-1] == f"{full}complete, and its p99 was 29.8 ms late", report.ceiling_row("oha", oha)
        kept, oha[-1]["arrivals"] = oha[-1]["arrivals"], None
        assert texts(drawn(accuracy_records() + records)["rate"], "val")[1] == f"10% · 10,000 req/s{mark}", "no count, so no mark"
        assert report.ceiling_row("oha", oha)[-1] == f"{full}complete, with no count of its lateness", report.ceiling_row("oha", oha)
        oha[-1].update(complete=False, arrivals=kept)
        assert texts(drawn(accuracy_records() + records)["rate"], "val")[1] == f"10% · 10,000 req/s{mark}", "not complete, so no mark"
        assert report.ceiling_row("oha", oha)[-1] == full.removesuffix("; "), report.ceiling_row("oha", oha)
        oha[-1].update(complete=True, error="ValueError: no output")
        assert report.ceiling_row("oha", oha)[-1] == "ValueError: no output", "an error takes the place of each note"
    lines = texts(drawn(accuracy_records() + ceiling_records())["rate"], "sub")
    assert lines[1].endswith("and 99% of its requests reach the servers 20 ms late at most."), lines[1]
    assert "‡ Its first rate not held was complete, and more than 20 ms late." in lines[4], lines[4]


def test_short_run():
    """A run that was on time and not complete stays as the measure `short`. No ladder reads it,
    the report and the rate chart name it, and a second such run has a note."""
    records = ceiling_records("0,1,2", 1.2, "3")
    plain = drawn(accuracy_records() + records)
    short = record("short", "oha", 10000, held=False, complete=False, reachedRate=9000.0, toolCores="3", serverCores="0,1,2")
    charts = drawn(accuracy_records() + records + [short])
    assert texts(charts["rate"], "val") == texts(plain["rate"], "val") and texts(charts["cpu"], "val") == texts(plain["cpu"], "val")
    line = "oha ran a rate once more: a run on time and not complete sent for a part of its seconds."
    assert line in texts(charts["rate"], "sub") and line not in texts(plain["rate"], "sub"), texts(charts["rate"], "sub")
    data = {"records": records + [short], "settings": {}}
    section, without = report.ceiling_section(data), report.ceiling_section({"records": records, "settings": {}})
    assert "- oha at 10,000 req/s in round 1: it completed 90.0% of its plan." in section, section
    assert "ran once more:" not in "\n".join(without) and section[: len(without)] == without, "the table does not read the short run"
    oha = [item for item in records if item["tool"] == "oha"]
    oha[-1].update(wirePlanKey="fromPlan", arrivals={"lateness": {"p99": 2e-3, "max": 3e-3}})
    assert report.ceiling_row("oha", oha)[-1] == "on time, so it sent for a part of its seconds", report.ceiling_row("oha", oha)


def test_late_below():
    """A late rate below a rate that the same round held does not end the ladder. The rate held is
    the highest that was complete and on time, and the report lists the late run."""
    records = ceiling_records("0,1,2", 1.2, "3")
    oha = [item for item in records if item["tool"] == "oha"]
    late = {"lateness": {"p99": 0.0241, "max": 0.03}, "connectionLateness": {"p99": 9.0, "max": 9.0}}
    oha[0].update(held=False, complete=True, wirePlanKey="fromPlan", arrivals=late)
    assert report.ladder_of_round(oha) == (10000, oha[2]), "the first rate not held above the rate held"
    assert report.ceiling_row("oha", oha)[1:3] == ["10,000", "50,000"], report.ceiling_row("oha", oha)
    assert texts(drawn(accuracy_records() + records)["rate"], "val")[1] == "10% · 10,000 req/s", "the late run at 1,000 sets no mark"
    # In round 2, oha was late at 1,000 req/s and held no rate, so that run is no late run below a rate held.
    second = dict(oha[0], round=2)
    lines = "\n".join(report.ceiling_section({"records": records + [second], "settings": {}}))
    assert "These runs were complete and late, below a rate that the same round held:" in lines, lines
    assert "- oha at 1,000 req/s in round 1: its p99 was 24.1 ms late." in lines and "in round 2" not in lines, lines
    oha[1].update(held=False, complete=True, wirePlanKey="fromPlan", arrivals=late)
    assert report.ladder_of_round(oha) == (None, oha[0]), "a round that held no rate: its first rate not held"
    assert "complete and late, below" not in "\n".join(report.ceiling_section({"records": records, "settings": {}}))
    oha[0].update(held=True)
    assert report.ladder_of_round(oha) == (1000, oha[1]), "a late rate above the rate held is the first not held"


def ladder_records(rates_by_round, reached=None, rates=()):
    """A ceiling in which paila holds each rate, and oha holds the rates of each round's tuple.
    `reached` gives the rate that oha reaches at its first rate not held, for each round."""
    rates = sorted({rate for held in rates_by_round for rate in held} | {1000, 10000} | set(rates))
    records = []
    for round_number, held in enumerate(rates_by_round, 1):
        for tool in ("paila", "oha"):
            for rate in rates:
                holds = rate in (rates if tool == "paila" else held)
                at_failure = reached[round_number - 1] if reached else rate / 2
                records.append(record("ceiling", tool, rate, round_number=round_number, toolShare=0.5, held=holds, serverCores="0,1",
                                      serverCoresBusy=1.0, reachedRate=float(rate if holds else at_failure)))
    return records


def oha_held(rates_by_round, reached=None, rates=()):
    return [item for item in ladder_records(rates_by_round, reached, rates) if item["tool"] == "oha"]


def test_ladder():
    """The CPU chart keeps the rates that are 1 or 5 times a power of ten, and a round that held no
    rate counts as 0 in the median."""
    ladder = (1000, 10000, 20000, 50000, 100000, 125000, 150000, 175000, 200000, 250000, 300000)
    charts = drawn(accuracy_records() + ladder_records([ladder[:5], ladder, ()]))
    rates = ["1,000", "10,000", "50,000", "100,000"]
    assert texts(charts["cpu"], "legend") == [f"{rate} req/s" for rate in rates], texts(charts["cpu"], "legend")
    assert texts(charts["rate"], "val") == ["≥ 300,000 req/s", "100,000 req/s"], texts(charts["rate"], "val")
    assert charts["rate"].count("<circle") == 6, "a dot for each of the three rounds of each tool"
    assert charts["rate"].count('stroke="var(--q1)" stroke-width="2"/>') == 1, "a thin line to oha's one dot past its bar's end, at 300,000"
    row = report.ceiling_row("oha", oha_held([ladder[:5], ladder, ()]))
    assert row[1] == "100,000 (rounds: 100,000, 300,000, none)", row
    assert report.held_median(oha_held([ladder[:5], ladder])) == 100000
    assert report.held_median(oha_held([ladder[:5], (), ()])) is None
    assert report.ceiling_row("oha", oha_held([(), ()]))[1] == "none (rounds: none, none)"
    off_series = [30000, 40000, 60000, 70000, 80000, 90000, 300000, 400000]
    assert chart.cpu_rates(off_series) == off_series[: chart_svg.MAX_SERIES] and chart_svg.MAX_SERIES == 5


def test_median_round():
    """Of three rounds that held the same rate, the median round is the one with the median reach."""
    ladder = (1000, 10000, 50000, 100000, 125000)
    held, failed = report.median_round(oha_held([ladder[:4]] * 3, [110000, 130000, 120000], ladder))
    assert (held, failed["rate"], failed["reachedRate"]) == (100000, 125000, 120000.0), (held, failed)
    held, failed = report.median_round(oha_held([ladder[:4], ladder, ladder]))
    assert (held, failed) == (125000, None), "two rounds of three held the ladder's top"
    row = report.ceiling_row("oha", oha_held([ladder[:2], ladder[:4], ladder[:4]], [40000, 120000, 120000], ladder))
    assert row[1:4] == ["100,000 (rounds: 10,000, 100,000, 100,000)", "125,000", "120,000 (96.0%)"], "the table reads the median round"
    assert row[4:6] == ["0.50", "1.00"], "the tool's cores busy, then the servers'"
    assert report.held_median([]) is None


def test_parts():
    """The logarithmic axis, the marks past its ends, and a ramp of one hue for each count of series."""
    scale = chart_svg.logarithmic(0.001, 10.0, 1.0)
    assert scale(1.0) == (0.75, 0.75, False) and scale(0.001)[1] == 0.0 and scale(10.0)[1] == 1.0
    assert scale(0.0005) == (0.75, 0.0, True) and scale(20.0) == (0.75, 1.0, True)
    low = chart_svg.bar_parts({"value": 0.0005, "label": "0.0005×"}, 1, 0, 10, scale)
    high = chart_svg.bar_parts({"value": 20.0, "label": "20×"}, 1, 0, 10, scale)
    assert ">0.0005× ◂<" in low[-1] and ">20× ▸<" in high[-1], (low[-1], high[-1])
    for ramp in (chart_svg.RAMP_LIGHT, chart_svg.RAMP_DARK):
        assert all(len(steps) == count == len(set(steps)) for count, steps in ramp.items()), ramp
    assert "--q3:#0e3d7e;" in chart_svg.style(3) and "--q3:#cce3fd;" in chart_svg.style(3) and "--q4" not in chart_svg.style(3)
    assert chart.sent_short([record("accuracy", "k6", 1000, wire={"requests": 9899})], 1000)
    assert not chart.sent_short([record("accuracy", "k6", 1000, wire={"requests": 9900})], 1000)
    times = {2.82e-6: "2.8 µs", 21.2e-6: "21 µs", 617e-6: "620 µs", 996e-6: "1 ms", 1.04e-3: "1 ms", 9.94e-3: "9.9 ms", 0.0262: "26 ms",
             0.999: "1 s", 1.85: "1.9 s", 12.0: "12 s", 0.0: "0 µs"}
    assert {seconds: chart.time_name(seconds) for seconds in times} == times, {seconds: chart.time_name(seconds) for seconds in times}
    late = chart_svg.logarithmic(1e-6, 10.0, 1e-6)
    assert late(1e-6)[:2] == (0.0, 0.0) and late(10.0)[1] == 1.0 and late(1e-7) == (0.0, 0.0, True) and late(0.0)[2]
    stem = chart_svg.bar_parts({"value": 1e-3, "label": "1 ms", "stem": True}, 2, 0, 10, late)
    assert len(stem) == 3 and stem[0].startswith("<line ") and stem[1].startswith("<circle ") and "var(--q2)" in stem[1], stem
    start, end = f"{chart_svg.at(0):.1f}", f"{chart_svg.at(late(1e-3)[1]):.1f}"
    assert f'x1="{start}"' in stem[0] and f'x2="{end}"' in stem[0] and f'cx="{end}"' in stem[1] and start != end, stem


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
            write_run(folder, accuracy_records() + ceiling_records(), source)
            try:
                chart.draw_all(folder, os.path.join(folder, "charts"))
            except SystemExit as error:
                assert "source.txt" in str(error), (name, error)
            else:
                raise AssertionError(f"a run with {name} drew a chart")
            assert not os.path.exists(os.path.join(folder, "charts")), name
    stalled = [item for item in accuracy_records() if item["stall"] != "none"]
    runs = (("no stall", [item for item in accuracy_records() if item["stall"] == "none"]), ("no run with no stall", stalled), ("no paila", []))
    for name, records in runs:
        try:
            drawn(records + (ceiling_records() if name != "no paila" else []))
        except SystemExit as error:
            assert "the run holds no" in str(error), (name, error)
        else:
            raise AssertionError(f"a run with {name} drew each chart")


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


def test_published():
    """The workflow publishes each chart, the README shows each, and each measure runs on its own cores."""
    root = pathlib.Path(__file__).resolve().parents[2]
    names = " ".join(chart.CHARTS)
    assert f"for chart in {names}; do" in (root / ".github/workflows/compare.yml").read_text(), names
    readme = (root / "README.md").read_text()
    assert all(f"/charts/{name}-arm64.svg)" in readme for name in chart.CHARTS), names
    compare = pathlib.Path(__file__).with_name("compare.sh").read_text()
    for measure, cores in (("accuracy", "TOOL_CORES"), ('"$measure"', "CEILING_TOOL_CORES")):
        assert f'run_tool "$tool" "$rate" "$dir" "${cores}"\n  write_run_json {measure} ' in compare, cores
        assert f'_CORES" "${cores}" $(($(steal_ticks) - steal))\n' in compare, cores


def run():
    for test in (test_charts, test_no_closed_loop, test_one_core, test_shared_core, test_long_runner, test_rate_order, test_two_servers,
                 test_late_rate, test_short_run, test_late_below, test_ladder, test_median_round, test_parts, test_refused, test_source,
                 test_published):
        test()
    print("chart.py: ok")
    return 0
