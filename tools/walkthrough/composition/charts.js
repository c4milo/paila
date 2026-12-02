// The charts of the walkthrough, each an SVG string drawn from a run's JSON and a time. A chart
// draws only what its run wrote, or what the run's own flags define, and says which.
"use strict";

// The fill of each class of label, where the call names none. A fill set in CSS would win over
// the `fill` a call passes, so the default is an attribute too.
const TEXT_FILL = { "chart-label": "#8a94a7", "chart-axis": "#6f7a8f", "chart-value": "#edf1f7" };

function svgText(x, y, text, cls, extra = "") {
  const fill = /\bfill=/.test(extra) ? "" : `fill="${TEXT_FILL[cls] || PALETTE.ink}"`;
  return `<text x="${x.toFixed(1)}" y="${y.toFixed(1)}" class="${cls}" ${fill} ${extra}>${escapeHtml(text)}</text>`;
}

// A log scale from `low` to `high` onto the pixels from `from` to `to`.
function logScale(low, high, from, to) {
  const a = Math.log10(low);
  const b = Math.log10(high);
  return (value) => from + ((Math.log10(clamp(value, low, high)) - a) / (b - a)) * (to - from);
}

// The decades that hold each value of the series: [10^a, 10^b].
function decades(series) {
  let low = Infinity;
  let high = 0;
  for (const entries of series) {
    for (const [bound] of entries) {
      low = Math.min(low, bound);
      high = Math.max(high, bound);
    }
  }
  // paila's first counter holds each value under 1 µs, so no axis starts below it.
  return [Math.max(10 ** Math.floor(Math.log10(low)), 1e-6), 10 ** Math.ceil(Math.log10(high))];
}

// A step of 1, 2, 2.5 or 5 times a power of ten that cuts `most` into about `count` parts.
function niceStep(most, count = 5) {
  const raw = most / count;
  const power = 10 ** Math.floor(Math.log10(raw));
  return [1, 2, 2.5, 5, 10].map((factor) => factor * power).find((step) => step >= raw);
}

// A dark edge around a label, so it reads over a line of a chart.
const HALO = 'stroke="#0e131c" stroke-width="8" stroke-linejoin="round" paint-order="stroke"';

function timeTick(seconds) {
  if (seconds === 0) return "0";
  return duration(seconds).replace(/\.0+ /, " ").replace(/(\.\d*?)0+ /, "$1 ");
}

