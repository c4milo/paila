// The scenes of paila's features: the verdict, the patterns of a plan, a request's parts, the
// protocols, the placement of the workers, and the closing card.
"use strict";

// The server whose port a command names, as the session started it.
function serverOf(session, command) {
  for (const server of Object.values(session.servers)) {
    const port = (/port (\d+)/.exec(server.output.join(" ")) || [])[1];
    if (port && command.includes(`:${port}/`)) return server;
  }
  return null;
}

const LIMIT_RUNS = ["limit_none", "limit_server", "limit_tool"];
// What each verdict of decision 21 says of the two shares.
const LIMIT_RULES = {
  none: "Neither share reached its limit.",
  server: "`waited` reached its limit, and `late` did not.",
  tool: "`late` reached its limit. The rule reads `late` first.",
};

SCENES.limit = {
  build(root, { session, chapter }) {
    this.marks = chapter.marks;
    this.cards = LIMIT_RUNS.map((name, index) => {
      const run = session.runs[name];
      const card = element(root, "div", "card", `left:${96 + index * 588}px;top:160px;width:552px;height:770px;padding:30px 34px`);
      const server = serverOf(session, run.command);
      card.innerHTML =
        `<div style="font:600 18px var(--font-text);letter-spacing:0.08em;text-transform:uppercase;color:var(--muted)">limit</div>` +
        `<div class="verdict"></div>` +
        `<div class="mono cmd" style="font-size:16px;line-height:24px;color:var(--muted);min-height:96px">` +
        `${server ? `<div><span class="t-prompt">$ </span>${commandHtml(server.command)}</div>` : ""}<div><span class="t-prompt">$ </span>${commandHtml(run.command)}</div></div>` +
        `<div class="meters" style="position:relative;margin-top:22px;height:410px"></div>` +
        `<div class="rule" style="font:500 22px/1.35 var(--font-text);color:var(--text)"></div>`;
      return { card, run: run.result, verdict: card.querySelector(".verdict"), meters: card.querySelector(".meters"), rule: card.querySelector(".rule") };
    });
  },
  update(t) {
    const { cards: first, card: step } = this.marks;
    this.cards.forEach((card, index) => {
      const at = first + index * step;
      restyle(card.card, rise(t, at, Infinity, 40));
      const paila = card.run.paila;
      const signals = paila.limitSignals;
      const stamp = eased(t, at + 1.5, at + 2.1, "back");
      card.verdict.textContent = paila.limit;
      card.verdict.style.cssText = `font:800 76px/1.1 var(--font-text);letter-spacing:-0.03em;margin:4px 0 18px;color:${PALETTE[verdictColour(paila.limit)]};opacity:${span(t, at + 1.5, at + 1.8).toFixed(3)};transform:scale(${lerp(1.4, 1, stamp).toFixed(3)});transform-origin:left center`;
      card.rule.innerHTML = prose(LIMIT_RULES[paila.limit] || "");
      card.rule.style.opacity = shown(t, at + 2.0).toFixed(3);
      const grow = eased(t, at + 0.5, at + 1.6, "inOut");
      const rows = [
        ["late", "tool", signals.lateShare, signals.lateShareMax, `own sends ${duration(signals.latenessMax)} late or more: ${grouped(signals.lateNotQueued)} of ${grouped(signals.sentNotQueued)}`],
        ["waited", "stall", signals.waitedShare, signals.waitedShareMax, `no free stream or connection: ${grouped(signals.waited)} of ${grouped(paila.requests.planned)}`],
      ];
      card.meters.innerHTML = rows
        .map(([name, colour, share, limit, about], row) => {
          const reached = share >= limit;
          return (
            `<div style="position:absolute;left:0;top:${row * 215}px;width:484px">` +
            `<div style="display:flex;justify-content:space-between;align-items:baseline"><span style="font:700 30px var(--font-mono);color:${PALETTE[colour]}">${name}</span>` +
            `<span style="font:800 46px var(--font-text);color:${reached ? PALETTE[colour] : PALETTE.ink}">${percent(share * grow)}</span></div>` +
            `<svg width="484" height="56" style="overflow:visible;margin-top:14px"><g transform="translate(0,14)">${meter(share, limit, colour, grow, 484)}` +
            `${svgText(limit * 484 + 8, 48, `limit ${percent(limit, 0)}`, "chart-axis", 'fill="#edf1f7"')}</g></svg>` +
            `<div style="font:400 20px/1.35 var(--font-text);color:var(--text);margin-top:16px">${escapeHtml(about)}</div></div>`
          );
        })
        .join("");
    });
  },
};

