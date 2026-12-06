#!/usr/bin/env python3
"""tool_output.py: reads one run of bench/compare/compare.sh, and writes its record.

A run's folder holds `run.json`, which compare.sh writes, the tool's own output, `cpu.json` from
run_timed.py, and with a capture `wire.json` from pcap_latency.py and `capture.err` from tcpdump.
A run whose servers kept their arrivals holds `arrivals.json` from arrivals.py.
Each tool reports its latency from its own origin:

- paila and oha with `--latency-correction` count from the plan, one plan for all connections.
- wrk2 counts from the plan of each connection: each one plans rate / connections from its connect.
- vegeta counts from the instant a worker takes the request, before it waits for a connection.
  Its workers grow without bound, so that instant stays near the plan while its pacer keeps up.
- k6, h2load and wrk count from the send.

Commands:

    tool_output.py result <run-dir>    writes <run-dir>/result.json and prints one line
    tool_output.py skip <run-dir>      prints the requests the tool sent before its plan
    tool_output.py verdict <run-dir>   prints `held`, `late`, `short` or `not-held` for the run's rate
    tool_output.py short <run-dir>     gives the run the measure `short`, which no ladder reads

It needs python3 alone.
"""

import csv
import json
import os
import re
import sys

import arrivals
import pcap_latency

# A run is complete when the tool completes this share of what it offers, in the time of the run.
# A rate is held when its run is complete and, in the ceiling, on time by arrivals.py's rule.
HELD_SHARE = 0.99
NANOSECONDS = 1_000_000_000
MICROSECOND_NS = 1_000
MILLISECONDS = 1_000
STATUS_OK = 200
SECONDS_BY_UNIT = {"us": 1e-6, "ms": 1e-3, "s": 1.0, "m": 60.0, "h": 3600.0}
PERCENTILE_NAMES = ("p50", "p99", "p99.9")

# Each tool's origin, then the wire's latency that the report holds the tool to, the wire's latency
# from the other origin, and the wire's latency from the tool's own kind of plan.
ORIGINS = {
    "paila": ("plan", "fromPlan", "fromSend", "fromPlan"),
    "oha": ("plan", "fromPlan", "fromSend", "fromPlan"),
    "wrk2": ("plan of each connection", "fromConnectionPlan", "fromSend", "fromConnectionPlan"),
    "vegeta": ("dispatch", "fromPlan", "fromSend", "fromPlan"),
    "k6": ("send", "fromSend", "fromPlan", "fromPlan"),
    "h2load": ("send", "fromSend", "fromConnectionPlan", "fromConnectionPlan"),
    "wrk": ("send", "fromSend", "fromPlan", "fromPlan"),
}


def read_json(path):
    with open(path) as file:
        return json.load(file)


def read_text(path):
    if not os.path.exists(path):
        return ""
    with open(path, errors="replace") as file:
        return file.read()


def time_value(number, unit):
    return float(number) * SECONDS_BY_UNIT[unit]


def parse_paila(run_dir):
    data = read_json(os.path.join(run_dir, "tool.out"))
    own = data["paila"]
    requests = own["requests"]
    latency = {name: data["latencyPercentiles"][name] for name in PERCENTILE_NAMES}
    errors = requests["failed"] + requests["refused"] + requests["unanswered"]
    notes = [f"paila's limit: {own['limit']}", f"queued: {requests['queued']}", f"backend: {own['backend']}"]
    return latency, requests["answered"], errors, data["summary"]["total"], notes


def parse_oha(run_dir):
    data = read_json(os.path.join(run_dir, "tool.out"))
    latency = {name: data["latencyPercentiles"].get(name) for name in PERCENTILE_NAMES}
    completed = sum(data.get("statusCodeDistribution", {}).values())
    errors = data.get("errorDistribution", {})
    notes = [f"{cause}: {count}" for cause, count in errors.items()]
    return latency, completed, sum(errors.values()), data["summary"]["total"], notes


