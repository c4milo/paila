"""The report of bench/ceiling_ladder.sh: check 4 of docs/design.md §14, paila's ceiling.

    python3 bench/ceiling_ladder_report.py <out-dir> <report.md>
    python3 bench/ceiling_ladder_report.py --test

Check 4's rule is the one that colibri's bench/report_latency_paila.py applies to step 10's run: a
rate holds when paila reached `REACHED_SHARE` of it in each round, the median p99.9 of its own send
lateness stayed under `LATENESS_BOUND_US`, and paila named itself the limit in no more than half
the rounds. The ceiling is the highest rate that holds. The report also gives the servers' cores
busy, so a reader sees that no server set the limit.
"""

import json
import pathlib
import statistics
import sys
import tempfile

# Check 4: the p99.9 of paila's own send lateness, in microseconds, under which a rate holds.
LATENESS_BOUND_US = 100.0
# The share of the rate that paila must reach in each round.
REACHED_SHARE = 0.95
# Check 4's targets on 2 of the judge's cores, in requests a second, as the owner set them on
# 2026-12-03 (docs/design.md §14).
TARGETS = {"h11": 80_000, "h2": 120_000, "h2-tls": 120_000, "h3": 40_000}
PROTOCOL_ORDER = ["h11", "h2", "h2-tls", "h3"]
US = 1_000_000.0


def servers_figures(path):
    """The servers' CPU seconds and the load's wall seconds, from a `<rate>.servers` file."""
    words = path.read_text().split()
    pairs = dict(zip(words[::2], words[1::2]))
    return float(pairs["servers_seconds"]), float(pairs["wall_seconds"])


def figures_of(path, servers_count):
    data = json.loads(path.read_text())
    own = data["paila"]
    answered = own["requests"]["answered"]
    cpu = sum(worker["seconds"] for worker in own["workerCpu"])
    servers_seconds, wall_seconds = servers_figures(path.with_suffix(".servers"))
    return {
        "rps": data["summary"]["requestsPerSec"],
        "own p99.9": own["sendLatenessNotQueuedPercentiles"]["p99.9"] * US,
        "late": own["limitSignals"]["lateShare"],
        "waited": own["limitSignals"]["waitedShare"],
        "limit": own["limit"],
        "cpu": cpu / answered * US if answered else float("inf"),
        "servers busy": servers_seconds / wall_seconds / servers_count if wall_seconds else 0.0,
    }


def read(out):
    """{(protocol, rate): [the figures of each round]}, and the count of servers."""
    settings = pathlib.Path(out, "settings.env").read_text()
    cores = next(line for line in settings.splitlines() if line.startswith("SERVER_CORES="))
    servers_count = len(cores.split("=", 1)[1].strip('"').split())
    loads = {}
    # The warm-up's `warmup/<protocol>.json` sits one folder higher, so this pattern leaves it out.
    for path in sorted(pathlib.Path(out).glob("*/*/*.json")):
        protocol = path.parts[-3]
        loads.setdefault((protocol, int(path.stem)), []).append(figures_of(path, servers_count))
    return loads, servers_count


def spread(values, form):
    return f"{form.format(statistics.median(values))} ({form.format(min(values))}–{form.format(max(values))})"


def limits(rounds):
    named = [figures["limit"] for figures in rounds]
    return ", ".join(f"{name} {named.count(name)}" for name in sorted(set(named)))


def held(rounds, rate):
    if any(figures["rps"] < REACHED_SHARE * rate for figures in rounds):
        return False
    if statistics.median(figures["own p99.9"] for figures in rounds) >= LATENESS_BOUND_US:
        return False
    return 2 * sum(figures["limit"] == "tool" for figures in rounds) <= len(rounds)


def ceiling(loads, protocol):
    kept = [rate for (p, rate) in loads if p == protocol and held(loads[(p, rate)], rate)]
    return max(kept) if kept else None


def protocol_table(loads, protocol):
    lines = [f"## {protocol}", "",
             "| Rate | Reached req/s | Own lateness p99.9 µs | Late share | Waited share | Verdict | Servers' cores busy | paila CPU µs a request | Holds |",
             "|---|---|---|---|---|---|---|---|---|"]
    for rate in sorted(rate for (p, rate) in loads if p == protocol):
        rounds = loads[(protocol, rate)]
        cells = [spread([f["rps"] for f in rounds], "{:.0f}"), spread([f["own p99.9"] for f in rounds], "{:.0f}"),
                 spread([f["late"] for f in rounds], "{:.3f}"), spread([f["waited"] for f in rounds], "{:.3f}"),
                 limits(rounds), spread([f["servers busy"] for f in rounds], "{:.2f}"),
                 spread([f["cpu"] for f in rounds], "{:.1f}"), "yes" if held(rounds, rate) else "no"]
        lines.append(f"| {rate} | " + " | ".join(cells) + " |")
    return lines + [""]