// The four patterns: the run of each, its name, and what it does.
const PATTERNS = [
  ["even", "plan", "one request each 1 / rate"],
  ["bursts", "stall", "a burst at one instant, each period"],
  ["ramp", "tool", "the rate changes in a line"],
  ["random", "send", "gaps drawn from a seed"],
];

SCENES.patterns = {
  build(root, { session, chapter }) {
    this.marks = chapter.marks;
    this.plans = session.plans;
    this.runs = PATTERNS.map(([name]) => session.runs["pattern_" + name]);
    this.seconds = this.runs[0].result.paila.seconds;
    this.svg = element(root, "div", "abs", "left:0;top:0;width:1920px;height:1080px");
  },
  update(t) {
    const { sweep, sweep_end: sweepEnd } = this.marks;
    const left = 520;
    const right = 1600;
    const window_ = this.seconds * 1000;
    const x = (ms) => left + (ms / window_) * (right - left);
    const head = lerp(0, window_, eased(t, sweep, sweepEnd, "line"));
    const most = Math.max(...PATTERNS.flatMap(([name]) => this.plans[name].rows));
    let svg = svgText(1824, 138, "dots: the plan of each command's flags · bars: the requests its run planned in each second", "chart-label", 'text-anchor="end"');
    for (let second = 0; second <= this.seconds; second += 0.5) {
      svg += `<line x1="${x(second * 1000)}" x2="${x(second * 1000)}" y1="170" y2="905" stroke="rgba(255,255,255,0.06)"/>`;
      svg += svgText(x(second * 1000), 935, `${second} s`, "chart-axis", 'text-anchor="middle"');
    }
    PATTERNS.forEach(([name, colour, about], row) => {
      const top = 168 + row * 186;
      const opacity = shown(t, 0.2 + row * 0.25);
      svg += `<g opacity="${opacity.toFixed(3)}">`;
      svg += svgText(96, top + 72, name, "chart-value", `fill="${PALETTE[colour]}" style="font:700 34px var(--font-text)"`);
      svg += svgText(96, top + 108, about, "chart-label", 'style="font-size:20px"');
      svg += `<foreignObject x="${left - 10}" y="${top}" width="${right - left + 260}" height="30"><div xmlns="http://www.w3.org/1999/xhtml" class="mono" style="font-size:16px;color:var(--muted);white-space:pre">${commandHtml(this.runs[row].command)}</div></foreignObject>`;
      svg += this.dots(name, colour, top + 150, x, head, t);
      svg += this.rows(name, colour, top, most, t);
      svg += `<line x1="${left - 10}" x2="${right + 10}" y1="${top + 158}" y2="${top + 158}" stroke="rgba(255,255,255,0.18)"/></g>`;
    });
    if (t >= sweep && t <= sweepEnd + 0.4) {
      const fade = 1 - span(t, sweepEnd, sweepEnd + 0.4);
      svg += `<line x1="${x(head)}" x2="${x(head)}" y1="160" y2="912" stroke="${PALETTE.ink}" stroke-width="2" opacity="${(0.7 * fade).toFixed(3)}"/>`;
    }
    this.svg.innerHTML = `<svg width="1920" height="1080">${svg}</svg>`;
  },
  // Each planned instant up to the play head; the requests of one instant stand in a column.
  dots(name, colour, base, x, head, t) {
    let svg = "";
    let stacked = 0;
    let previous = null;
    for (const ms of this.plans[name].instants_ms) {
      stacked = ms === previous ? stacked + 1 : 0;
      previous = ms;
      if (ms > head) break;
      const pop = clamp((head - ms) / 60, 0, 1);
      const y = base - stacked * 11;
      svg += `<circle cx="${x(ms).toFixed(1)}" cy="${y}" r="${(4.5 * EASE.back(pop)).toFixed(2)}" fill="${PALETTE[colour]}"/>`;
    }
    return svg;
  },
  rows(name, colour, top, most, t) {
    const { sweep_end: sweepEnd } = this.marks;
    let svg = "";
    this.plans[name].rows.forEach((count, second) => {
      const grow = eased(t, sweepEnd + second * 0.2, sweepEnd + 0.8 + second * 0.2, "out");
      const height = (count / most) * 100 * grow;
      const at = 1660 + second * 82;
      svg += `<rect x="${at}" y="${top + 150 - height}" width="56" height="${height}" rx="5" fill="${tint(colour, 0.85)}"/>`;
      svg += svgText(at + 28, top + 140 - height, grouped(count), "chart-axis", `text-anchor="middle" fill="#edf1f7" opacity="${grow.toFixed(3)}"`);
      svg += svgText(at + 28, top + 178, `${second + 1} s`, "chart-axis", 'text-anchor="middle"');
    });
    return svg;
  },
};

