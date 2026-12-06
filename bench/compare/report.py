#!/usr/bin/env python3
"""report.py: writes the Markdown report of a run of bench/compare/compare.sh.

It reads <out-dir>/runs/*/result.json, which tool_output.py writes, and the machine, the
settings, the versions and the missing tools that compare.sh records. With more than one round,
each cell is the median of the rounds, and the CPU time a request also gives the least and the
most. Each number in the report comes from the files of the run.

    report.py <out-dir> <report.md>

It needs python3 alone.
"""

import glob
import json
import math
import os
import statistics
import sys

import arrivals
import report_frame

MICROSECOND = 1e-6
MILLISECOND = 1e-3
SIGNIFICANT_DIGITS = 3
PERCENT = 100
# A server's core counts as full past this share, so a rate it did not hold may be its limit.
FULL_SHARE = 0.95
PERCENTILE_NAMES = ("p50", "p99", "p99.9")
WIRE_KEY_NAMES = {
    "fromPlan": "the plan",
    "fromConnectionPlan": "each connection's plan",
    "fromSend": "the send",
}


def read_lines(path):
    if not os.path.exists(path):
        return []
    with open(path) as file:
        return [line.rstrip("\n") for line in file if line.strip()]


def load(out_dir):
    records = []
    for path in sorted(glob.glob(os.path.join(out_dir, "runs", "*", "result.json"))):
        with open(path) as file:
            records.append(json.load(file))
    settings = dict(line.split("=", 1) for line in read_lines(os.path.join(out_dir, "settings.env")))
    return {
        "records": records,
        "machine": read_lines(os.path.join(out_dir, "machine.txt")),
        "settings": settings,
        "versions": read_lines(os.path.join(out_dir, "versions.txt")),
        "missing": read_lines(os.path.join(out_dir, "missing.txt")),
        "source": dict(line.split("=", 1) for line in read_lines(os.path.join(out_dir, "source.txt")) if "=" in line),
    }


def median(values):
    values = [value for value in values if value is not None]
    return statistics.median(values) if values else None


def format_time(seconds):
    if seconds is None:
        return "-"
    if abs(seconds) < MILLISECOND:
        return f"{seconds / MICROSECOND:.{SIGNIFICANT_DIGITS}g} µs"
    if abs(seconds) < 1:
        return f"{seconds / MILLISECOND:.{SIGNIFICANT_DIGITS}g} ms"
    return f"{seconds:.{SIGNIFICANT_DIGITS}g} s"


def format_count(value):
    return "-" if value is None else f"{round(value):,}"


def rate_list(text):
    rates = [f"{int(rate):,}" for rate in text.split()]
    return ", ".join(rates[:-1]) + " and " + rates[-1] if len(rates) > 1 else "".join(rates)


def table(header, rows):
    lines = ["| " + " | ".join(header) + " |", "|" + "|".join(" --- " for _ in header) + "|"]
    lines.extend("| " + " | ".join(str(cell).replace("|", "\\|") for cell in row) + " |" for row in rows)
    return lines


def group(records, measure):
    """The records of one measure by tool, rate and stall, in the order of the tools' first run."""
    groups = {}
    for record in records:
        if record["measure"] == measure:
            groups.setdefault((record["tool"], record["rate"], record["stall"]), []).append(record)
    return groups


def wire_value(records, key_field, name):
    """The median over the rounds of a wire percentile, from the origin a field names."""
    values = []
    for record in records:
        wire = record.get("wire") or {}
        section = wire.get(record[key_field]) or {}
        values.append(section.get(name))
    return median(values)


def tool_value(records, name):
    return median([(record.get("latency") or {}).get(name) for record in records])


def accuracy_notes(records, rate, seconds):
    notes = []
    dropped = sum(record.get("captureDropped") or 0 for record in records)
    if dropped:
        notes.append(f"the capture dropped {dropped:,} packets")
    requests = median([(record.get("wire") or {}).get("requests") for record in records])
    planned = rate * seconds
    if requests is not None and abs(requests - planned) > planned / PERCENT:
        notes.append("the wire's count is off the plan's by more than 1%")
    for record in records:
        notes.extend(
            note
            for note in record.get("notes", [])
            if note.startswith("dropped iterations") and not note.endswith(" 0")
        )
        if record.get("error"):
            notes.append(f"round {record['round']}: {record['error']}")
    return "; ".join(dict.fromkeys(notes))


def stall_title(stall):
    if stall == "none":
        return "no stall"
    return "a stall of {:,} ms every {:,} ms".format(*map(int, stall.split("/")))


def stalls_in_order(keys):
    """Each stall once, with no stall first."""
    return sorted(dict.fromkeys(key[2] for key in keys), key=lambda stall: stall != "none")


