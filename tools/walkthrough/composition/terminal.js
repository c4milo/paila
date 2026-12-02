// A terminal window that types each command of a script and shows its real output, drawn from
// the time alone. A script is a list of steps:
//   { command: "paila -q 2000 ...", at: 1.0, typing: 1.6 }   typed from `at`
//   { output: ["line", ...], at: 2.8, step: 0.04 }            one line each `step` from `at`
// A line longer than the window wraps at a space, with a hanging indent. A highlight lights the
// lines it matches, and dims the others, from `from` to `to`.
"use strict";

// The labels of paila's text report, longest first, so `from send` is read before `from`.
const REPORT_LABELS = ["from send", "offered", "reached", "warm-up", "request", "latency", "lateness", "queue", "status", "errors", "connected", "workers", "limit", "tail", "machine", "build"];
const NUMBER = /\d[\d,]*(?:\.\d+)?(?:\s?(?:µs|ms|req\/s|%|s\b))?/g;
const LABEL_COLOUR = { latency: "t-plan", "from send": "t-send", lateness: "t-tool", queue: "t-stall" };
const SIDE_COLOUR = { none: "t-none", "the server": "t-stall", "the tool": "t-tool" };

// The tokens of a command, each [text, class]: the program, its flags, their values, URLs,
// quoted strings and the `&` that sends it to the background.
function commandTokens(text) {
  const tokens = [];
  let first = true;
  for (const match of text.matchAll(/("[^"]*"?)|(\s+)|([^\s"]+)/g)) {
    const [token, quoted, space] = match;
    if (space) {
      tokens.push([token, ""]);
      continue;
    }
    let cls = "t-value";
    if (quoted) cls = "t-string";
    else if (first) cls = "t-program";
    else if (token === "&") cls = "t-gray";
    else if (token.startsWith("-")) cls = "t-flag";
    else if (/^https?:/.test(token)) cls = "t-url";
    tokens.push([token, cls]);
    first = false;
  }
  return tokens;
}

// The numbers of a text, each in the class `cls`.
function numberTokens(text, cls) {
  const tokens = [];
  let last = 0;
  for (const match of text.matchAll(NUMBER)) {
    tokens.push([text.slice(last, match.index), ""], [match[0], cls]);
    last = match.index + match[0].length;
  }
  tokens.push([text.slice(last), ""]);
  return tokens;
}

// The tokens of one line of paila's text output, coloured by what the line is.
function outputTokens(text) {
  const header = /^(paila)( \S+ \([^)]*\): )(h11|h2|h3)(.*)$/.exec(text);
  if (header) return [[header[1], "t-program"], [header[2], ""], [header[3], "t-plan b"], [header[4], ""]];
  if (text === "⋯") return [[text, "t-gray"]];
  const report = /^(\s+)(\S+(?: send)?)(\s+)(.*)$/.exec(text);
  if (!report || !REPORT_LABELS.includes(report[2])) return helpTokens(text);
  const [, indent, label, gap, rest] = report;
  const tokens = [[indent, ""], [label, "t-label"], [gap, ""]];
  const side = label === "limit" ? /^(none|the server|the tool)/.exec(rest) : null;
  if (side) return tokens.concat([[side[1], SIDE_COLOUR[side[1]] + " b"]], numberTokens(rest.slice(side[1].length), "t-num"));
  return tokens.concat(numberTokens(rest, LABEL_COLOUR[label] || "t-num"));
}

// The tokens of a line of `paila --help`: a flag and its value in the colour of flags.
function helpTokens(text) {
  const flag = /^(\s+)(-.*?)(\s{2,})(\S.*)$/.exec(text);
  if (!flag) return [[text, ""]];
  return [[flag[1], ""], [flag[2], "t-flag"], [flag[3], ""], [flag[4], ""]];
}

