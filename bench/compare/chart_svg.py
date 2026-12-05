"""chart_svg.py: the SVG parts of chart.py's charts: the heading, the legend, the axis and the bars.

A chart is a list of panels. A panel is a list of rows, one for each tool, and a row holds one bar
for each series. A bar is None, or a dict with `value` and `label`, and for the rate chart `extent`
(the end of the bar's light part) and `dots` (one value for each round). A bar with `stem` is a dot
at the value on a thin line, for an axis with no zero. A scale gives the shares of the plot's width
at which a value's bar starts and ends, and whether the value is past the axis.

It needs python3 alone.
"""

import html
import math

WIDTH = 840
PAD = 24
# The most characters of a line under a title. A longer line runs past the chart's right edge.
LINE_MOST = 132
# The left of each bar, past the tools' names, and the room past the longest bar for its label.
BAR_LEFT = 160
LABEL_ROOM = 190
BAR_H, BAR_GAP, ROW_GAP = 10, 2, 12
# A bar's data end is round, and its end at the baseline is square.
END_RADIUS = 4
DOT_RADIUS = 4
# The series of a chart are rates, which have an order. So each chart takes one hue, from light to
# dark for the low rate to the high one, and on the dark surface from dark to light. The steps come
# from one blue ramp, and each list passed the ordinal checks of a palette validator: one hue, a
# lightness that only rises or only falls, steps a reader can tell apart, and an end that the
# surface does not hide. No list of 6 steps passed on the light surface, so a chart has 5 series
# at most.
RAMP_LIGHT = {
    1: ["#2a78d6"],
    2: ["#84b9f3", "#0e3d7e"],
    3: ["#84b9f3", "#2370cd", "#0e3d7e"],
    4: ["#84b9f3", "#338ced", "#1b64be", "#0e3d7e"],
    5: ["#84b9f3", "#519ced", "#2370cd", "#1757ac", "#0e3d7e"],
}
RAMP_DARK = {
    1: ["#3987e5"],
    2: ["#1757ac", "#cce3fd"],
    3: ["#1757ac", "#519ced", "#cce3fd"],
    4: ["#1757ac", "#257de0", "#84b9f3", "#cce3fd"],
    5: ["#1757ac", "#257de0", "#519ced", "#9dc8f7", "#cce3fd"],
}
MAX_SERIES = max(RAMP_LIGHT)
STYLE = """<style>
svg { --surface:#fcfcfb; --ink:#0b0b0b; --ink2:#52514e; --grid:#e4e3df; LIGHT }
@media (prefers-color-scheme: dark) {
  svg { --surface:#1a1a19; --ink:#f0efec; --ink2:#c3c2b7; --grid:#33332f; DARK }
}
text { font-family: -apple-system, "Segoe UI", Helvetica, Arial, sans-serif; fill: var(--ink); }
.title { font-size: 16px; font-weight: 600; } .sub { font-size: 12.5px; fill: var(--ink2); }
.panel { font-size: 13px; font-weight: 600; } .row, .val, .legend, .tick { font-size: 11.5px; }
.val, .tick { fill: var(--ink2); }
</style>"""


def style(count):
    def steps(ramp):
        return " ".join(f"--q{index}:{color};" for index, color in enumerate(ramp[count], 1))

    return STYLE.replace("LIGHT", steps(RAMP_LIGHT)).replace("DARK", steps(RAMP_DARK))


def linear(end):
    """A bar from the axis's start to the value, on an axis that ends at `end`."""
    return lambda value: (0.0, min(max(value, 0.0), end) / end, value > end)


def logarithmic(low, high, start):
    """A bar from `start` to the value, on a logarithmic axis from `low` to `high`."""
    span = math.log10(high / low)

    def scale(value):
        inside = min(max(value, low), high)
        return math.log10(start / low) / span, math.log10(inside / low) / span, not low <= value <= high

    return scale


def head(title, lines, height, description, count):
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {WIDTH} {height}" width="{WIDTH}" '
        f'height="{height}" role="img" aria-labelledby="t d">',
        f'<title id="t">{html.escape(title)}</title>',
        f'<desc id="d">{html.escape(description)}</desc>',
        style(count),
        f'<rect width="{WIDTH}" height="{height}" rx="8" fill="var(--surface)"/>',
        f'<text class="title" x="{PAD}" y="34">{html.escape(title)}</text>',
    ]
    for index, line in enumerate(lines):
        parts.append(f'<text class="sub" x="{PAD}" y="{56 + index * 18}">{html.escape(line)}</text>')
    return parts, 56 + len(lines) * 18


def legend(names, top):
    parts, x = [], PAD
    for index, name in enumerate(names, 1):
        parts.append(f'<rect x="{x}" y="{top - 10}" width="12" height="12" rx="2" fill="var(--q{index})"/>')
        parts.append(f'<text class="legend" x="{x + 18}" y="{top}">{html.escape(name)}</text>')
        x += 18 + 7 * len(name) + 24
    return parts


def at(share):
    return BAR_LEFT + share * (WIDTH - BAR_LEFT - LABEL_ROOM)


def axis(ticks, top, bottom):
    """A line for each tick, from the panel's top to its bottom, under the tick's name. `ticks`
    holds (share, name, strong): a strong tick is the one that the bars are read against."""
    parts = []
    for share, name, strong in ticks:
        color = "var(--ink2)" if strong else "var(--grid)"
        parts.append(f'<line x1="{at(share):.1f}" y1="{top}" x2="{at(share):.1f}" y2="{bottom}" stroke="{color}"/>')
        parts.append(f'<text class="tick" x="{at(share):.1f}" y="{top - 5}" text-anchor="middle">{html.escape(name)}</text>')
    return parts


