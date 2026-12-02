// The scene of decision 31: `--grpc` against two routes of the test server, one that answers each
// call with grpc-status 0 in its trailers, and one that answers 14 in its head alone.
"use strict";

// The two runs, the title of each window, and the second each command starts at.
const GRPC_RUNS = [
  ["grpc_ok", "POST /grpc: grpc-status 0 in the trailers", 0.6],
  ["grpc_unavailable", "POST /grpc-unavailable: grpc-status 14 in the head", 1.4],
];
// The lines that the scene lights, in order: what each call carried, its HTTP status, and its
// gRPC status.
const GRPC_LIGHTS = [
  [/^\s+request\s/, "accent"],
  [/^\s+status\s/, "cyan"],
  [/^\s+grpc\s/, "violet"],
];

SCENES.grpc = {
  build(root, { session, chapter }) {
    this.marks = chapter.marks;
    const server = session.servers.plain;
    this.strip = element(root, "div", "source", "top:150px");
    this.strip.innerHTML =
      `<span class="t-prompt">$ </span>${commandHtml(server.command)}` +
      `<span class="t-gray">  →  ${escapeHtml(server.output.join(" "))}</span>`;
    this.windows = GRPC_RUNS.map(([name, title, at], index) => {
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
    const lights = GRPC_LIGHTS.map(([match, colour], index) => ({ match, colour, from: first + index * step, to: 99 }));
    for (const { terminal, script } of this.windows) {
      terminal.element.style.opacity = shown(t, script[0].at - 0.4).toFixed(3);
      terminal.update(t, script, lights);
    }
  },
};