// The tokens of one line of JSON: its keys, strings, numbers and punctuation.
function jsonTokens(text) {
  const tokens = [];
  for (const match of text.matchAll(/("(?:[^"\\]|\\.)*")(\s*:)?|(-?\d+(?:\.\d+)?(?:e-?\d+)?)|(true|false|null)|(\s+)|([^"\d\s]+)/g)) {
    const [token, string, colon, number, literal, space] = match;
    if (string && colon) tokens.push([string, "t-send"], [colon, "t-gray"]);
    else if (string) tokens.push([string, "t-string"]);
    else if (number) tokens.push([number, "t-plan"]);
    else if (literal) tokens.push([literal, "t-tool"]);
    else if (space) tokens.push([token, ""]);
    else tokens.push([token, "t-gray"]);
  }
  return tokens;
}

// The HTML of the characters from `from` to `to` of a line's tokens.
function tokensHtml(tokens, from, to) {
  let html = "";
  let at = 0;
  for (const [text, cls] of tokens) {
    const start = Math.max(from, at);
    const end = Math.min(to, at + text.length);
    if (start < end) {
      const piece = escapeHtml(text.slice(start - at, end - at));
      html += cls ? `<span class="${cls}">${piece}</span>` : piece;
    }
    at += text.length;
    if (at >= to) break;
  }
  return html;
}

// The ranges of a line's rows: the first `columns` wide, each next one `columns - indent` wide,
// each broken after the last space that fits.
function rowsOf(text, columns, indent) {
  const rows = [];
  let start = 0;
  let width = columns;
  for (let guard = 0; guard < 64 && text.length - start > width; guard++) {
    let end = text.lastIndexOf(" ", start + width);
    if (end <= start) end = start + width;
    rows.push([start, end]);
    start = text[end] === " " ? end + 1 : end;
    width = columns - indent;
  }
  rows.push([start, text.length]);
  return rows;
}

// The hanging indent of a line's rows after its first.
function indentOf(text, kind) {
  if (kind === "command") return 4;
  const report = /^(\s+\S+(?: send)?\s+)/.exec(text);
  if (kind === "output" && report && REPORT_LABELS.some((label) => report[1].trim() === label)) return report[1].length;
  return /^\s*/.exec(text)[0].length + 2;
}

class Terminal {
  // `box` places the window inside `parent`; `options` sets its title, its font size, its line
  // height and its prompt.
  constructor(parent, box, options = {}) {
    this.size = options.size || 20;
    this.lineHeight = options.lineHeight || Math.round(this.size * 1.5);
    this.prompt = options.prompt === undefined ? "$ " : options.prompt;
    this.padding = options.padding || 22;
    this.box = box;
    const frame = document.createElement("div");
    frame.className = "terminal";
    Object.assign(frame.style, { left: `${box.left}px`, top: `${box.top}px`, width: `${box.width}px`, height: `${box.height}px` });
    frame.innerHTML =
      '<div class="bar"><i style="background:#ff5f57"></i><i style="background:#febc2e"></i>' +
      `<i style="background:#28c840"></i><span>${escapeHtml(options.title || "paila")}</span></div>` +
      `<div class="body" style="font-size:${this.size}px;line-height:${this.lineHeight}px;padding:${this.padding}px ${this.padding + 6}px"></div>`;
    parent.appendChild(frame);
    this.element = frame;
    this.body = frame.querySelector(".body");
    this.rows = Math.floor((box.height - 41 - 2 * this.padding) / this.lineHeight);
    this.columns = Math.floor((box.width - 2 * this.padding - 12 - 18) / (this.size * 0.6));
    this.cache = new Map();
  }

  // The tokens and the rows of one line, which stay the same each frame.
  layout(text, kind) {
    const key = kind + "\u0000" + text;
    if (!this.cache.has(key)) {
      let tokens;
      if (kind === "command") tokens = [[this.prompt, "t-prompt"], ...commandTokens(text.slice(this.prompt.length))];
      else tokens = kind === "json" ? jsonTokens(text) : outputTokens(text);
      this.cache.set(key, { tokens, rows: rowsOf(text, this.columns, indentOf(text, kind)), indent: indentOf(text, kind) });
    }
    return this.cache.get(key);
  }

