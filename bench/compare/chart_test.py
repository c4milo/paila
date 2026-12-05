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


def accuracy_records():
    """paila reports the wire's wait. oha reports 1/100 of its p99 and half of its p99.9, and at
    10,000 req/s it sends 90% of its plan."""
    records = []
    for tool, origin, p99, p999 in (("paila", "plan", 1.0, 1.0), ("oha", "send", 0.01, 0.5)):
        for rate in (1000, 10000):
            for stall in ("none", STALL):
                sent = rate * 10 * (0.9 if (tool, rate) == ("oha", 10000) else 1.0)
                wire = {"requests": sent, "fromPlan": {"p99": 0.04, "p99.9": 0.05}, "fromSend": {"p99": 0.0004, "p99.9": 0.025}}
                records.append(
                    record("accuracy", tool, rate, stall, origin=origin, latency={"p99": 0.04 * p99, "p99.9": 0.05 * p999},
                           wire=wire, wireSameKey="fromPlan" if origin == "plan" else "fromSend", wirePlanKey="fromPlan")
                )
    return records


def ceiling_records(server_cores="0", server_busy=0.99):
    """paila holds each rate with its 2 cores busy. oha holds 10,000 req/s and reaches 30,000 at
    50,000. wrk reaches 100,000 with a closed loop."""
    records = [record("closed", "wrk", 0, reachedRate=100000.0)]
    for tool, share in (("paila", 0.99), ("oha", 0.25)):
        for rate, held in ((1000, True), (10000, True), (50000, tool == "paila")):
            records.append(record("ceiling", tool, rate, held=held, toolShare=share, toolCores="2,3", serverCores=server_cores,
                                  reachedRate=float(rate if held else 30000), serverCoresBusy=server_busy))
    return records


def write_run(folder, records, source=SOURCE):
    for index, item in enumerate(records):
        os.makedirs(os.path.join(folder, "runs", str(index)), exist_ok=True)
        pathlib.Path(folder, "runs", str(index), "result.json").write_text(json.dumps(item))
    pathlib.Path(folder, "machine.txt").write_text("cpu: Neoverse-N2\nhost: ubuntu-24.04-arm\n")
    pathlib.Path(folder, "settings.env").write_text("ROUNDS=1\nRUN_SECONDS=10\nCONNECTIONS=32\nTOOL_CORES=2,3\n")
    if source is not None:
        pathlib.Path(folder, "source.txt").write_text(source)


def drawn(records, source=SOURCE):
    with tempfile.TemporaryDirectory() as folder:
        write_run(folder, records, source)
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
        assert "read the order of the tools, not a speed" in lines[-1] and "µs" not in svg, name
        assert lines[-2].startswith("Each run: 10 s over HTTP/1.1 on the loopback, on 32 connections"), (name, lines)
        assert lines[-2].endswith("The tool has 2 cores."), (name, lines)
        assert texts(svg, "row") == ["paila", "oha"] * (2 if name == "accuracy" else 1), (name, texts(svg, "row"))
    accuracy = charts["accuracy"]
    stall = "with a stall of 50 ms every 1,000 ms"
    assert texts(accuracy, "panel") == [f"The p99, {stall}", f"The p99.9, {stall}"], texts(accuracy, "panel")
    assert texts(accuracy, "val") == ["1×", "1×", "0.01×", "0.01× †", "1×", "1×", "0.5×", "0.5× †"], texts(accuracy, "val")
    assert texts(accuracy, "tick")[:5] == ["0.001×", "0.01×", "0.1×", "1×", "10×"], texts(accuracy, "tick")
    assert "from the plan" in texts(accuracy, "tick") and "from the send" in texts(accuracy, "tick")
    assert texts(accuracy, "legend") == ["1,000 req/s", "10,000 req/s"]
    cpu = charts["cpu"]
    assert texts(cpu, "val") == ["1.98", "1.98", "1.98", "0.50", "0.50", "0.50, not held"], texts(cpu, "val")
    assert texts(cpu, "tick") == ["0", "1 core", "2 cores"], texts(cpu, "tick")
    rate = charts["rate"]
    assert texts(rate, "val") == ["≥ 50% · 50,000 req/s", "10% · 10,000 req/s *"], texts(rate, "val")
    assert texts(rate, "tick") == ["0%", "25%", "50%", "75%", "100%"], texts(rate, "tick")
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
    """The CPU chart keeps the 1-2-5 rates, and a round that held no rate counts as 0 in the median."""
    ladder = (1000, 10000, 50000, 100000, 125000, 150000, 175000, 200000, 250000, 300000)
    charts = drawn(accuracy_records() + ladder_records([ladder[:4], ladder, ()]))
    rates = ["1,000", "10,000", "50,000", "100,000", "200,000"]
    assert texts(charts["cpu"], "legend") == [f"{rate} req/s" for rate in rates], texts(charts["cpu"], "legend")
    assert texts(charts["rate"], "val") == ["≥ 300,000 req/s", "100,000 req/s"], texts(charts["rate"], "val")
    assert charts["rate"].count("<circle") == 6, "a dot for each of the three rounds of each tool"
    row = report.ceiling_row("oha", oha_held([ladder[:4], ladder, ()]))
    assert row[1] == "100,000 (rounds: 100,000, 300,000, none)", row
    assert report.held_median(oha_held([ladder[:4], ladder])) == 100000
    assert report.held_median(oha_held([ladder[:4], (), ()])) is None
    assert report.ceiling_row("oha", oha_held([(), ()]))[1] == "none (rounds: none, none)"
    off_series = [30000, 40000, 60000, 70000, 80000, 90000, 300000, 400000]
    assert chart.cpu_rates(off_series) == off_series[: chart_svg.MAX_SERIES] and chart_svg.MAX_SERIES == 5


def test_median_round():
    """Of three rounds that held the same rate, the median round is the one with the median reach."""
    ladder = (1000, 10000, 50000, 100000, 125000)
    held, failed = chart.median_round(oha_held([ladder[:4]] * 3, [110000, 130000, 120000], ladder))
    assert (held, failed["rate"], failed["reachedRate"]) == (100000, 125000, 120000.0), (held, failed)
    held, failed = chart.median_round(oha_held([ladder[:4], ladder, ladder]))
    assert (held, failed) == (125000, None), "two rounds of three held the ladder's top"


def test_parts():
    """The logarithmic axis, the marks past its ends, and a ramp of one hue for each count of series."""
    scale = chart_svg.log_ratio(0.001, 10.0)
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
    for name, records in (("no stall", [item for item in accuracy_records() if item["stall"] == "none"]), ("no paila", [])):
        try:
            drawn(records + (ceiling_records() if name == "no stall" else []))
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


def run():
    for test in (test_charts, test_no_closed_loop, test_rate_order, test_two_servers, test_ladder, test_median_round, test_parts,
                 test_refused, test_source):
        test()
    print("chart.py: ok")
    return 0