// The rows of a run, one for each planned second: the greatest latency and the mean of each.
function rowsChart(rows, t, box) {
  const { width, height } = box;
  const left = 110;
  const bottom = height - 120;
  const top = 70;
  const most = Math.max(...rows.map((row) => row.latencyMax));
  const step = niceStep(most);
  const ceiling = Math.max(most * 1.18, Math.ceil(most / step) * step);
  const y = (value) => bottom - (value / ceiling) * (bottom - top);
  const column = (width - left - 40) / rows.length;
  let svg = `<defs><pattern id="hatch" width="10" height="10" patternTransform="rotate(45)" patternUnits="userSpaceOnUse">`;
  svg += `<rect width="10" height="10" fill="${tint("stall", 0.18)}"/><line x1="0" y1="0" x2="0" y2="10" stroke="${tint("stall", 0.7)}" stroke-width="4"/></pattern></defs>`;
  for (let value = 0; value <= ceiling + 1e-12; value += step) {
    svg += `<line x1="${left}" x2="${width - 30}" y1="${y(value)}" y2="${y(value)}" stroke="rgba(255,255,255,0.06)"/>`;
    svg += svgText(left - 16, y(value) + 6, timeTick(value), "chart-axis", 'text-anchor="end"');
  }
  rows.forEach((row, index) => {
    const grow = eased(t, 0.3 + index * 0.35, 1.3 + index * 0.35, "expo");
    const centre = left + column * (index + 0.5);
    const bar = Math.min(110, column * 0.3);
    const maxTop = y(row.latencyMax * grow);
    const meanTop = y(row.latencyMean * grow);
    const fill = row.warmup ? "url(#hatch)" : PALETTE.stall;
    svg += `<rect x="${centre - bar - 6}" y="${maxTop}" width="${bar}" height="${bottom - maxTop}" rx="6" fill="${fill}"/>`;
    svg += `<rect x="${centre + 6}" y="${meanTop}" width="${bar}" height="${Math.max(bottom - meanTop, 2)}" rx="6" fill="${PALETTE.plan}"/>`;
    const label = shown(t, 1.0 + index * 0.35, Infinity, 0.4);
    svg += `<g opacity="${label.toFixed(3)}">`;
    svg += svgText(centre - bar / 2 - 6, maxTop - 14, duration(row.latencyMax), "chart-value", `text-anchor="middle" fill="${PALETTE.stall}"`);
    svg += svgText(centre + bar / 2 + 6, meanTop - 14, duration(row.latencyMean), "chart-value", `text-anchor="middle" fill="${PALETTE.plan}"`);
    svg += "</g>";
    svg += svgText(centre, bottom + 36, row.warmup ? `second ${row.second} · warm-up` : `second ${row.second}`, "chart-label", `text-anchor="middle" fill="${row.warmup ? PALETTE.stall : PALETTE.ink}"`);
    svg += svgText(centre, bottom + 66, `${grouped(row.planned)} planned · ${grouped(row.queued)} queued`, "chart-axis", 'text-anchor="middle"');
    svg += svgText(centre, bottom + 92, `${grouped(row.answered)} answered`, "chart-axis", 'text-anchor="middle"');
  });
  svg += `<line x1="${left}" x2="${width - 30}" y1="${bottom}" y2="${bottom}" stroke="rgba(255,255,255,0.25)"/>`;
  svg += legend(left, 26, [
    ["stall", "latencyMax: the greatest latency of the second's requests"],
    ["plan", "latencyMean: their mean"],
  ]);
  return `<svg width="${width}" height="${height}">${svg}</svg>`;
}

function legend(x, y, items) {
  let svg = "";
  let at = x;
  for (const [colour, text] of items) {
    svg += `<rect x="${at}" y="${y - 14}" width="18" height="18" rx="4" fill="${PALETTE[colour]}"/>`;
    svg += svgText(at + 28, y + 1, text, "chart-label");
    at += 40 + text.length * 9.6;
  }
  return svg;
}

// The counts of a histogram's entries summed in bins of a tenth of a decade.
function binned(entries, low, high) {
  const per = 10;
  const bins = new Array(Math.round(Math.log10(high / low) * per)).fill(0);
  for (const [bound, count] of entries) {
    const index = clamp(Math.floor(Math.log10(bound / low) * per), 0, bins.length - 1);
    bins[index] += count;
  }
  return bins;
}