def accuracy_row(tool, rate, records, seconds):
    first = records[0]
    requests = median([(record.get("wire") or {}).get("requests") for record in records])
    row = [tool, format_count(rate), first["origin"], f"{format_count(requests)} of {format_count(rate * seconds)}"]
    for name in PERCENTILE_NAMES:
        row += [format_time(tool_value(records, name)), format_time(wire_value(records, "wireSameKey", name))]
    other = WIRE_KEY_NAMES.get(first["wireOtherKey"], first["wireOtherKey"])
    row += [
        f"{format_time(wire_value(records, 'wireOtherKey', 'p99.9'))} from {other}",
        accuracy_notes(records, rate, seconds),
    ]
    return row


def accuracy_section(data):
    groups = group(data["records"], "accuracy")
    if not groups:
        return ["## Reported latency against the wire", "", "No accuracy run is in this report.", ""]
    seconds = int(data["settings"].get("RUN_SECONDS", "0"))
    lines = [
        "## Reported latency against the wire",
        "",
        "Each tool's own percentiles beside the wire's, from the capture of the loopback. The wire",
        "columns count from the plan for a tool that counts from a plan or from its dispatch, and from",
        "the send for a tool that counts from the send. The last but one column counts from the other",
        "origin, and so shows what the tool's own origin leaves out. Each row is the median of the",
        "rounds.",
        "",
    ]
    header = ["Tool", "Rate", "Tool counts from", "Requests on the wire"]
    for name in PERCENTILE_NAMES:
        header += [f"{name} tool", f"{name} wire"]
    header += ["p99.9 wire, other origin", "Notes"]
    for stall in stalls_in_order(groups):
        lines += [f"### Server with {stall_title(stall)}", ""]
        rows = [
            accuracy_row(tool, rate, records, seconds)
            for (tool, rate, key_stall), records in groups.items()
            if key_stall == stall
        ]
        rows.sort(key=lambda row: int(row[1].replace(",", "")))
        lines += table(header, rows) + [""]
    return lines


def cost_cell(records):
    values = [record.get("cpuPerRequest") for record in records if record.get("cpuPerRequest")]
    if not values:
        return "-"
    cell = format_time(statistics.median(values))
    if len(values) > 1:
        cell += f" ({format_time(min(values))} to {format_time(max(values))})"
    return cell


def cost_section(data):
    groups = group(data["records"], "ceiling")
    lines = [
        "## CPU time a request",
        "",
        "The tool's user and system time, divided by the requests it completed, from the runs of the",
        "ceiling with no capture. With more rounds, the cell gives the median and then the range.",
        "A paila worker polls its loop for the last 200 µs before each planned instant (decision 28",
        "of docs/decisions.md). From 5,000 req/s a worker it never blocks, so there its time a",
        "request is mostly that poll, and it falls as the rate rises.",
        "",
    ]
    if groups:
        rates = sorted({key[1] for key in groups})
        tools = list(dict.fromkeys(key[0] for key in groups))
        rows = [[tool] + [cost_cell(groups.get((tool, rate, "none"), [])) for rate in rates] for tool in tools]
        lines += table(["Tool"] + [f"{rate:,} req/s" for rate in rates], rows) + [""]
    closed = group(data["records"], "closed").get(("wrk", 0, "none"), [])
    if closed:
        reached = median([record.get("reachedRate") for record in closed])
        p99 = median([(record.get("latency") or {}).get("p99") for record in closed])
        lines += [
            "wrk, a closed loop, as fast as it can on the same connections:",
            "",
            *table(
                ["Tool", "Rate reached", "CPU time a request", "p99 from the send", "Tool's cores busy"],
                [
                    [
                        "wrk",
                        format_count(reached),
                        cost_cell(closed),
                        format_time(p99),
                        f"{median([r.get('toolShare') for r in closed]) or 0:.2f}",
                    ]
                ],
            ),
            "",
        ]
    return lines


def ladder_of_round(records):
    """The highest rate held in one round, and the first record above it whose rate was not held.
    A late rate below the highest rate held does not end the ladder (decision 35 as amended)."""
    records = sorted(records, key=lambda record: record["rate"])
    held = max((record["rate"] for record in records if record.get("held")), default=None)
    failed = next((record for record in records if not record.get("held") and record["rate"] > (held or 0)), None)
    return held, failed


def server_cores(record):
    return len(str(record.get("serverCores", "0")).split(","))


def server_full(record):
    busy = record.get("serverCoresBusy")
    return busy is not None and busy >= FULL_SHARE * server_cores(record)


def ladders(records):
    """The ladder of each round: its highest rate held and its first record not held."""
    by_round = {}
    for record in records:
        by_round.setdefault(record["round"], []).append(record)
    return [ladder_of_round(round_records) for _, round_records in sorted(by_round.items())]


