// The scenes of the story: the title, the plan, a first run, and a server that stalls. Each scene
// builds its elements once, and `update(t)` sets them from `t`, the seconds into its chapter.
"use strict";

const SCENES = {};

function element(parent, tag, className, style = "", html = "") {
  const node = document.createElement(tag);
  if (className) node.className = className;
  node.dataset.base = style;
  if (style) node.style.cssText = style;
  if (html) node.innerHTML = html;
  parent.appendChild(node);
  return node;
}

// Sets an element's style: the style it was built with, and then `extra`, which moves.
function restyle(node, extra) {
  node.style.cssText = node.dataset.base + ";" + extra;
}

// The terminal of a scene that shows one whole report, and the notes beside it: paila's report
// fits 100 columns, but for its two share bars.
const REPORT_BOX = { left: 96, top: 150, width: 1220, height: 800 };
// A line height near a terminal's, so the box of the table joins from row to row.
const REPORT_FONT = { size: 17, lineHeight: 21 };
const NOTE_LEFT = 1350;
const NOTE_WIDTH = 474;

// A note beside a terminal: its card, and the line that ties it to its row.
class Note {
  constructor(root) {
    this.card = element(root, "div", "callout");
    this.link = element(root, "div", "abs");
  }

  // Shows the note at `opacity`, beside the row whose top is `top`, in `colour`.
  place(top, colour, opacity, title, words, left = NOTE_LEFT, width = NOTE_WIDTH) {
    const row = top === null ? 400 : top;
    const cardTop = clamp(row - 30, 160, 780);
    const slide = (1 - opacity) * 24;
    this.card.style.cssText = `left:${left}px;top:${cardTop}px;width:${width}px;opacity:${opacity.toFixed(3)};border-left-color:${colour};transform:translateX(${slide.toFixed(1)}px)`;
    this.card.innerHTML = `<h3 style="color:${colour}">${escapeHtml(title)}</h3><p>${prose(words)}</p>`;
    const linked = top === null ? 0 : opacity;
    this.link.style.cssText = `left:${left - 34}px;top:${row + 14}px;width:34px;height:2px;background:${colour};opacity:${linked.toFixed(3)}`;
  }
}

