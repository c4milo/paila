// A terminal window that types each command of a script and shows its real output, drawn from
// the time alone. paila's own colors come from the escape codes it wrote, in xterm's 256 colors
// (decision 29); the composition adds no color to its output. A script is a list of steps:
//   { command: "paila -q 2000 ...", at: 1.0, typing: 1.6 }   typed from `at`
//   { output: ["line", ...], at: 2.8, step: 0.04 }            one line each `step` from `at`
//   { live: ["frame", ...], at: 3.0, step: 0.1 }               one line redrawn each `step`
// A line longer than the window wraps at a space, with a hanging indent. A highlight lights the
// lines it matches, and dims the others, from `from` to `to`.
"use strict";

const ESCAPE = /\x1b\[([0-9;]*)([A-Za-z])/g;
// xterm's first 16 colors; paila writes none of them, but a code may name one.
const XTERM_BASE = ["#000000", "#cd0000", "#00cd00", "#cdcd00", "#0000ee", "#cd00cd", "#00cdcd", "#e5e5e5", "#7f7f7f", "#ff0000", "#00ff00", "#ffff00", "#5c5cff", "#ff00ff", "#00ffff", "#ffffff"];
const CUBE_LEVELS = [0, 95, 135, 175, 215, 255];

// The color of index `n` of xterm's 256 colors.
function xterm(n) {
  if (n < 16) return XTERM_BASE[n];
  const hex = (value) => value.toString(16).padStart(2, "0");
  if (n >= 232) {
    const level = 8 + 10 * (n - 232);
    return `#${hex(level)}${hex(level)}${hex(level)}`;
  }
  const index = n - 16;
  return `#${hex(CUBE_LEVELS[Math.floor(index / 36)])}${hex(CUBE_LEVELS[Math.floor(index / 6) % 6])}${hex(CUBE_LEVELS[index % 6])}`;
}

// The style that the codes of one escape set on `state`: 0 ends each, 1 is bold, 38;5;N a color
// and 48;5;N a background.
function applyCodes(state, codes) {
  const parts = codes === "" ? [0] : codes.split(";").map(Number);
  for (let index = 0; index < parts.length; index++) {
    const code = parts[index];
    if (code === 0) Object.assign(state, { bold: false, color: null, background: null });
    else if (code === 1) state.bold = true;
    else if (code === 22) state.bold = false;
    else if ((code === 38 || code === 48) && parts[index + 1] === 5) {
      state[code === 38 ? "color" : "background"] = xterm(parts[index + 2]);
      index += 2;
    } else if (code === 39) state.color = null;
    else if (code === 49) state.background = null;
  }
}

function styleOf(state) {
  let style = "";
  if (state.bold) style += "font-weight:700;";
  if (state.color) style += `color:${state.color};`;
  if (state.background) style += `background:${state.background};`;
  return style;
}

// The text of a line as a reader sees it, with each escape code left out.
function visibleText(text) {
  return text.replace(ESCAPE, "");
}

// The tokens of a line that paila colored, each [text, class, style].
function escapeTokens(text) {
  const tokens = [];
  const state = { bold: false, color: null, background: null };
  let last = 0;
  for (const match of text.matchAll(ESCAPE)) {
    if (match.index > last) tokens.push([text.slice(last, match.index), "", styleOf(state)]);
    if (match[2] === "m") applyCodes(state, match[1]);
    last = match.index + match[0].length;
  }
  if (last < text.length) tokens.push([text.slice(last), "", styleOf(state)]);
  return tokens;
}

// The tokens of a command, each [text, class]: the program, its flags, their values, URLs,
// quoted strings and the `&` that sends it to the background. A person's shell colors these.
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
    else if (token === "&" || token === ";") cls = "t-gray";
    else if (token.startsWith("-")) cls = "t-flag";
    else if (/^https?:/.test(token)) cls = "t-url";
    tokens.push([token, cls]);
    first = false;
  }
  return tokens;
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