def median_round(records):
    """The median round: (rate held, first record not held). It has the low median of the highest
    rates held, and among the rounds with that rate, the low median of the rates reached after it.
    A round that held each rate of the ladder has no record not held, and counts as the highest."""
    rounds = sorted(ladders(records), key=lambda ladder: ladder[0] or 0)
    held = rounds[(len(rounds) - 1) // 2][0]
    same = [ladder for ladder in rounds if ladder[0] == held]
    same.sort(key=lambda ladder: math.inf if ladder[1] is None else ladder[1].get("reachedRate") or 0)
    return same[(len(same) - 1) // 2]


def held_median(records):
    """The low median of the rounds' highest rates held, with 0 for a round that held no rate."""
    return (median_round(records)[0] if records else None) or None


def ceiling_row(tool, records):
    """A tool's row: the median round's rate held and its first rate not held, as in the rate chart."""
    held = [ladder[0] for ladder in ladders(records)]
    held_cell = format_count(rate) if (rate := held_median(records)) else "none"
    if len(held) > 1:
        held_cell += " (rounds: " + ", ".join(format_count(value) if value else "none" for value in held) + ")"
    first = median_round(records)[1]
    if first is None:
        return [tool, held_cell, "none: the ladder's top was held", "-", "-", "-", ""]
    reached = f"{format_count(first.get('reachedRate'))} ({(first.get('reachedRate') or 0) / first['rate']:.1%})"
    full = "the server's core was full" if server_cores(first) == 1 else "the servers' cores were full"
    notes = [full] if server_full(first) else []
    if first.get("complete"):
        notes.append(arrivals.late_note(first, format_time))
    if arrivals.short_run(first):
        notes.append("on time, so it sent for a part of its seconds")
    note = first.get("error") or "; ".join(notes)
    busy = ["-" if first.get(name) is None else f"{first[name]:.2f}" for name in ("toolShare", "serverCoresBusy")]
    return [tool, held_cell, format_count(first["rate"]), reached] + busy + [note]


def ceiling_section(data):
    groups = group(data["records"], "ceiling")
    settings = data["settings"]
    lines = [
        "## The highest rate held",
        "",
        f"Each tool runs the rates {rate_list(settings.get('CEILING_RATES', ''))} req/s, from the lowest.",
        "A rate is held when the tool completes 99% of the requests it offers, in the run's seconds or in its own time",
        f"if that is longer, and the p99 of its requests reaches the servers {format_time(arrivals.LATE_MOST)} late at most. A round stops",
        "raising a tool's rate at the first rate it does not complete. The tool's rate held is the highest that was",
        "complete and on time. A run that is on time and not complete sent for a part of its seconds, and its rate",
        "runs once more. The columns after the second describe the median round's first rate not held, as the rate",
        "chart does. Each tool's cores busy is its CPU time over its wall time and its cores, and the servers' is their",
        "CPU time over the tool's wall time.",
        "",
    ]
    if not groups:
        return lines + ["No ceiling run is in this report.", ""]
    by_tool = {}
    for (tool, _, _), records in groups.items():
        by_tool.setdefault(tool, []).extend(records)
    header = ["Tool", "Highest rate held", "First rate not held", "Reached there", "Tool's cores busy",
              "Servers' cores busy", "Notes"]
    rows = [ceiling_row(tool, records) for tool, records in by_tool.items()]
    frame = report_frame.short_lines(data["records"], format_count) + report_frame.late_lines(data["records"], format_count, format_time)
    return lines + table(header, rows) + [""] + frame


def arrivals_section(data):
    """How late each tool's requests reached the servers: against the wire where a capture ran,
    and in the ceiling runs, which have none."""
    lines = [
        "## How late each tool sends, at the servers",
        "",
        "Each server keeps the instant at which it starts to answer each request. A request's lateness",
        "is the time from its planned instant to that instant, by the tool's own kind of plan, as the",
        "wire's lateness is. It adds the server's own wait to the wire's, so it reads a little high.",
        "",
    ]
    calibration = arrivals.calibration_rows(data["records"])
    by_tool = {}
    for (tool, _, _), records in group(data["records"], "ceiling").items():
        if any(record.get("arrivals") for record in records):
            by_tool.setdefault(tool, []).extend(records)
    if not calibration and not by_tool:
        return []
    if calibration:
        lines += ["The accuracy runs with no stall hold it to the wire's:", ""]
        rows = [[tool, format_count(rate), format_time(wire), format_time(servers)] for tool, rate, wire, servers in calibration]
        lines += table(["Tool", "Rate", "p99 late at the wire", "p99 late at the servers"], rows) + [""]
    if by_tool:
        limits = [format_time(limit) for limit in arrivals.LIMITS]
        lines += [
            f"The ceiling runs have no capture. A rate is held there with a p99 late of {format_time(arrivals.LATE_MOST)} at most.",
            f"The last columns give the highest rate that a tool holds with a limit of {' and of '.join(limits)}, as the",
            "median of the rounds.",
            "",
        ]
        rows = []
        for tool, records in by_tool.items():
            held = held_median(records)
            p99, worst = arrivals.late_at(records, held)
            under = [format_count(rate) if (rate := arrivals.held_under(records, limit)) else "none" for limit in arrivals.LIMITS]
            rows.append([tool, format_count(held or 0), format_time(p99), format_time(worst)] + under)
        header = ["Tool", "Highest rate held", "p99 late there", "Worst late there"] + [f"Held, late {limit} at most" for limit in limits]
        lines += table(header, rows) + [""]
    return lines


def compare_to_paila(values, lower_is_better, show):
    """The tools ahead of paila, level with it and behind it, by the value each one shows."""
    own = values.get("paila")
    if own is None or len(values) < 2:
        return None
    ahead, level, behind = [], [], []
    for tool, value in values.items():
        if tool == "paila" or value is None:
            continue
        if show(value) == show(own):
            level.append(tool)
        elif (value < own) == lower_is_better:
            ahead.append(tool)
        else:
            behind.append(tool)
    return ahead, level, behind


def standing_line(subject, values, lower_is_better, show):
    standing = compare_to_paila(values, lower_is_better, show)
    if standing is None:
        return None
    ahead, level, behind = standing
    shown = ", ".join(f"{tool} {show(value)}" for tool, value in values.items() if value is not None)
    return (
        f"- {subject}: {shown}. Ahead of paila: {', '.join(ahead) or 'none'}."
        f" Level: {', '.join(level) or 'none'}. Behind paila: {', '.join(behind) or 'none'}."
    )


def accuracy_errors(groups, stall, rate, key_field):
    """Each tool's p99.9 over the wire's from the origin a field names, less one, by its size."""
    values = {}
    for (tool, key_rate, key_stall), records in groups.items():
        if key_rate == rate and key_stall == stall:
            tool_p999 = tool_value(records, "p99.9")
            wire_p999 = wire_value(records, key_field, "p99.9")
            values[tool] = abs(tool_p999 / wire_p999 - 1) if tool_p999 and wire_p999 else None
    return values


def percent(value):
    return f"{value:.0%}"


def accuracy_lines(data):
    accuracy = group(data["records"], "accuracy")
    lines = []
    for stall in stalls_in_order(accuracy):
        for rate in sorted({key[1] for key in accuracy if key[2] == stall}):
            lines += accuracy_lines_at(accuracy, stall, rate)
    return lines


def accuracy_lines_at(accuracy, stall, rate):
    lines = []
    for key_field, against in (
        ("wireSameKey", "the wire the table holds it to"),
        ("wirePlanKey", "the wire from its plan"),
    ):
        line = standing_line(
            f"Error of the p99.9 against {against}, {stall_title(stall)}, {rate:,} req/s",
            accuracy_errors(accuracy, stall, rate, key_field),
            True,
            percent,
        )
        if line:
            lines.append(line)
    return lines


def standing_section(data):
    lines = [
        "## Where paila wins and where it loses",
        "",
        "Each line names each tool's value, then the tools ahead of paila, level with it and behind",
        "it. Lower is better for the CPU time and for the error, and higher is better for the rate",
        "held. The error is the distance of the tool's p99.9 from the wire's, as a share of the",
        "wire's. Against the wire from its plan, a tool that counts from the send leaves out each",
        "wait before a send.",
        "",
    ]
    intro_len = len(lines)
    ceiling = group(data["records"], "ceiling")
    for rate in sorted({key[1] for key in ceiling}):
        values = {
            tool: median([r.get("cpuPerRequest") for r in records])
            for (tool, key_rate, _), records in ceiling.items()
            if key_rate == rate
        }
        line = standing_line(f"CPU time a request at {rate:,} req/s", values, True, format_time)
        if line:
            lines.append(line)
    held = {}
    for (tool, _, _), records in ceiling.items():
        held.setdefault(tool, []).extend(records)
    values = {tool: held_median(records) for tool, records in held.items()}
    line = standing_line("Highest rate held, the median of the rounds", values, False, format_count)
    if line:
        lines.append(line)
    lines += accuracy_lines(data)
    if len(lines) == intro_len:
        lines.append("- No measure holds paila and another tool.")
    return lines + [""]


def main():
    if len(sys.argv) != 3:
        print("usage: report.py <out-dir> <report.md>", file=sys.stderr)
        return 2
    data = load(sys.argv[1])
    lines = report_frame.header_section(data) + accuracy_section(data) + cost_section(data)
    lines += ceiling_section(data) + arrivals_section(data) + standing_section(data) + report_frame.limits_section()
    with open(sys.argv[2], "w") as file:
        file.write("\n".join(lines).rstrip("\n") + "\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
