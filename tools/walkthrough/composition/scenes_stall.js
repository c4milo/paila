// The scene of a server that stalls: the text report of one run, then the JSON of the same
// command with `--output-format json`, drawn as three charts.
"use strict";

// The charts of the JSON run, in order: the mark each starts at, and its title.
const STALL_CHARTS = [
  ["charts", "perSecond", "one row for each planned second"],
  ["histogram", "histograms.latency", "beside histograms.fromSend, log scales"],
  ["spectrum", "latency at each percentile", "from the plan, and from the send"],
];

SCENES.stall = {
  build(root, { session, chapter }) {
    this.marks = chapter.marks;
    this.duration = chapter.duration;
    const text = session.runs.stall_text;
    const json = session.runs.stall_json;
    this.output = [...text.stderr, ...text.output];
    this.result = json.result;
    this.terminal = new Terminal(root, { left: 96, top: 150, width: 1180, height: 800 }, { title: "paila — a server that stalls", size: 19, lineHeight: 28 });
    const server = session.servers.stall;
    this.script = [
      ...commandSteps(server.command, server.output, 0.3, { typing: 0.6, wait: 0.3 }),
      ...commandSteps(text.command, this.output, 1.5, { wait: 1.0 }),
    ];
    this.note = new Note(root);
    this.compare = element(root, "div", "card", "left:1310px;top:250px;width:514px;height:470px;padding:34px 36px");
    const plan = reportValue(this.output, "latency", "p99");
    const send = reportValue(this.output, "from send", "p99");
    this.compare.innerHTML =
      `<div style="font:500 24px var(--font-text);color:var(--muted)">p99 from the plan</div>` +
      `<div style="font:800 92px/1.05 var(--font-text);color:var(--plan);letter-spacing:-0.03em;margin:6px 0 30px">${escapeHtml(plan)}</div>` +
      `<div style="font:500 24px var(--font-text);color:var(--muted)">p99 from the send</div>` +
      `<div style="font:800 92px/1.05 var(--font-text);color:var(--send);letter-spacing:-0.03em;margin:6px 0 26px">${escapeHtml(send)}</div>` +
      `<div style="font:500 22px/1.35 var(--font-text);color:var(--text)">The same requests of one run, timed from two instants.</div>`;
    this.source = element(root, "div", "source");
    this.command = json.command;
    this.card = element(root, "div", "card", "left:96px;top:222px;width:1728px;height:718px;overflow:hidden");
    this.title = element(this.card, "div", "abs", "left:40px;top:26px;font:700 30px var(--font-mono);white-space:pre");
    this.figure = element(this.card, "div", "abs", "left:20px;top:78px;width:1690px;height:630px");
  },
  update(t) {
    const marks = this.marks;
    const leave = 1 - eased(t, marks.charts - 0.6, marks.charts, "in");
    this.terminal.element.style.opacity = leave.toFixed(3);
    this.terminal.element.style.transform = `translateY(${((1 - leave) * -20).toFixed(1)}px)`;
    if (leave <= 0) this.note.place(null, PALETTE.stall, 0, "", "");
    if (leave > 0) {
      const lights = [
        { match: /^\s+warm-up\s/, colour: "stall", from: marks.warmup, to: marks.compare },
        { match: /^\s+latency\s/, colour: "plan", from: marks.compare, to: marks.charts },
        { match: /^\s+from send\s/, colour: "send", from: marks.compare + 0.3, to: marks.charts },
      ];
      const visible = this.terminal.update(t, this.script, lights);
      const top = this.terminal.lineTop(visible, /^\s+warm-up\s/);
      const note = t < marks.warmup ? 0 : shown(t, marks.warmup, marks.compare, 0.3);
      this.note.place(top, PALETTE.stall, note, "warm-up", "The seconds of `--warmup` before the measured ones. Their requests count in no number below.");
    }
    restyle(this.compare, rise(t, marks.compare + 0.2, marks.charts, 30));
    this.updateCharts(t);
  },
  updateCharts(t) {
    const marks = this.marks;
    const from = marks.charts;
    this.source.style.opacity = shown(t, from).toFixed(3);
    const typed = this.command.slice(0, Math.floor(this.command.length * span(t, from + 0.1, from + 1.2)));
    this.source.innerHTML = `<span class="tag">source</span><span class="t-prompt">$ </span>${commandHtml(typed)}`;
    restyle(this.card, rise(t, from + 0.5, Infinity, 30));
    if (t < from) return;
    const paila = this.result.paila;
    const index = STALL_CHARTS.findLastIndex(([mark]) => t >= marks[mark]);
    const [mark, name, about] = STALL_CHARTS[Math.max(index, 0)];
    const start = marks[mark] + (mark === "charts" ? 0.6 : 0);
    const next = index + 1 < STALL_CHARTS.length ? marks[STALL_CHARTS[index + 1][0]] : this.duration + 1;
    const local = t - start;
    const opacity = shown(t, marks[mark] + (mark === "charts" ? 0.5 : 0), next, 0.4);
    this.title.innerHTML = `<span style="color:var(--ink)">${escapeHtml(name)}</span><span style="color:var(--muted);font:500 24px var(--font-text)">   ${escapeHtml(about)}</span>`;
    this.title.style.opacity = opacity.toFixed(3);
    this.figure.style.opacity = opacity.toFixed(3);
    const box = { width: 1690, height: 630 };
    const marksAt = {
      latency: this.result.latencyPercentiles.p99,
      fromSend: paila.fromSendPercentiles.p99,
    };
    if (mark === "charts") this.figure.innerHTML = rowsChart(paila.perSecond, local, box);
    else if (mark === "histogram") this.figure.innerHTML = histogramChart(paila.histograms, marksAt, local, box);
    else this.figure.innerHTML = spectrumChart(paila.histograms, marksAt, local, box);
  },
};