// The HTML of the visible characters from `from` to `to` of a line's tokens.
function tokensHtml(tokens, from, to) {
  let html = "";
  let at = 0;
  for (const [text, cls, style] of tokens) {
    const start = Math.max(from, at);
    const end = Math.min(to, at + text.length);
    if (start < end) {
      const piece = escapeHtml(text.slice(start - at, end - at));
      html += cls || style ? `<span${cls ? ` class="${cls}"` : ""}${style ? ` style="${style}"` : ""}>${piece}</span>` : piece;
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

// The hanging indent of a line's rows after its first: a command's 4, the column after a
// report's label, or the line's own indent and 2.
function indentOf(text, kind) {
  if (kind === "command") return 4;
  const label = /^( {2}[a-z][a-z-]*(?: send)?\s{2,})\S/.exec(text);
  if (kind === "output" && label) return label[1].length;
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

  // The visible text, the tokens and the rows of one line, which stay the same each frame.
  layout(text, kind) {
    const key = kind + "\u0000" + text;
    if (!this.cache.has(key)) {
      const visible = visibleText(text);
      let tokens;
      if (kind === "command") tokens = [[this.prompt, "t-prompt"], ...commandTokens(text.slice(this.prompt.length))];
      else if (kind === "json") tokens = jsonTokens(text);
      else tokens = escapeTokens(text);
      const indent = indentOf(visible, kind);
      this.cache.set(key, { visible, tokens, rows: rowsOf(visible, this.columns, indent), indent });
    }
    return this.cache.get(key);
  }

  // The rows of a line, each with the visible text of its line, so a highlight can find it.
  pushLine(rows, text, kind, typed = Infinity) {
    const line = this.layout(text, kind);
    for (const [index, [from, to]] of line.rows.entries()) {
      if (index > 0 && from >= typed) break;
      rows.push({ text: line.visible, html: (index ? " ".repeat(line.indent) : "") + tokensHtml(line.tokens, from, Math.min(to, typed)) });
    }
  }

  // The rows of the script at time `t`: each command as far as it was typed, the frame of a live
  // line, and each output line shown so far.
  rowsAt(script, t) {
    const rows = [];
    let typing = -1;
    for (const step of script) {
      if (t < step.at) break;
      if (step.command !== undefined) {
        const text = this.prompt + step.command;
        const typed = this.prompt.length + Math.floor(step.command.length * span(t, step.at, step.at + step.typing));
        this.pushLine(rows, text, "command", typed);
        if (typed < text.length || t < step.at + step.typing + 0.25) typing = rows.length - 1;
      } else if (step.live !== undefined) {
        const index = Math.floor((t - step.at) / step.step);
        if (index < step.live.length) this.pushLine(rows, step.live[index], "output");
      } else {
        const count = Math.min(step.output.length, Math.floor((t - step.at) / (step.step || 0.04)) + 1);
        for (const text of step.output.slice(0, count)) this.pushLine(rows, text, step.json ? "json" : "output");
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
// passed, as a person waits for a run. A run with `frames` draws its live line first, ten frames
// a second, and its report after it.
function commandSteps(command, output, at, options = {}) {
  const typing = options.typing || clamp(command.length * 0.02, 0.5, 2.0);
  const wait = options.wait === undefined ? 0.45 : options.wait;
  const steps = [{ command, at, typing }];
  let from = at + typing + wait;
  if (options.frames && options.frames.length) {
    steps.push({ live: options.frames, at: from, step: LIVE_FRAME_S });
    from += options.frames.length * LIVE_FRAME_S;
  }
  steps.push({ output, at: from, step: options.step || 0.035, json: options.json });
  return steps;
}
// The seconds between two frames of paila's live line: it redraws ten times a second.
const LIVE_FRAME_S = 0.1;

// The lines of an output that a scene shows: those whose visible text matches one of `tests`,
// in order, and a `⋯` where it leaves lines out between two of them.
function pickLines(output, tests) {
  const kept = [];
  let skipped = false;
  for (const line of output) {
    const visible = visibleText(line);
    if (tests.some((test) => test.test(visible))) {
      if (skipped && kept.length) kept.push("⋯");
      kept.push(line);
      skipped = false;
    } else if (visible.trim()) {
      skipped = true;
    }
  }
  return kept;
}

// The value of a column of the report's table of percentiles, such as the p99 of `latency`.
function tableValue(output, row, column) {
  const cells = (line) => visibleText(line).replace(/[│╭╮╰╯─]/g, "").trim().split(/\s{2,}/);
  const header = output.find((line) => /\bp50\b.*\bp99\b/.test(visibleText(line)));
  const values = output.find((line) => new RegExp(`│ ${row}\\s`).test(visibleText(line)));
  if (!header || !values) return "";
  const at = cells(header).indexOf(column);
  return at < 0 ? "" : cells(values)[at + 1] || "";
}

// A command, coloured, on one line.
function commandHtml(text) {
  return tokensHtml(commandTokens(text), 0, text.length);
}

// One line that paila colored, on one line.
function paintedHtml(text) {
  return tokensHtml(escapeTokens(text), 0, visibleText(text).length);
}