SCENES.request = {
  build(root, { session, chapter }) {
    this.marks = chapter.marks;
    const run = session.runs.request;
    this.terminal = new Terminal(root, REPORT_BOX, { title: "paila — method, headers and body", ...REPORT_FONT });
    this.script = commandSteps(run.command, [...run.stderr, ...run.output], 0.5, { wait: 0.8 });
    this.notes = [
      [/^\s+request\s/, "accent", "request", "The method, the count of headers from the command line, and the bytes of the body.", this.marks.request],
      [/^\s+status\s/, "green", "status", "Each request got 200: the server read the header, the type and the body.", this.marks.status],
    ].map((note) => [...note, new Note(root)]);
  },
  update(t) {
    const lights = this.notes.map(([match, colour, , , from]) => ({ match, colour, from, to: 99 }));
    const visible = this.terminal.update(t, this.script, lights);
    for (const [match, colour, title, words, from, note] of this.notes) {
      note.place(this.terminal.lineTop(visible, match), PALETTE[colour], t < from ? 0 : shown(t, from), title, words);
    }
  },
};

// The four protocols: the run of each, and the title of its window.
// The lines of each protocol's report that its window shows: the name's badge, which names the
// version, what came back, the table of percentiles, and the statuses.
const PROTOCOL_LINES = [/^ paila\s/, /^\s+reached\s/, /^\s+[╭│╰]/, /^\s+status\s/];
const PROTOCOLS = [
  ["h11", "h11 · cleartext"],
  ["h2", "h2 · cleartext"],
  ["h2_tls", "h2 · TLS 1.3"],
  ["h3", "h3 · QUIC"],
];

SCENES.protocols = {
  build(root, { session, chapter }) {
    this.marks = chapter.marks;
    const servers = [session.servers.plain, session.servers.tls];
    this.strip = element(root, "div", "source", "top:150px");
    this.strip.innerHTML = servers
      .map((server) => `<span class="t-prompt">$ </span>${commandHtml(server.command)}<span class="t-gray">  →  ${escapeHtml(server.output.join(" "))}</span>`)
      .join('<span style="width:60px;display:inline-block"></span>');
    this.windows = PROTOCOLS.map(([name, title], index) => {
      const run = session.runs[name];
      const box = { left: 96 + (index % 2) * 880, top: 216 + Math.floor(index / 2) * 370, width: 848, height: 358 };
      const terminal = new Terminal(root, box, { title, size: 15, lineHeight: 18, padding: 18 });
      const output = pickLines([...run.stderr, ...run.output], PROTOCOL_LINES);
      return { terminal, script: commandSteps(run.command, output, 0, { typing: 1.0, wait: 0.5, step: 0.05 }) };
    });
  },
  update(t) {
    const { terminals, terminal: step, proof } = this.marks;
    this.strip.style.opacity = shown(t, 0.1).toFixed(3);
    this.windows.forEach(({ terminal, script }, index) => {
      const at = terminals + index * step;
      terminal.element.style.opacity = shown(t, at - 0.3).toFixed(3);
      terminal.update(t - at, script, [
        { match: /^ paila\s/, colour: "violet", from: proof - at, to: 99 },
        { match: /^\s+status\s/, colour: "green", from: proof + 0.4 - at, to: 99 },
      ]);
    });
  },
};

