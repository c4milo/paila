// The scene of the requests that get no answer: a timeout against a server that stalls, then a
// value past its limits, a port with no server and a server that answers once, each with the
// exit status that `echo "exit $?"` prints.
"use strict";

// The notes of the timeout run: the line each one explains, its colour, its title and its words.
const ANSWER_NOTES = [
  [/^\s+errors\s/, "red", "errors", "`-t` ends a request with no response that long after its send. It fails, with the cause `timeout`."],
  [/^\s+connected\s/, "cyan", "connected", "The connections that the clients opened at the start and after it, and the timeout of `-t`."],
];

// The lines of a long report that a case shows.
const ANSWER_LINES = [/^ paila\s/, /^\s+reached\s/, /^\s+[╭│╰]/, /^\s+connected\s/, /^\s+errors\s/, /^\s*LIMIT ·/, /^exit \d+$/];

// The three runs that end another way: the run, the server it names, and its window's title.
const ANSWER_CASES = [
  ["refused_value", null, "a value past its limits"],
  ["no_server", "gone", "a port with no server"],
  ["no_response", "silent", "a server that answers once"],
];
const ANSWER_BOXES = [
  { left: 96, top: 150, width: 870, height: 250 },
  { left: 96, top: 418, width: 870, height: 284 },
  { left: 990, top: 150, width: 834, height: 552 },
];

// The steps of a case: its server's start, a `kill %1` when the session stopped the server, and
// the run, whose output a long report shows in part.
function caseScript(run, server) {
  const output = [...run.stderr, ...run.output];
  const shown = output.length > 8 ? pickLines(output, ANSWER_LINES) : output;
  const steps = [];
  let at = 0;
  if (server) {
    steps.push(...commandSteps(server.command, server.output, 0, { typing: 0.5, wait: 0.2 }));
    at = 0.9;
    if (server.stopped) {
      steps.push({ command: "kill %1", at, typing: 0.3 });
      at += 0.6;
    }
  }
  return steps.concat(commandSteps(run.command, shown, at, { typing: 0.9, wait: 0.5, step: 0.06 }));
}

// The sentence of `paila --help` that names each exit status.
function exitSentence(help) {
  const start = help.findIndex((line) => line.startsWith("Exit status"));
  if (start < 0) return "";
  const lines = [];
  for (const line of help.slice(start)) {
    if (!line.trim()) break;
    lines.push(line.trim());
  }
  return lines.join(" ");
}

SCENES.answer = {
  build(root, { session, chapter }) {
    this.marks = chapter.marks;
    const run = session.runs.timeout;
    const server = session.servers.long;
    this.terminal = new Terminal(root, REPORT_BOX, { title: "paila — a timeout", ...REPORT_FONT });
    this.script = [
      ...commandSteps(server.command, server.output, 0.3, { typing: 0.6, wait: 0.3 }),
      ...commandSteps(run.command, [...run.stderr, ...run.output], 1.4, { wait: 0.9 }),
    ];
    this.notes = ANSWER_NOTES.map(() => new Note(root));
    this.cases = ANSWER_CASES.map(([name, serverName, title], index) => ({
      terminal: new Terminal(root, ANSWER_BOXES[index], { title, size: 15, lineHeight: 18, padding: 18 }),
      script: caseScript(session.runs[name], serverName ? session.servers[serverName] : null),
    }));
    this.exits = element(root, "div", "card", "left:96px;top:722px;width:1728px;height:208px;padding:30px 38px");
    const sentence = escapeHtml(exitSentence(session.runs.help.output)).replace(/\b([0-3])\b/g, '<b class="mono" style="color:var(--plan)">$1</b>');
    this.exits.innerHTML =
      `<div style="font:600 18px var(--font-text);letter-spacing:0.08em;text-transform:uppercase;color:var(--muted)">paila --help</div>` +
      `<div style="font:500 31px/1.45 var(--font-text);color:var(--ink);margin-top:12px">${sentence}</div>`;
  },
  update(t) {
    const marks = this.marks;
    const leave = 1 - eased(t, marks.cases - 0.6, marks.cases, "in");
    this.terminal.element.style.opacity = leave.toFixed(3);
    const lights = ANSWER_NOTES.map(([match, colour], index) => ({ match, colour, from: marks.notes + index * marks.note, to: marks.notes + (index + 1) * marks.note }));
    const visible = leave > 0 ? this.terminal.update(t, this.script, lights) : [];
    ANSWER_NOTES.forEach(([match, colour, title, words], index) => {
      const light = lights[index];
      const opacity = leave <= 0 || t < light.from ? 0 : shown(t, light.from, light.to, 0.3) * leave;
      this.notes[index].place(leave > 0 ? this.terminal.lineTop(visible, match) : null, PALETTE[colour], opacity, title, words);
    });
    this.cases.forEach(({ terminal, script }, index) => {
      const at = marks.cases + index * marks.case;
      // A window comes in once the timeout's terminal has left.
      terminal.element.style.opacity = shown(t, Math.max(at - 0.3, marks.cases)).toFixed(3);
      terminal.update(t - at, script, [{ match: /^exit \d+$/, colour: "plan", from: marks.exits - at, to: 99 }]);
    });
    restyle(this.exits, rise(t, marks.exits, Infinity, 30));
  },
};
