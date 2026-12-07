"""The still of the walkthrough, which the README and the guide show.

`write(session, out_dir)` writes <out_dir>/stall.svg: the latency at each percentile of the run
`stall_json`, timed from the plan and from the send, with each p99 marked. Each number in it comes
from that run of session.json, and the chart names the version, the machine and the day of the
recording. It needs python3 alone.

The chart takes the surfaces, the inks and the fonts of bench/compare/chart_svg.py, so it reads as
one set with the comparison's charts. Its two series are categorical: blue and orange, which passed
a palette validator's checks on both surfaces. The orange stays under 3:1 against the light
surface, so each line carries a label at its p99.
"""

import html
import math
import re

RUN = "stall_json"
WIDTH, HEIGHT, PAD = 840, 480, 24
PLOT_LEFT, PLOT_RIGHT, PLOT_TOP, PLOT_BOTTOM = 84, WIDTH - 48, 150, 410
# The x axis: a percentile q sits at -log10(1 - q), so 90%, 99% and 99.9% sit one step apart.
# The tick 50% names the median. The axis ends at 99.99%, past the last rank of 8,000 requests.
X_TICKS = [(0.0, "0%"), (0.5, "50%"), (0.9, "90%"), (0.99, "99%"), (0.999, "99.9%"), (0.9999, "99.99%")]
Q_END = X_TICKS[-1][0]
# The y axis: seconds, on a logarithmic scale from 1 µs to 100 ms.
Y_LOW, Y_HIGH = 1e-6, 1e-1
SERIES = [("latency", "from the plan", "latencyPercentiles"), ("fromSend", "from the send", "fromSendPercentiles")]
STYLE = """<style>
svg { --surface:#fcfcfb; --ink:#0b0b0b; --ink2:#52514e; --grid:#e4e3df; --s1:#257de0; --s2:#f47230; }
@media (prefers-color-scheme: dark) {
  svg { --surface:#1a1a19; --ink:#f0efec; --ink2:#c3c2b7; --grid:#33332f; --s1:#338ced; --s2:#e76624; }
}
text { font-family: -apple-system, "Segoe UI", Helvetica, Arial, sans-serif; fill: var(--ink); }
.title { font-size: 16px; font-weight: 600; } .sub { font-size: 12.5px; fill: var(--ink2); }
.legend, .tick, .note { font-size: 11.5px; } .tick { fill: var(--ink2); } .note { font-weight: 600; }
</style>"""


def duration(seconds):
    """A time with three significant digits, as paila's report writes it: 370 µs, 41.1 ms."""
    for unit, size in (("s", 1.0), ("ms", 1e-3), ("µs", 1e-6), ("ns", 1e-9)):
        if seconds >= size or unit == "ns":
            value = seconds / size
            decimals = max(0, 2 - math.floor(math.log10(value))) if value > 0 else 0
            return f"{value:.{decimals}f} {unit}"
    raise AssertionError("unreachable")


def tick_name(seconds):
    """A tick at a power of ten, with no decimals: 1 µs, 10 ms."""
    name = duration(seconds)
    number, unit = name.split()
    return f"{float(number):g} {unit}"


def x_at(q):
    return PLOT_LEFT + -math.log10(1.0 - min(q, Q_END)) / -math.log10(1.0 - Q_END) * (PLOT_RIGHT - PLOT_LEFT)


def y_at(seconds):
    inside = min(max(seconds, Y_LOW), Y_HIGH)
    return PLOT_BOTTOM - math.log10(inside / Y_LOW) / math.log10(Y_HIGH / Y_LOW) * (PLOT_BOTTOM - PLOT_TOP)


def steps(histogram):
    """The points of the histogram's quantile function: each bucket holds its value from the rank
    of its first request to the rank of its last. Points closer than a tenth of a pixel merge."""
    total = sum(count for _, count in histogram)
    assert total > 0, "an empty histogram"
    points, before = [], 0
    for value, count in sorted(histogram):
        for rank in (before, before + count):
            point = (round(x_at(rank / total), 1), round(y_at(value), 1))
            if not points or point != points[-1]:
                points.append(point)
        before += count
    return points


def frame(session):
    """The title and the lines under it: the run, what it shows, and where and when it ran."""
    run = session["runs"][RUN]
    paila = run["result"]["paila"]
    environment = paila["environment"]
    port = re.search(r":(\d+)/", run["command"]).group(1)
    server = next(
        server["command"].rstrip(" &") for server in session["servers"].values() if f"port {port}" in " ".join(server["output"])
    )
    stall_ms, period_ms = re.fullmatch(r"stall_server (\d+) (\d+)", server).groups()
    command = run["command"].split(" --format json")[0]
    title = "Latency at each percentile, timed from the plan and from the send"
    lines = [
        f"One run of {command}, against {server}, which stops for {stall_ms} ms each {int(period_ms):,} ms.",
        "From the plan, each wait for the stall counts. From the send, as many load tools time it, the stall does not show.",
        f"Recorded on {session['recorded']} with paila {paila['version']} and colibri {paila['colibri']}, on "
        f"{environment['system']}, {environment['cores']} cores.",
    ]
    return title, lines