def bar_path(start, end, y, height):
    """A bar from x `start` to x `end`, with a round end at `end` and a square one at `start`."""
    radius = min(END_RADIUS, height / 2, abs(end - start))
    turn = radius if end >= start else -radius
    sweep = 1 if end >= start else 0
    return (
        f"M{start:.1f},{y} H{end - turn:.1f} A{radius},{radius} 0 0 {sweep} {end:.1f},{y + radius} "
        f"V{y + height - radius} A{radius},{radius} 0 0 {sweep} {end - turn:.1f},{y + height} H{start:.1f} Z"
    )


def bar_parts(bar, index, y, height, scale):
    """One bar: its dark part to the value, its light part to `extent`, its dots and its label.
    A bar with `stem` is a dot at the value, on a thin line from the axis's start."""
    start, end, past = scale(bar["value"])
    x0, x1 = at(start), at(end)
    if abs(x1 - x0) < 2:
        x1 = x0 + (2 if end >= start else -2)
    fill = f"var(--q{index})"
    parts, right = [], max(x0, x1)
    extent = bar.get("extent")
    if bar.get("stem"):
        middle = y + height / 2
        parts.append(f'<line x1="{x0:.1f}" y1="{middle}" x2="{x1:.1f}" y2="{middle}" stroke="{fill}" stroke-width="2"/>')
        parts.append(f'<circle cx="{x1:.1f}" cy="{middle}" r="{DOT_RADIUS}" fill="{fill}" stroke="var(--surface)" stroke-width="2"/>')
        right = x1 + DOT_RADIUS
    elif extent is not None and at(scale(extent)[1]) > x1 + 8:
        # The light part starts after a gap of the surface, and the dark part's end is then square.
        light = at(scale(extent)[1])
        parts.append(f'<rect x="{x0:.1f}" y="{y}" width="{x1 - x0:.1f}" height="{height}" fill="{fill}"/>')
        parts.append(f'<path d="{bar_path(x1 + 2, light, y, height)}" fill="{fill}" opacity="0.35"/>')
        right = light
    else:
        parts.append(f'<path d="{bar_path(x0, x1, y, height)}" fill="{fill}"/>')
    for dot in bar.get("dots", []):
        x = at(scale(dot)[1])
        if x - DOT_RADIUS > right:
            # A dot past the bar's end stays on a thin line from it, or it reads as a mark of the label.
            middle = y + height / 2
            parts.append(f'<line x1="{right:.1f}" y1="{middle}" x2="{x:.1f}" y2="{middle}" stroke="{fill}" stroke-width="2"/>')
        parts.append(
            f'<circle cx="{x:.1f}" cy="{y + height / 2}" r="{DOT_RADIUS}" fill="{fill}" stroke="var(--surface)" stroke-width="2"/>'
        )
        right = max(right, x + DOT_RADIUS)
    mark = "" if not past else (" ▸" if end > start else " ◂")
    parts.append(f'<text class="val" x="{right + 6:.1f}" y="{y + height / 2 + 4:.1f}">{html.escape(bar["label"])}{mark}</text>')
    return parts


def panel(name, rows, series_count, top, scale, ticks, bar_h):
    """One panel: its name, its axis, and a row for each tool with a bar for each series. `rows`
    holds (tool, note, bars), where the note is a second line under the tool's name, or None."""
    parts = [f'<text class="panel" x="{PAD}" y="{top}">{html.escape(name)}</text>']
    row_h = series_count * (bar_h + BAR_GAP) - BAR_GAP
    first = top + (30 if ticks else 12)
    bottom = first + len(rows) * (row_h + ROW_GAP) - ROW_GAP
    parts += axis(ticks, first - 6, bottom + 4)
    y = first
    for tool, note, bars in rows:
        middle = y + row_h / 2 + 4
        if note:
            parts.append(f'<text class="row" x="{BAR_LEFT - 10}" y="{middle - 7:.1f}" text-anchor="end">{html.escape(tool)}</text>')
            parts.append(f'<text class="tick" x="{BAR_LEFT - 10}" y="{middle + 7:.1f}" text-anchor="end">{html.escape(note)}</text>')
        else:
            parts.append(f'<text class="row" x="{BAR_LEFT - 10}" y="{middle:.1f}" text-anchor="end">{html.escape(tool)}</text>')
        for index, bar in enumerate(bars, 1):
            bar_y = y + (index - 1) * (bar_h + BAR_GAP)
            if bar is None:
                parts.append(f'<text class="val" x="{BAR_LEFT + 4}" y="{bar_y + bar_h / 2 + 4:.1f}">–</text>')
            else:
                parts += bar_parts(bar, index, bar_y, bar_h, scale)
        y += row_h + ROW_GAP
    return parts, bottom + 4


def draw(title, lines, series, panels, scale, ticks, bar_h=BAR_H):
    """The chart's SVG text: its heading, the legend of its series, and its panels."""
    count = len(series) if series else 1
    row_h = count * (bar_h + BAR_GAP) - BAR_GAP + ROW_GAP
    tops = 28 if series else 0
    height = 56 + len(lines) * 18 + tops + sum((50 if ticks else 32) + len(rows) * row_h for _, rows in panels) + 12
    description = f"{title}. {lines[0]}. " + "; ".join(
        f"{name}: " + ", ".join(f"{tool} " + " ".join(bar["label"] if bar else "–" for bar in bars) for tool, _, bars in rows)
        for name, rows in panels
    )
    parts, y = head(title, lines, height, description, count)
    if series:
        parts += legend(series, y + 8)
        y += tops
    for name, rows in panels:
        drawn, bottom = panel(name, rows, count, y + 16, scale, ticks, bar_h)
        parts += drawn
        y = bottom + 4
    return "\n".join(parts + ["</svg>", ""])
