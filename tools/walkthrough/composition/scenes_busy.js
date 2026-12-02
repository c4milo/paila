// The scene of decision 28: a worker that wakes before each planned send, beside one that never
// sleeps with `--busy-poll`. Both runs hold the server to one core and the workers to others.
"use strict";

// The two runs, the title of each window, and the second each command starts at.
const BUSY_RUNS = [
  ["busy_default", "the default: a worker wakes before each send", 0.6],
  ["busy_poll", "--busy-poll: a worker never sleeps", 1.4],
];
// The lines that the scene lights, in order: the lateness, the latency, and the CPU of each worker.
const BUSY_LIGHTS = [
  [/│ lateness\s/, "violet", "lateness"],
  [/│ latency\s/, "accent", "latency"],
  [/^\s+workers\s/, "cyan", "workers"],
];

SCENES.busy = {
  build(root, { session, chapter }) {
    this.marks = chapter.marks;
    const server = session.servers.pinned;
    this.strip = element(root, "div", "source", "top:150px");
    this.strip.innerHTML =
      `<span class="t-prompt">$ </span>${commandHtml(server.command)}` +
      `<span class="t-gray">  →  ${escapeHtml(server.output.join(" "))}</span>`;
    this.windows = BUSY_RUNS.map(([name, title, at], index) => {
      const run = session.runs[name];
      const box = { left: 96 + index * 876, top: 216, width: 852, height: 730 };
      return {
        terminal: new Terminal(root, box, { title, size: 14, lineHeight: 17, padding: 18 }),
        script: commandSteps(run.command, [...run.stderr, ...run.output], at, { typing: 1.0, wait: 0.6, step: 0.03 }),
      };
    });
  },
  update(t) {
    const { lights: first, light: step } = this.marks;
    this.strip.style.opacity = shown(t, 0.1).toFixed(3);
    const lights = BUSY_LIGHTS.map(([match, colour], index) => ({
      match,
      colour,
      from: first + index * step,
      to: index === BUSY_LIGHTS.length - 1 ? 99 : first + (index + 1) * step,
    }));
    for (const { terminal, script } of this.windows) {
      terminal.element.style.opacity = shown(t, script[0].at - 0.4).toFixed(3);
      terminal.update(t, script, lights);
    }
  },
};