def parse_wrk(run_dir):
    """wrk's and wrk2's text: the first block of percentile lines, and the count of requests."""
    text = read_text(os.path.join(run_dir, "tool.out"))
    found = {}
    for number, value, unit in re.findall(r"^\s*([\d.]+)%\s+([\d.]+)(us|ms|s|m)\s*$", text, re.M):
        name = "p" + format(float(number), "g")
        found.setdefault(name, time_value(value, unit))
    latency = {name: found.get(name) for name in PERCENTILE_NAMES}
    count = re.search(r"(\d+) requests in ([\d.]+)(us|ms|s|m)", text)
    if count is None:
        raise ValueError("no line of requests in the output")
    errors = 0
    socket = re.search(r"Socket errors: connect (\d+), read (\d+), write (\d+), timeout (\d+)", text)
    if socket:
        errors += sum(int(value) for value in socket.groups())
    other = re.search(r"Non-2xx or 3xx responses: (\d+)", text)
    if other:
        errors += int(other.group(1))
    completed = int(count.group(1)) - (int(other.group(1)) if other else 0)
    return latency, completed, errors, time_value(count.group(2), count.group(3)), []


def parse_k6(run_dir):
    data = read_json(os.path.join(run_dir, "k6-summary.json"))
    metrics = data["metrics"]
    duration = metrics["http_req_duration"]["values"]
    latency = {name: duration[f"p({name[1:]})"] / MILLISECONDS for name in PERCENTILE_NAMES}
    failed = metrics.get("http_req_failed", {}).get("values", {}).get("passes", 0)
    dropped = metrics.get("dropped_iterations", {}).get("values", {}).get("count", 0)
    completed = metrics["http_reqs"]["values"]["count"] - failed
    seconds = data["state"]["testRunDurationMs"] / MILLISECONDS
    return latency, completed, failed + dropped, seconds, [f"dropped iterations: {dropped}"]


def parse_vegeta(run_dir):
    """vegeta's results as `vegeta encode --to csv` writes them: time, code and latency in ns."""
    latencies, errors, first, last = [], 0, None, None
    with open(os.path.join(run_dir, "results.csv"), newline="") as file:
        for row in csv.reader(file):
            started, code, latency = int(row[0]), int(row[1]), int(row[2])
            first = started if first is None else min(first, started)
            last = started + latency if last is None else max(last, started + latency)
            if code == STATUS_OK:
                latencies.append(latency)
            else:
                errors += 1
    if first is None:
        raise ValueError("no result in results.csv")
    found = pcap_latency.percentiles(latencies) or {}
    latency = {name: found.get(name) for name in PERCENTILE_NAMES}
    return latency, len(latencies), errors, (last - first) / NANOSECONDS, []


def parse_h2load(run_dir):
    """h2load's log: the start in microseconds since 1970, the status and the time of a request."""
    latencies, errors = [], 0
    with open(os.path.join(run_dir, "h2load.tsv")) as file:
        for line in file:
            fields = line.split("\t")
            if len(fields) < 3:
                continue
            if fields[1] == str(STATUS_OK):
                latencies.append(int(fields[2]) * MICROSECOND_NS)
            else:
                errors += 1
    found = pcap_latency.percentiles(latencies) or {}
    latency = {name: found.get(name) for name in PERCENTILE_NAMES}
    finished = re.search(r"finished in ([\d.]+)(us|ms|s|m),", read_text(os.path.join(run_dir, "tool.out")))
    if finished is None:
        raise ValueError("no line `finished in` in the output")
    return latency, len(latencies), errors, time_value(finished.group(1), finished.group(2)), []


PARSERS = {
    "paila": parse_paila,
    "oha": parse_oha,
    "wrk2": parse_wrk,
    "k6": parse_k6,
    "vegeta": parse_vegeta,
    "h2load": parse_h2load,
    "wrk": parse_wrk,
}


def capture_dropped(run_dir):
    """The packets tcpdump says the kernel dropped, or None with no capture."""
    text = read_text(os.path.join(run_dir, "capture.err"))
    found = re.search(r"(\d+) packets? dropped by kernel", text)
    return int(found.group(1)) if found else None


def add_cost(record, cpu, run):
    """The tool's CPU time a request, its share of its cores, and the server's busy cores."""
    cpu_seconds = cpu["user"] + cpu["system"]
    tool_cores = len(run["toolCores"].split(","))
    record["cpuSeconds"] = cpu_seconds
    record["toolShare"] = cpu_seconds / (cpu["wall"] * tool_cores) if cpu["wall"] > 0 else None
    record["serverCoresBusy"] = run["serverSeconds"] / cpu["wall"] if cpu["wall"] > 0 else None
    completed = record.get("completed") or 0
    record["cpuPerRequest"] = cpu_seconds / completed if completed else None


def add_rate(record, run):
    """The rate the tool reached, over the run's seconds or the tool's own time if longer, and
    whether the run is complete."""
    completed = record.get("completed")
    duration = record.get("duration")
    if completed is None or duration is None:
        record["reachedRate"], record["complete"] = None, False
        return
    record["reachedRate"] = completed / max(run["seconds"], duration)
    record["complete"] = run["rate"] > 0 and record["reachedRate"] >= HELD_SHARE * run["rate"]