def description(result):
    parts = []
    for _, name, key in SERIES:
        percentiles = result["latencyPercentiles"] if key == "latencyPercentiles" else result["paila"][key]
        parts.append(f"{name}: " + ", ".join(f"{rank} {duration(percentiles[rank])}" for rank in ("p50", "p99", "p99.9")))
    return "; ".join(parts) + "."


def axes():
    parts = []
    for decade in range(round(math.log10(Y_LOW)), round(math.log10(Y_HIGH)) + 1):
        y = y_at(10.0**decade)
        parts.append(f'<line x1="{PLOT_LEFT}" y1="{y:.1f}" x2="{PLOT_RIGHT}" y2="{y:.1f}" stroke="var(--grid)"/>')
        parts.append(f'<text class="tick" x="{PLOT_LEFT - 8}" y="{y + 4:.1f}" text-anchor="end">{tick_name(10.0**decade)}</text>')
    for q, name in X_TICKS:
        x = x_at(q)
        parts.append(f'<line x1="{x:.1f}" y1="{PLOT_TOP}" x2="{x:.1f}" y2="{PLOT_BOTTOM}" stroke="var(--grid)"/>')
        parts.append(f'<text class="tick" x="{x:.1f}" y="{PLOT_BOTTOM + 18}" text-anchor="middle">{name}</text>')
    parts.append(f'<text class="tick" x="{PLOT_RIGHT}" y="{PLOT_BOTTOM + 40}" text-anchor="end">percentile</text>')
    return parts


def legend(top):
    parts, x = [], PAD
    for index, (_, name, _) in enumerate(SERIES, 1):
        parts.append(f'<line x1="{x}" y1="{top - 4}" x2="{x + 18}" y2="{top - 4}" stroke="var(--s{index})" stroke-width="2"/>')
        parts.append(f'<text class="legend" x="{x + 24}" y="{top}">{html.escape(name)}</text>')
        x += 24 + 7 * len(name) + 24
    return parts


def p99_marks(result):
    """A dot at each p99, its value beside it, and the ratio of the two between them."""
    plan = result["latencyPercentiles"]["p99"]
    send = result["paila"]["fromSendPercentiles"]["p99"]
    x, y_plan, y_send = x_at(0.99), y_at(plan), y_at(send)
    return [
        f'<line x1="{x:.1f}" y1="{y_plan + 6:.1f}" x2="{x:.1f}" y2="{y_send - 6:.1f}" stroke="var(--ink2)" stroke-dasharray="3 3"/>',
        f'<text class="note" x="{x + 8:.1f}" y="{(y_plan + y_send) / 2 + 4:.1f}">{plan / send:.0f}× apart</text>',
        f'<circle cx="{x:.1f}" cy="{y_plan:.1f}" r="4" fill="var(--s1)" stroke="var(--surface)" stroke-width="2"/>',
        f'<text class="note" x="{x - 8:.1f}" y="{y_plan - 10:.1f}" text-anchor="end">from the plan: p99 {duration(plan)}</text>',
        f'<circle cx="{x:.1f}" cy="{y_send:.1f}" r="4" fill="var(--s2)" stroke="var(--surface)" stroke-width="2"/>',
        f'<text class="note" x="{x + 8:.1f}" y="{y_send + 18:.1f}">from the send: p99 {duration(send)}</text>',
    ]


def stall_chart(session):
    run = session["runs"][RUN]
    result = run["result"]
    title, lines = frame(session)
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {HEIGHT}" width="{WIDTH}" '
        f'height="{HEIGHT}" role="img" aria-labelledby="t d">',
        f"<title id=\"t\">{html.escape(title)}</title>",
        f'<desc id="d">{html.escape(lines[0] + " " + description(result))}</desc>',
        STYLE,
        f'<rect width="{WIDTH}" height="{HEIGHT}" rx="8" fill="var(--surface)"/>',
        f'<text class="title" x="{PAD}" y="34">{html.escape(title)}</text>',
    ]
    parts += [f'<text class="sub" x="{PAD}" y="{56 + index * 18}">{html.escape(line)}</text>' for index, line in enumerate(lines)]
    parts += legend(56 + len(lines) * 18 + 14)
    parts += axes()
    for index, (key, _, _) in enumerate(SERIES, 1):
        points = " ".join(f"{x},{y}" for x, y in steps(result["paila"]["histograms"][key]))
        parts.append(f'<polyline points="{points}" fill="none" stroke="var(--s{index})" stroke-width="2" stroke-linejoin="round"/>')
    parts += p99_marks(result)
    return "\n".join(parts + ["</svg>", ""])


def write(session, out_dir):
    """Writes each still into `out_dir`."""
    out_dir.mkdir(parents=True, exist_ok=True)
    output = out_dir / "stall.svg"
    output.write_text(stall_chart(session))
    print(f"walkthrough: {output}: {output.stat().st_size // 1024} KiB")