// The latency histogram beside the histogram from the send, on a log scale of time and of count.
function histogramChart(histograms, percentiles, t, box) {
  const { width, height } = box;
  const left = 110;
  const right = width - 40;
  const bottom = height - 80;
  const top = 80;
  const [low, high] = decades([histograms.latency, histograms.fromSend]);
  const x = logScale(low, high, left, right);
  const latency = binned(histograms.latency, low, high);
  const fromSend = binned(histograms.fromSend, low, high);
  const most = Math.max(...latency, ...fromSend);
  const countY = (count) => (count <= 0 ? bottom : bottom - (Math.log10(count + 1) / Math.log10(most + 1)) * (bottom - top));
  const binWidth = (right - left) / latency.length;
  let svg = "";
  for (let power = 0; 10 ** power <= most * 1.01; power++) {
    const level = countY(10 ** power);
    svg += `<line x1="${left}" x2="${right}" y1="${level}" y2="${level}" stroke="rgba(255,255,255,0.06)"/>`;
    svg += svgText(left - 16, level + 6, grouped(10 ** power), "chart-axis", 'text-anchor="end"');
  }
  for (let decade = low; decade <= high * 1.001; decade *= 10) {
    svg += svgText(x(decade), bottom + 34, timeTick(decade), "chart-axis", 'text-anchor="middle"');
    svg += `<line x1="${x(decade)}" x2="${x(decade)}" y1="${bottom}" y2="${bottom + 8}" stroke="rgba(255,255,255,0.3)"/>`;
  }
  const series = [
    [latency, "plan", 0.2],
    [fromSend, "send", 3.2],
  ];
  for (const [bins, colour, start] of series) {
    bins.forEach((count, index) => {
      if (count === 0) return;
      const grow = eased(t, start + index * 0.018, start + 0.6 + index * 0.018, "out");
      const barTop = lerp(bottom, countY(count), grow);
      const offset = colour === "plan" ? 2 : binWidth / 2;
      svg += `<rect x="${(left + index * binWidth + offset).toFixed(1)}" y="${barTop.toFixed(1)}" width="${(binWidth / 2 - 3).toFixed(1)}" height="${(bottom - barTop).toFixed(1)}" rx="2" fill="${tint(colour, 0.9)}"/>`;
    });
  }
  svg += `<line x1="${left}" x2="${right}" y1="${bottom}" y2="${bottom}" stroke="rgba(255,255,255,0.25)"/>`;
  svg += shelf(histograms.latency, percentiles, x, top + 22, t);
  svg += percentileMarks(percentiles, x, top, bottom, t);
  svg += legend(left, 30, [
    ["plan", "histograms.latency: from the plan"],
    ["send", "histograms.fromSend: from the send"],
  ]);
  return `<svg width="${width}" height="${height}">${svg}</svg>`;
}

// The requests whose latency from the plan passes the p99 from the send: those planned in a stall.
function shelf(latency, percentiles, x, level, t) {
  const from = percentiles.fromSend * 3;
  const tail = latency.filter(([bound]) => bound >= from);
  if (tail.length === 0) return "";
  const to = tail[tail.length - 1][0];
  const share = eased(t, 4.2, 5.2, "inOut");
  const end = lerp(x(from), x(to), share);
  let svg = `<g opacity="${shown(t, 4.2).toFixed(3)}">`;
  svg += `<path d="M${x(from)},${level + 14} V${level} H${end} V${level + 14}" fill="none" stroke="${PALETTE.stall}" stroke-width="3"/>`;
  svg += svgText((x(from) + x(to)) / 2, level - 14, "the requests planned in a stall", "chart-value", `fill="${PALETTE.stall}" text-anchor="middle" ${HALO}`);
  return svg + "</g>";
}

// The p99 of each series, as a dashed line with its value.
function percentileMarks(percentiles, x, top, bottom, t) {
  let svg = "";
  const marks = [
    ["plan", percentiles.latency, 5.6, top + 76],
    ["send", percentiles.fromSend, 6.2, top + 124],
  ];
  for (const [colour, value, at, labelY] of marks) {
    const opacity = shown(t, at, Infinity, 0.4);
    const anchor = x(value) > 1200 ? "end" : "start";
    const shift = anchor === "end" ? -14 : 14;
    svg += `<g opacity="${opacity.toFixed(3)}"><line x1="${x(value)}" x2="${x(value)}" y1="${top + 50}" y2="${bottom}" stroke="${PALETTE[colour]}" stroke-width="2" stroke-dasharray="7 6"/>`;
    svg += svgText(x(value) + shift, labelY, `p99 ${duration(value)}`, "chart-value", `fill="${PALETTE[colour]}" text-anchor="${anchor}" ${HALO}`);
    svg += "</g>";
  }
  return svg;
}

// The points of a percentile curve: for each entry, the latency at each share of requests.
function spectrumPoints(entries, x, y) {
  const total = entries.reduce((sum, [, count]) => sum + count, 0);
  const points = [];
  let below = 0;
  const top = 1 - 1e-4;
  for (const [bound, count] of entries) {
    const from = Math.min(below / total, top);
    below += count;
    const to = Math.min(below / total, top);
    points.push([x(from), y(bound)], [x(to), y(bound)]);
  }
  return points;
}