def parsed_numbers(tool, run_dir):
    """The tool's numbers from its output. They are kept in tool.json, which stands in for the
    output once compare.sh removed the tool's file of requests."""
    kept = os.path.join(run_dir, "tool.json")
    try:
        latency, completed, errors, duration, notes = PARSERS[tool](run_dir)
    except FileNotFoundError as error:
        if os.path.exists(kept):
            return read_json(kept)
        return {"error": f"{type(error).__name__}: {error}"}
    except (OSError, ValueError, KeyError, IndexError, TypeError) as error:
        return {"error": f"{type(error).__name__}: {error}"}
    numbers = {"latency": latency, "completed": completed, "errors": errors, "duration": duration, "notes": notes}
    with open(kept, "w") as file:
        json.dump(numbers, file)
        file.write("\n")
    return numbers


def build_record(run_dir):
    run = read_json(os.path.join(run_dir, "run.json"))
    tool = run["tool"]
    origin, same, other, plan = ORIGINS[tool]
    record = dict(run, origin=origin, wireSameKey=same, wireOtherKey=other, wirePlanKey=plan, notes=[])
    record.update(parsed_numbers(tool, run_dir))
    cpu_path = os.path.join(run_dir, "cpu.json")
    if os.path.exists(cpu_path):
        cpu = read_json(cpu_path)
        record["cpu"] = cpu
        add_cost(record, cpu, run)
    add_rate(record, run)
    wire_path = os.path.join(run_dir, "wire.json")
    record["wire"] = read_json(wire_path) if os.path.exists(wire_path) else None
    record["captureDropped"] = capture_dropped(run_dir)
    arrivals_path = os.path.join(run_dir, "arrivals.json")
    record["arrivals"] = read_json(arrivals_path) if os.path.exists(arrivals_path) else None
    record["held"] = record["complete"] and arrivals.on_time(record)
    return record


def summary_line(record):
    latency = record.get("latency") or {}
    p99 = latency.get("p99")
    parts = [
        f"{record['measure']:8s} {record['tool']:7s} rate {record['rate']:7d} stall {record['stall']:8s}",
        f"round {record['round']}",
        f"reached {record['reachedRate']:9.0f}" if record.get("reachedRate") is not None else "reached -",
        f"cpu/request {record['cpuPerRequest'] * 1e6:7.1f} us" if record.get("cpuPerRequest") else "cpu/request -",
        f"p99 {p99 * 1e6:9.1f} us" if p99 is not None else "p99 -",
    ]
    if record.get("error"):
        parts.append(f"error: {record['error']}")
    return "  ".join(parts)


def skip_count(run_dir):
    run = read_json(os.path.join(run_dir, "run.json"))
    if run["tool"] != "paila":
        return 0
    try:
        return read_json(os.path.join(run_dir, "tool.out"))["paila"]["preamble"]["requests"]
    except (OSError, ValueError, KeyError):
        return 0


def verdict_of(record):
    """`held`, or for a ceiling run `late` when it is complete and late and `short` when it is on
    time and not complete, or `not-held`."""
    if record.get("held"):
        return "held"
    return "late" if arrivals.late_run(record) else "short" if arrivals.short_run(record) else "not-held"


def set_aside(run_dir):
    """Gives a run the measure `short`, which no ladder reads."""
    for name in ("run.json", "result.json"):
        values = dict(read_json(os.path.join(run_dir, name)), measure="short")
        with open(os.path.join(run_dir, name), "w") as file:
            json.dump(values, file, indent=1)
            file.write("\n")


def main():
    if len(sys.argv) != 3 or sys.argv[1] not in ("result", "skip", "verdict", "short"):
        print("usage: tool_output.py result|skip|verdict|short <run-dir>", file=sys.stderr)
        return 2
    command, run_dir = sys.argv[1], sys.argv[2]
    if command == "skip":
        print(skip_count(run_dir))
        return 0
    if command == "verdict":
        print(verdict_of(read_json(os.path.join(run_dir, "result.json"))))
        return 0
    if command == "short":
        set_aside(run_dir)
        return 0
    record = build_record(run_dir)
    with open(os.path.join(run_dir, "result.json"), "w") as file:
        json.dump(record, file, indent=1)
        file.write("\n")
    print(summary_line(record))
    return 0


if __name__ == "__main__":
    sys.exit(main())