def check_four(loads, protocols):
    lines = ["## Check 4: paila's ceiling", "",
             f"The highest rate at which paila reached {REACHED_SHARE:.0%} of the rate in each round, the median "
             f"p99.9 of its own send lateness stayed under {LATENESS_BOUND_US:.0f} µs, and paila named itself the "
             "limit in no more than half the rounds.", "",
             "| Protocol | Ceiling | Target | Met |", "|---|---|---|---|"]
    for protocol in protocols:
        found = ceiling(loads, protocol)
        target = TARGETS.get(protocol)
        shown = f"{found} req/s" if found else "none"
        met = "yes" if found and target and found >= target else "no"
        lines.append(f"| {protocol} | {shown} | {target} req/s | {met} |")
    return lines + [""]


def report(out):
    loads, servers_count = read(out)
    protocols = [p for p in PROTOCOL_ORDER if any(key[0] == p for key in loads)]
    machine = pathlib.Path(out, "machine.txt").read_text().strip().splitlines()
    lines = ["# paila's ceiling (check 4)", ""] + [f"- {line}" for line in machine]
    lines += [f"- {servers_count} stall_server processes on one port, one on each core of SERVER_CORES, and "
              "paila on the cores of TOOL_CORES (bench/ceiling_ladder.sh).",
              "- Medians of the rounds, with the lowest and the highest round in parentheses.", ""]
    lines += check_four(loads, protocols)
    for protocol in protocols:
        lines += protocol_table(loads, protocol)
    return "\n".join(lines)


def write_load(out, protocol, round_, rate, rps, own_us, limit="none", servers_seconds=1.0):
    """paila's JSON of one load and its `.servers` file, with the figures this report reads."""
    path = pathlib.Path(out, protocol, str(round_), f"{rate}.json")
    path.parent.mkdir(parents=True, exist_ok=True)
    data = {"summary": {"requestsPerSec": rps},
            "paila": {"requests": {"answered": 1000},
                      "sendLatenessNotQueuedPercentiles": {"p99.9": own_us / US},
                      "limitSignals": {"lateShare": 0.01, "waitedShare": 0.02}, "limit": limit,
                      "workerCpu": [{"seconds": 0.25}, {"seconds": 0.25}]}}
    path.write_text(json.dumps(data))
    path.with_suffix(".servers").write_text(f"servers_seconds {servers_seconds} wall_seconds 5.0 status 0\n")


def test():
    with tempfile.TemporaryDirectory() as out:
        pathlib.Path(out, "settings.env").write_text('SERVER_CORES="0 1"\n')
        pathlib.Path(out, "machine.txt").write_text("cpu: test\n")
        # A warm-up is not counted, however late: the script writes it as warmup/<protocol>.json.
        write_load(out, "warmup", "h2", 1000, 1000, 9000)
        warmup = pathlib.Path(out, "warmup")
        for suffix in (".json", ".servers"):
            pathlib.Path(warmup, "h2", "1000" + suffix).rename(pathlib.Path(warmup, "h2" + suffix))
        pathlib.Path(warmup, "h2").rmdir()
        for round_ in (1, 2, 3):
            # h2 holds 160000 and 200000. At 240000 its median lateness passes the bound, and at
            # 280000 one round reaches too little. h3 names itself the limit in two rounds of three
            # at 80000, where its lateness stays under the bound. h11 holds 40000, under its target.
            write_load(out, "h2", round_, 160000, 160000, 40, servers_seconds=5.0)
            write_load(out, "h2", round_, 200000, 199000, 90 + round_)
            write_load(out, "h2", round_, 240000, 240000, 150 if round_ > 1 else 20)
            write_load(out, "h2", round_, 280000, 250000 if round_ == 2 else 280000, 20)
            write_load(out, "h3", round_, 40000, 40000, 20)
            write_load(out, "h3", round_, 80000, 80000, 20, limit="tool" if round_ > 1 else "none")
            write_load(out, "h11", round_, 40000, 40000, 20)
        text = report(out)
    assert "| h11 | 40000 req/s | 80000 req/s | no |" in text, text
    assert "| h2 | 200000 req/s | 120000 req/s | yes |" in text, text
    assert "| h3 | 40000 req/s | 40000 req/s | yes |" in text, text
    # 5 CPU seconds over 5 wall seconds on 2 servers is half of each core.
    assert "| 160000 | 160000 (160000–160000) | 40 (40–40) | 0.010 (0.010–0.010) | 0.020 (0.020–0.020) | none 3 | 0.50 (0.50–0.50) | 500.0 (500.0–500.0) | yes |" in text, text
    assert "| 240000 |" in text and "| none 3 | 0.10 (0.10–0.10) | 500.0 (500.0–500.0) | no |" in text, text
    assert "| 80000 |" in text and "| none 1, tool 2 |" in text, text
    assert "warmup" not in text and "| 1000 |" not in text, text
    print("ceiling_ladder_report.py: the test passed")


def main():
    if sys.argv[1:] == ["--test"]:
        test()
        return
    out, destination = sys.argv[1], sys.argv[2]
    pathlib.Path(destination).write_text(report(out) + "\n")


if __name__ == "__main__":
    main()