  // The rows of the script at time `t`: each command as far as it was typed, and each output line
  // shown so far, each row with the line it belongs to.
  rowsAt(script, t) {
    const rows = [];
    let typing = -1;
    for (const step of script) {
      if (t < step.at) break;
      if (step.command !== undefined) {
        const text = this.prompt + step.command;
        const typed = this.prompt.length + Math.floor(step.command.length * span(t, step.at, step.at + step.typing));
        const line = this.layout(text, "command");
        for (const [index, [from, to]] of line.rows.entries()) {
          if (index > 0 && from >= typed) break;
          rows.push({ text, html: (index ? " ".repeat(line.indent) : "") + tokensHtml(line.tokens, from, Math.min(to, typed)) });
        }
        if (typed < text.length || t < step.at + step.typing + 0.25) typing = rows.length - 1;
        continue;
      }
      const count = Math.min(step.output.length, Math.floor((t - step.at) / (step.step || 0.04)) + 1);
      for (const text of step.output.slice(0, count)) {
        const line = this.layout(text, step.json ? "json" : "output");
        for (const [index, [from, to]] of line.rows.entries()) {
          rows.push({ text, html: (index ? " ".repeat(line.indent) : "") + tokensHtml(line.tokens, from, to) });
        }
      }
    }
    return { rows, typing };
  }

  // Draws the script at time `t`, with each highlight that is lit. Returns the rows drawn.
  update(t, script, highlights = []) {
    const { rows, typing } = this.rowsAt(script, t);
    const first = Math.max(0, rows.length - this.rows);
    const visible = rows.slice(first);
    let focus = 0;
    const lit = visible.map((row) => {
      let best = null;
      for (const light of highlights) {
        if (!light.match.test(row.text)) continue;
        const strength = shown(t, light.from, light.to, 0.35);
        if (!best || strength > best.strength) best = { strength, colour: light.colour || "plan" };
      }
      if (best) focus = Math.max(focus, best.strength);
      return best;
    });
    this.body.innerHTML = visible
      .map((row, index) => {
        const light = lit[index];
        let style = `height:${this.lineHeight}px`;
        if (light && light.strength > 0) {
          style += `;background:${tint(light.colour, 0.16 * light.strength)};border-left-color:${tint(light.colour, light.strength)}`;
        } else if (focus > 0) {
          style += `;opacity:${(1 - 0.6 * focus).toFixed(3)}`;
        }
        let html = row.html;
        if (first + index === typing) html += `<span class="t-cursor">${Math.floor(t / 0.5) % 2 === 0 ? " " : ""}</span>`;
        return `<div class="line" style="${style}">${html || " "}</div>`;
      })
      .join("");
    return visible;
  }

  // The top of the first row whose line matches `pattern`, inside the terminal's parent, or null.
  lineTop(visible, pattern) {
    const index = visible.findIndex((row) => pattern.test(row.text));
    if (index < 0) return null;
    return this.box.top + 41 + this.padding + index * this.lineHeight;
  }
}

// The steps of a command and its output: the output starts once the typing ends and a beat has
// passed, as a person waits for a run.
function commandSteps(command, output, at, options = {}) {
  const typing = options.typing || clamp(command.length * 0.02, 0.5, 2.0);
  const wait = options.wait === undefined ? 0.45 : options.wait;
  return [
    { command, at, typing },
    { output, at: at + typing + wait, step: options.step || 0.035, json: options.json },
  ];
}

// The lines of a text report that a scene shows: those whose labels it names, in order, and a
// `⋯` where it leaves lines out. The first line is `header`, and a line `exit N` is `exit`.
function pickLines(output, labels) {
  const kept = [];
  let skipped = false;
  output.forEach((line, index) => {
    let label = index === 0 ? "header" : (/^\s+(from send|\S+)/.exec(line) || [])[1];
    if (/^exit \d+$/.test(line)) label = "exit";
    if (labels.includes(label)) {
      if (skipped && kept.length) kept.push("⋯");
      kept.push(line);
      skipped = false;
    } else if (line.trim()) {
      skipped = true;
    }
  });
  if (skipped) kept.push("⋯");
  return kept;
}

// A command, coloured, on one line.
function commandHtml(text) {
  return tokensHtml(commandTokens(text), 0, text.length);
}