SCENES.placed = {
  build(root, { session, chapter }) {
    this.marks = chapter.marks;
    const run = session.runs.placed;
    this.paila = run.result.paila;
    this.terminal = new Terminal(root, { left: 96, top: 158, width: 1150, height: 780 }, { title: "paila — where the workers run", size: 19 });
    this.script = [
      ...commandSteps(run.command, [...run.stderr, "{", "  ⋯", '  "paila": {'], 0.4, { wait: 1.0, json: true }),
      { output: run.excerpt, at: this.marks.record, step: 0.05, json: true },
    ];
    this.cores = element(root, "div", "abs", "left:1290px;top:158px;width:534px;height:780px");
  },
  update(t) {
    const record = this.marks.record;
    this.terminal.update(t, this.script, [
      { match: /"workerCores"/, colour: "plan", from: this.marks.cores, to: 99 },
      { match: /"workerCpu"/, colour: "send", from: this.marks.cores + 0.4, to: 99 },
      { match: /"(system|cpu|build)"/, colour: "tool", from: record + 3.0, to: 99 },
    ]);
    const environment = this.paila.environment;
    const cores = environment.workerCores || [];
    let html = `<div style="${rise(t, this.marks.cores)};font:600 18px var(--font-text);letter-spacing:0.08em;text-transform:uppercase;color:var(--muted)">each worker on its core</div>`;
    cores.forEach((core, index) => {
      const cpu = (this.paila.workerCpu[index] || { share: 0 }).share;
      const at = this.marks.cores + 0.3 + index * 0.35;
      html +=
        `<div class="card" style="position:relative;margin-top:22px;padding:24px 28px;${rise(t, at, Infinity, 30)}">` +
        `<div style="display:flex;justify-content:space-between;align-items:baseline"><span style="font:600 22px var(--font-text);color:var(--muted)">worker ${index + 1}</span>` +
        `<span style="font:800 54px var(--font-text);color:var(--plan)">core ${core}</span></div>` +
        `<div style="font:500 20px var(--font-text);color:var(--text);margin:8px 0 12px">CPU ${cpu.toFixed(3)} of the plan's time</div>` +
        `<svg width="476" height="16">${meter(cpu, 0, "send", eased(t, at + 0.3, at + 1.2), 476).replace(/<line[^>]*>/, "")}</svg></div>`;
    });
    html += `<div class="callout" style="position:relative;width:auto;margin-top:30px;border-left-color:var(--plan);${rise(t, this.marks.cores + 1.4)}"><p>${prose(`\`--cpus\` names ${cores.length} of the ${grouped(environment.cores)} cores that may run the process. One worker runs on each.`)}</p></div>`;
    this.cores.innerHTML = html;
  },
};

// The index of the blank line of `lines` nearest their middle, where the help splits in two.
function middleBlank(lines) {
  let best = Math.floor(lines.length / 2);
  let distance = Infinity;
  lines.forEach((line, index) => {
    if (!line.trim() && Math.abs(index - lines.length / 2) < distance) {
      best = index;
      distance = Math.abs(index - lines.length / 2);
    }
  });
  return best;
}

SCENES.outro = {
  build(root, { session }) {
    const help = session.runs.help.output;
    const split = middleBlank(help);
    const left = commandSteps("paila --help", help.slice(0, split), 0.3, { typing: 0.5, wait: 0.2, step: 0.03 });
    const leftEnd = left[1].at + split * 0.03;
    this.windows = [
      [new Terminal(root, { left: 96, top: 300, width: 852, height: 690 }, { title: "paila --help", size: 14, lineHeight: 19, padding: 18 }), left],
      [
        new Terminal(root, { left: 972, top: 300, width: 852, height: 690 }, { title: "paila --help, continued", size: 14, lineHeight: 19, padding: 18 }),
        [{ output: help.slice(split + 1), at: leftEnd, step: 0.03 }],
      ],
    ];
    this.top = element(root, "div", "abs", "left:96px;right:96px;top:64px;height:200px;display:flex;align-items:center;gap:64px");
    this.top.innerHTML =
      `<div style="font:800 150px/1 var(--font-text);letter-spacing:-0.05em;background:linear-gradient(180deg,#fff 30%,#f6b04a 140%);-webkit-background-clip:text;color:transparent;padding-bottom:18px">paila</div>` +
      `<div><div style="font:500 30px/1.4 var(--font-text);color:var(--text)">Each latency counts from the planned instant,<br>and the report names the side that was the limit.</div>` +
      `<div class="mono" style="font-size:24px;margin-top:18px"><span style="color:var(--send)">github.com/c4milo/paila</span>` +
      `<span class="t-gray">   ·   </span><span class="t-prompt">$ </span>${commandHtml("zig build -Drelease")}</div></div>`;
  },
  update(t) {
    restyle(this.top, rise(t, 0.2, Infinity, 30));
    for (const [terminal, script] of this.windows) {
      terminal.element.style.opacity = shown(t, script[0].at - 0.3).toFixed(3);
      terminal.update(t, script);
    }
  },
};