// Latency from the plan beside latency from the send, at each percentile.
function spectrumChart(histograms, marks, t, box) {
  const { width, height } = box;
  const left = 120;
  const right = width - 60;
  const bottom = height - 80;
  const top = 50;
  const [low, high] = decades([histograms.latency, histograms.fromSend]);
  const nines = 4;
  const x = (share) => left + (Math.log10(1 / (1 - share)) / nines) * (right - left);
  const y = (value) => logScale(low, high, bottom, top)(value);
  let svg = `<defs><clipPath id="reveal"><rect x="0" y="0" width="${lerp(left, right + 20, eased(t, 0.4, 3.4, "inOut"))}" height="${height}"/></clipPath></defs>`;
  for (let decade = low; decade <= high * 1.001; decade *= 10) {
    svg += `<line x1="${left}" x2="${right}" y1="${y(decade)}" y2="${y(decade)}" stroke="rgba(255,255,255,0.06)"/>`;
    svg += svgText(left - 16, y(decade) + 6, timeTick(decade), "chart-axis", 'text-anchor="end"');
  }
  ["0", "90", "99", "99.9", "99.99"].forEach((label, index) => {
    const at = left + (index / nines) * (right - left);
    svg += `<line x1="${at}" x2="${at}" y1="${top}" y2="${bottom}" stroke="rgba(255,255,255,0.06)"/>`;
    svg += svgText(at, bottom + 36, `${label}%`, "chart-axis", 'text-anchor="middle"');
  });
  svg += `<g clip-path="url(#reveal)">`;
  for (const [entries, colour] of [
    [histograms.fromSend, "send"],
    [histograms.latency, "plan"],
  ]) {
    const points = spectrumPoints(entries, x, y)
      .map(([px, py]) => `${px.toFixed(1)},${py.toFixed(1)}`)
      .join(" ");
    svg += `<polyline points="${points}" fill="none" stroke="${PALETTE[colour]}" stroke-width="4" stroke-linejoin="round"/>`;
  }
  svg += "</g>";
  svg += spectrumGap(marks, x(0.99), y, t);
  svg += legend(left, 20, [
    ["plan", "latency from the plan"],
    ["send", "latency from the send"],
  ]);
  return `<svg width="${width}" height="${height}">${svg}</svg>`;
}

// The two values at p99, and the gap between them.
function spectrumGap(marks, at, y, t) {
  const opacity = shown(t, 3.6, Infinity, 0.5);
  const plan = y(marks.latency);
  const send = y(marks.fromSend);
  let svg = `<g opacity="${opacity.toFixed(3)}">`;
  svg += `<line x1="${at}" x2="${at}" y1="${plan + 12}" y2="${send - 12}" stroke="${PALETTE.ink}" stroke-width="2" stroke-dasharray="4 6"/>`;
  for (const [value, colour, py, below] of [
    [marks.latency, "plan", plan, -22],
    [marks.fromSend, "send", send, 40],
  ]) {
    svg += `<circle cx="${at}" cy="${py}" r="9" fill="${PALETTE[colour]}" stroke="#080b11" stroke-width="3"/>`;
    svg += svgText(at - 18, py + below, `p99 ${duration(value)}`, "chart-value", `fill="${PALETTE[colour]}" text-anchor="end" ${HALO}`);
  }
  const ratio = marks.latency / marks.fromSend;
  svg += svgText(at + 24, (plan + send) / 2 + 10, `${ratio >= 10 ? Math.round(ratio) : ratio.toFixed(1)}× apart`, "chart-value", `fill="${PALETTE.ink}" ${HALO}`);
  return svg + "</g>";
}

// A share beside its limit: a bar from 0% to 100%, and a mark at the limit.
function meter(share, limit, colour, progress, width) {
  const fill = clamp(share, 0, 1) * width * progress;
  const mark = limit * width;
  return (
    `<rect x="0" y="0" width="${width}" height="16" rx="8" fill="rgba(255,255,255,0.08)"/>` +
    `<rect x="0" y="0" width="${Math.max(fill, 0).toFixed(1)}" height="16" rx="8" fill="${PALETTE[colour]}"/>` +
    `<line x1="${mark}" x2="${mark}" y1="-8" y2="24" stroke="${PALETTE.ink}" stroke-width="3"/>`
  );
}