// A caption's words, with `code` in backticks.
function prose(text) {
  return escapeHtml(text).replace(/`([^`]+)`/g, "<code>$1</code>");
}

// The palette color of the side that paila's verdict badge names, as paila colors the badge.
function badgeColour(output) {
  const side = (/LIMIT · (NONE|SERVER|TOOL)/.exec(output.map(visibleText).join("\n")) || [])[1] || "NONE";
  return { NONE: "green", SERVER: "red", TOOL: "violet" }[side];
}

// The stall of a server's command in milliseconds: `stall_server 50 1000 &` stalls 50 ms.
function stallMs(command) {
  const numbers = command.split(/\s+/).filter((part) => /^\d+$/.test(part));
  return numbers.length ? Number(numbers[0]) : 0;
}

SCENES.title = {
  build(root, { session }) {
    this.word = element(root, "div", "abs", "left:0;right:0;top:250px;text-align:center;");
    this.word.innerHTML = [..."paila"]
      .map((letter) => `<span style="display:inline-block;font:800 230px/1 var(--font-text);letter-spacing:-0.05em;background:linear-gradient(180deg,#ffffff 30%,#f6b04a 140%);-webkit-background-clip:text;color:transparent">${letter}</span>`)
      .join("");
    this.dots = element(root, "div", "abs", "left:0;top:0;width:1920px;height:1080px");
    this.tagline = element(root, "div", "abs", "left:0;right:0;top:612px;text-align:center;font:600 50px var(--font-text);letter-spacing:-0.02em", "An open-loop HTTP load generator");
    this.sub = element(root, "div", "abs", "left:0;right:0;top:686px;text-align:center;font:500 28px var(--font-text);color:var(--muted)", "on colibri and Rotor &nbsp;·&nbsp; h11 &nbsp;·&nbsp; h2 &nbsp;·&nbsp; h2 over TLS &nbsp;·&nbsp; h3 &nbsp;·&nbsp; gRPC");
    this.version = element(root, "div", "abs mono", "left:0;right:0;top:820px;text-align:center;font-size:24px;white-space:pre");
    this.versionOutput = session.runs.version.output[0] || "";
  },
  update(t) {
    [...this.word.children].forEach((letter, index) => {
      const share = eased(t, 0.1 + index * 0.08, 0.9 + index * 0.08, "back");
      letter.style.transform = `translateY(${((1 - share) * 60).toFixed(1)}px)`;
      letter.style.opacity = span(t, 0.1 + index * 0.08, 0.5 + index * 0.08).toFixed(3);
    });
    let dots = "";
    const count = 41;
    for (let index = 0; index < count; index++) {
      const at = 0.7 + index * 0.055;
      const share = eased(t, at, at + 0.35, "back");
      const x = 620 + index * 17;
      dots += `<div class="abs" style="left:${x - 4}px;top:${540 - 4 - (1 - share) * 14}px;width:8px;height:8px;border-radius:4px;background:var(--plan);opacity:${span(t, at, at + 0.2).toFixed(3)};box-shadow:0 0 12px rgba(246,176,74,0.6)"></div>`;
    }
    this.dots.innerHTML = dots;
    restyle(this.tagline, rise(t, 1.0));
    restyle(this.sub, rise(t, 1.4));
    const command = "paila --version";
    const typed = command.slice(0, Math.floor(command.length * span(t, 2.6, 3.3)));
    let line = `<span class="t-prompt">$ </span>${commandHtml(typed)}`;
    if (t >= 3.6) line += `<span class="t-gray">   →   </span><span style="color:var(--text)">${escapeHtml(this.versionOutput)}</span>`;
    this.version.innerHTML = line;
    this.version.style.opacity = shown(t, 2.4).toFixed(3);
  },
};

SCENES.plan = {
  build(root, { session, chapter }) {
    const command = session.runs.stall_text.command;
    this.rateText = flagValue(command, "-r") || flagValue(command, "--rate") || "2000";
    this.rate = rateOf(this.rateText) || 2000;
    this.connections = Number(flagValue(command, "-c")) || 1;
    this.stall = stallMs(session.servers.stall.command) || 50;
    this.marks = chapter.marks;
    this.svg = element(root, "div", "abs", "left:0;top:0;width:1920px;height:1080px");
    const gap = 1000 / this.rate;
    element(root, "div", "abs mono", "left:0;right:0;top:200px;text-align:center;font-size:44px;color:var(--ink)", 'planned(<span style="color:var(--plan)">i</span>) = start + <span style="color:var(--plan)">i</span> / rate');
    this.formula = root.lastChild;
    element(root, "div", "abs", "left:0;right:0;top:272px;text-align:center;font:500 25px var(--font-text);color:var(--muted)", `<code style="font-family:var(--font-mono);color:var(--ink)">-r ${escapeHtml(this.rateText)}</code>: one planned instant each ${escapeHtml(duration(gap / 1000))}`);
    this.rateLine = root.lastChild;
  },
  update(t) {
    restyle(this.formula, rise(t, 0.2));
    restyle(this.rateLine, rise(t, 0.6));
    const marks = this.marks;
    const window_ = this.stall * 2;
    const gap = 1000 / this.rate;
    const left = 180;
    const right = 1740;
    const x = (ms) => left + (ms / window_) * (right - left);
    const axis = 560;
    const stallFrom = window_ * 0.3;
    const stallTo = stallFrom + this.stall;
    const count = Math.floor(window_ / gap);
    const every = Math.max(1, Math.ceil(count / 220));
    const sweep = lerp(-gap, window_, eased(t, 0.8, 5.0, "inOut"));
    const inStall = eased(t, marks.stall + 0.6, marks.stall + 1.6);
    const focusMs = stallFrom + this.stall * 0.22;
    let svg = "";
    const band = shown(t, marks.stall);
    svg += `<rect x="${x(stallFrom)}" y="${axis - 130}" width="${x(stallTo) - x(stallFrom)}" height="186" rx="8" fill="${tint("stall", 0.1 * band)}" stroke="${tint("stall", 0.75 * band)}" stroke-dasharray="6 6"/>`;
    svg += svgText((x(stallFrom) + x(stallTo)) / 2, axis - 148, `the server stops for ${this.stall} ms`, "chart-label", `text-anchor="middle" fill="${PALETTE.stall}" opacity="${band.toFixed(3)}" style="font-size:26px;font-weight:600"`);
    for (let index = 0; index * gap < window_; index += every) {
      const ms = index * gap;
      if (ms > sweep) break;
      const pop = span(t, 0.8 + (ms / window_) * 4.2, 1.0 + (ms / window_) * 4.2);
      let colour = PALETTE.plan;
      let fill = PALETTE.plan;
      const inside = ms >= stallFrom && ms < stallTo;
      if (inside && inStall > 0) {
        const sent = (ms - stallFrom) / gap < this.connections;
        colour = sent ? PALETTE.send : PALETTE.plan;
        fill = sent ? PALETTE.send : tint("plan", 1 - 0.85 * inStall);
      }
      const focus = Math.abs(ms - focusMs) < gap / 2 ? eased(t, marks.focus, marks.focus + 0.6, "back") : 0;
      const height = 34 + focus * 26;
      svg += `<line x1="${x(ms)}" x2="${x(ms)}" y1="${axis}" y2="${axis - height * pop}" stroke="${colour}" stroke-width="${1.5 + focus * 2}" opacity="${(pop * (0.45 + 0.55 * focus)).toFixed(3)}"/>`;
      svg += `<circle cx="${x(ms)}" cy="${axis - height * pop}" r="${3.5 + focus * 5}" fill="${fill}" stroke="${colour}" stroke-width="2" opacity="${pop.toFixed(3)}"/>`;
    }
    svg += `<line x1="${left - 20}" x2="${right + 20}" y1="${axis}" y2="${axis}" stroke="rgba(255,255,255,0.35)" stroke-width="2"/>`;
    for (let ms = 0; ms <= window_ + 1e-9; ms += window_ / 10) {
      svg += svgText(x(ms), axis + 34, `${Math.round(ms)} ms`, "chart-axis", 'text-anchor="middle"');
    }
    svg += this.legend(t, marks, axis);
    svg += this.brackets(t, marks, x, focusMs, stallTo, window_, axis);
    this.svg.innerHTML = `<svg width="1920" height="1080">${svg}</svg>`;
  },
  legend(t, marks, axis) {
    const opacity = shown(t, marks.stall + 1.2).toFixed(3);
    const y = axis + 118;
    return (
      `<g opacity="${opacity}">` +
      `<circle cx="560" cy="${y - 7}" r="7" fill="${PALETTE.send}"/>` +
      svgText(578, y, "sent: no answer yet", "chart-label") +
      `<circle cx="900" cy="${y - 7}" r="7" fill="none" stroke="${PALETTE.plan}" stroke-width="2"/>` +
      svgText(918, y, "planned: it waits for a free connection", "chart-label") +
      "</g>"
    );
  },
  brackets(t, marks, x, focusMs, stallTo, window_, axis) {
    const sentMs = stallTo + window_ * 0.012;
    const endMs = stallTo + window_ * 0.03;
    const label = shown(t, marks.focus + 0.3);
    let svg = svgText(x(focusMs), axis - 76, "request i", "chart-label", `text-anchor="middle" fill="${PALETTE.ink}" opacity="${label.toFixed(3)}" style="font-size:22px;font-weight:600"`);
    const plan = eased(t, marks.brackets, marks.brackets + 1.4, "inOut");
    const send = eased(t, marks.brackets + 1.2, marks.brackets + 1.8, "inOut");
    const planY = axis + 196;
    const sendY = axis + 268;
    const bracket = (from, to, y, colour, share, text, anchor) => {
      if (share <= 0) return "";
      const end = lerp(x(from), x(to), share);
      return (
        `<path d="M${x(from)},${y - 14} V${y} H${end} V${y - 14}" fill="none" stroke="${PALETTE[colour]}" stroke-width="4" stroke-linejoin="round"/>` +
        svgText(anchor, y + 40, text, "chart-value", `fill="${PALETTE[colour]}" text-anchor="middle" opacity="${share.toFixed(3)}"`)
      );
    };
    svg += bracket(focusMs, endMs, planY, "plan", plan, "latency from the plan", (x(focusMs) + x(endMs)) / 2);
    svg += bracket(sentMs, endMs, sendY, "send", send, "from the send", x(endMs) + 40);
    const sent = shown(t, marks.brackets + 1.0);
    svg += `<g opacity="${sent.toFixed(3)}"><line x1="${x(sentMs)}" x2="${x(sentMs)}" y1="${axis + 48}" y2="${sendY - 14}" stroke="${PALETTE.send}" stroke-dasharray="4 5" stroke-width="2"/>`;
    svg += svgText(x(sentMs) + 10, axis + 76, "sent", "chart-label", `fill="${PALETTE.send}"`) + "</g>";
    return svg;
  },
};

// The notes of the first run: the line each one explains, its colour, its title and its words.
// A colour of null is the colour of the verdict's badge.
const FIRST_NOTES = [
  [/^\s+(offered|reached)\s/, "green", "offered · reached", "`offered` is the plan. `reached` counts the requests that came back, by how each one ended."],
  [/│ latency\s/, "accent", "latency", "From the planned instant to the end of the response."],
  [/│ from send\s/, "cyan", "from send", "From the send to the end of the response. A tool with no plan reports this alone."],
  [/│ lateness\s/, "violet", "lateness", "The send instant minus the planned instant."],
  [/^\s+queue\s/, "amber", "queue", "The requests that found no free stream at their planned instant."],
  [/LIMIT ·/, null, "limit", "The side that set the numbers: the tool, the server, or none."],
  [/^\s+(waited|late)\s/, null, "waited · late", "The two shares that the verdict read, each bar with a mark at its limit."],
];
const LIVE_NOTE = [/req\/s ·/, "accent", "--progress live", "One line, redrawn ten times a second: the plan's seconds, the rate, the answers, and the decade of the p99."];

SCENES.first = {
  build(root, { session, chapter }) {
    this.marks = chapter.marks;
    const run = session.runs.first;
    const server = session.servers.plain;
    this.verdict = badgeColour(run.output);
    this.terminal = new Terminal(root, REPORT_BOX, { title: "paila — a first run", ...REPORT_FONT });
    this.script = [
      ...commandSteps(server.command, server.output, 0.4, { typing: 0.5, wait: 0.3 }),
      ...commandSteps(run.command, [...run.stderr, ...run.output], 1.6, { wait: 0.3, frames: run.frames || [] }),
    ];
    const live = this.script.find((step) => step.live !== undefined);
    this.live = live ? [live.at, live.at + live.live.length * live.step] : [0, 0];
    this.note = new Note(root);
  },
  update(t) {
    const { notes, note } = this.marks;
    const lights = FIRST_NOTES.map(([match, colour], index) => ({
      match,
      colour: colour || this.verdict,
      from: notes + index * note,
      to: notes + (index + 1) * note + (index === FIRST_NOTES.length - 1 ? 3 : 0),
    }));
    const [liveFrom, liveTo] = this.live;
    lights.push({ match: LIVE_NOTE[0], colour: LIVE_NOTE[1], from: liveFrom + 0.3, to: liveTo });
    const visible = this.terminal.update(t, this.script, lights);
    if (t < notes) {
      const opacity = t < liveFrom + 0.3 ? 0 : shown(t, liveFrom + 0.3, liveTo, 0.3);
      this.note.place(this.terminal.lineTop(visible, LIVE_NOTE[0]), PALETTE[LIVE_NOTE[1]], opacity, LIVE_NOTE[2], LIVE_NOTE[3]);
      return;
    }
    const index = clamp(Math.floor((t - notes) / note), 0, FIRST_NOTES.length - 1);
    const [match, , title, words] = FIRST_NOTES[index];
    const light = lights[index];
    const opacity = shown(t, light.from, light.to, 0.3);
    this.note.place(this.terminal.lineTop(visible, match), PALETTE[light.colour] || PALETTE.muted, opacity, title, words);
  },
};
