"""report_frame.py: the sections of report.py's report that hold no measure: the machine and the
layout, the versions, what the run left out, and the limits of the report. It also holds the lists
of the ceiling's runs that ran once more, and of its late runs below a rate held.

It needs python3 alone.
"""

import arrivals

LAYOUT_SETTINGS = ("SERVER_CORES", "CAPTURE_CORE", "TOOL_CORES", "RUN_SECONDS", "CONNECTIONS", "ROUNDS")


def steal_lines(records):
    """What the kernel counted as steal time: the CPU time that the hypervisor kept from this
    machine while a tool ran. A run of an older compare.sh records none, and has no line."""
    counted = [record for record in records if record.get("stealSeconds") is not None]
    if not counted:
        return []
    most = max(counted, key=lambda record: record["stealSeconds"])
    if most["stealSeconds"] == 0:
        return ["- The kernel counted no steal time in any run. A hypervisor that reports none reads the same."]
    some = sum(1 for record in counted if record["stealSeconds"] > 0)
    total = sum(record["stealSeconds"] for record in counted)
    return [
        f"- Steal time: the hypervisor kept {total:.2f} s of CPU time from this machine, in {some} of"
        f" {len(counted)} runs. The most was {most['stealSeconds']:.2f} s, in round {most['round']} of"
        f" {most['tool']} at {most['rate']} req/s ({most['measure']})."
    ]


def short_lines(records, format_count):
    """The runs that were on time and not complete: each stays as the measure `short`, and its
    rate ran once more."""
    short = [record for record in records if record["measure"] == "short"]
    if not short:
        return []
    lines = ["These runs were on time and not complete, and the rate of each ran once more:", ""]
    for record in sorted(short, key=lambda record: (record["tool"], record["round"], record["rate"])):
        share = (record.get("reachedRate") or 0) / record["rate"]
        lines.append(f"- {record['tool']} at {format_count(record['rate'])} req/s in round {record['round']}: it completed"
                     f" {share:.1%} of its plan.")
    return lines + [""]


def late_lines(records, format_count, format_time):
    """The ceiling runs that were complete and late, below a rate that the same round held."""
    rounds = {}
    for record in records:
        if record["measure"] == "ceiling":
            rounds.setdefault((record["tool"], record["round"]), []).append(record)
    late = []
    for runs in rounds.values():
        top = max((record["rate"] for record in runs if record.get("held")), default=0)
        late += [record for record in runs if arrivals.late_run(record) and record["rate"] < top]
    if not late:
        return []
    lines = ["These runs were complete and late, below a rate that the same round held:", ""]
    for record in sorted(late, key=lambda record: (record["tool"], record["round"], record["rate"])):
        lines.append(f"- {record['tool']} at {format_count(record['rate'])} req/s in round {record['round']}: its p99 was"
                     f" {format_time(arrivals.late(record, 'p99'))} late.")
    return lines + [""]


def header_section(data):
    setting = {name: data["settings"].get(name, "?") for name in LAYOUT_SETTINGS}
    cores = data["settings"].get("CEILING_SERVER_CORES", setting["SERVER_CORES"])  # a run before CEILING_SERVER_CORES
    tool = data["settings"].get("CEILING_TOOL_CORES", setting["TOOL_CORES"])  # a run before CEILING_TOOL_CORES
    ceiling = (f"In the ceiling runs the server runs on core {cores}" if "," not in cores
               else f"In the ceiling runs one server runs on each of cores {cores}, all on one port")
    lines = ["# Load tools compared", "", "## Machine and layout", ""]
    lines += [f"- {line}" for line in data["machine"]]
    lines += [
        f"- In the accuracy runs the server runs on core {setting['SERVER_CORES']}, tcpdump on core"
        f" {setting['CAPTURE_CORE']} and each tool on cores {setting['TOOL_CORES']}. {ceiling},"
        f" and each tool on core{'s' if ',' in tool else ''} {tool}.",
        f"- Each run lasts {setting['RUN_SECONDS']} s on {setting['CONNECTIONS']} connections over h11"
        " in cleartext, one request at a time on each, against `stall_server`'s `GET /ok`.",
        f"- Rounds: {setting['ROUNDS']}. Each round runs the tools in turns.",
    ]
    lines += steal_lines(data["records"])
    lines += ["", "## Versions", ""]
    source = data.get("source") or {}
    if source:
        lines.append(f"- paila's checkout: {source.get('version', 'unknown')}, commit {source.get('commit', 'unknown')}")
    lines += [f"- {line}" for line in data["versions"]] or ["- none"]
    lines += ["", "## Left out", ""]
    lines += [f"- {line}" for line in data["missing"]] or ["- nothing"]
    return lines + [""]


def limits_section():
    return [
        "## Limits of this report",
        "",
        "- The wire's instants are those of tcpdump's tap on the loopback. A tool's own clock reads",
        "  later on a response and earlier on a send, so a tool that counts from the same origin",
        "  should report a little more than the wire, never less.",
        "- The capture costs each packet a copy in the kernel, on the core that sends it. So the",
        "  accuracy runs are slower than the others, and the CPU time comes from runs with no capture.",
        "- The wire matches h11 alone, one request at a time on a connection. A pipeline or h2 is",
        "  not matched.",
        "- The wire's plan maps the i-th send to the i-th planned instant. It starts at the latest",
        "  instant that puts no send before its planned instant. A tool that drops a request, as k6",
        "  does when all its users are busy, sends fewer requests than the plan, so the wire's",
        "  latency from the plan is then too high. The notes name such a run.",
        "- vegeta counts from the instant a worker takes a request. That is after its pacer's own",
        "  delay and before the wait for a free connection, so no wire origin is the same as its own.",
        "- A tool whose rate reaches its limit is held to the ceiling's verdict, and not to its CPU",
        "  share: a paila worker reads busy from 5,000 req/s, by decision 28.",
        "- wrk2 and h2load plan each connection apart, so their wire plan is each connection's.",
        "  wrk2 sends with a timer of a millisecond. h2load's p99 is near 10 ms late from 5,000",
        "  req/s, which reads as a send in ticks of 10 ms.",
        "- wrk2's loop at times waits 1 s at its start, and its run then sends for 9 s of 10 s. Such a",
        "  run is on time and not complete, and its rate runs once more.",
        "- A server's instant of an arrival is later than the send by the server's own wait. So a",
        "  tool's lateness at the servers reads too high where the servers are full, and the notes",
        "  name such a run.",
        "- One `stall_server` fills its core near 160,000 req/s, so the ceiling runs one server on each",
        "  core of `CEILING_SERVER_CORES`. Past what they hold, the limit is the servers'. The column of",
        "  the servers' cores says when.",
        "",
    ]
