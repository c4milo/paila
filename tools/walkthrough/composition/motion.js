// Helpers that each scene shares: GSAP's eases, the progress of a time inside a span, and the
// formats of numbers. Each function is pure: the same time gives the same value.
"use strict";

const EASE = {
  out: gsap.parseEase("power3.out"),
  in: gsap.parseEase("power2.in"),
  inOut: gsap.parseEase("power2.inOut"),
  expo: gsap.parseEase("expo.out"),
  back: gsap.parseEase("back.out(1.7)"),
  line: (p) => p,
};

function clamp(value, low, high) {
  return Math.min(high, Math.max(low, value));
}

// The share of the span from `from` to `to` that the time `t` has passed: 0 before, 1 after.
function span(t, from, to) {
  if (to <= from) return t >= from ? 1 : 0;
  return clamp((t - from) / (to - from), 0, 1);
}

// The eased share of a span. `ease` names a member of EASE.
function eased(t, from, to, ease = "out") {
  return EASE[ease](span(t, from, to));
}

function lerp(from, to, share) {
  return from + (to - from) * share;
}

// The opacity of something that comes in at `from` and leaves at `to`, each over `fade` seconds.
function shown(t, from, to = Infinity, fade = 0.45) {
  return Math.min(eased(t, from, from + fade, "out"), 1 - eased(t, to - fade, to, "in"));
}

// The style of an element that rises into place as it comes in.
function rise(t, from, to = Infinity, distance = 24, fade = 0.5) {
  const opacity = shown(t, from, to, fade);
  const offset = (1 - eased(t, from, from + fade * 1.4, "out")) * distance;
  return `opacity:${opacity.toFixed(3)};transform:translateY(${offset.toFixed(1)}px)`;
}

function escapeHtml(text) {
  return String(text).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;").replace(/"/g, "&quot;");
}

// A whole number with a comma each three digits, as paila's text writes counts.
function grouped(number) {
  return Math.round(number).toLocaleString("en-US");
}

// A time in seconds with three significant digits and its unit, as paila's text writes times.
function duration(seconds) {
  const units = [
    [1, "s"],
    [1e-3, "ms"],
    [1e-6, "µs"],
  ];
  for (const [scale, unit] of units) {
    if (seconds >= scale || unit === "µs") {
      const value = seconds / scale;
      const digits = value >= 100 ? 0 : value >= 10 ? 1 : 2;
      return `${value.toFixed(digits)} ${unit}`;
    }
  }
  return `${seconds} s`;
}

function percent(share, digits = 1) {
  return `${(share * 100).toFixed(digits)}%`;
}

// A colour of the palette with an opacity, from its hex value.
const PALETTE = {
  plan: "#f6b04a",
  send: "#4fc3f7",
  stall: "#ff6b6b",
  tool: "#b39dfb",
  none: "#5ee0b0",
  ink: "#edf1f7",
  muted: "#8a94a7",
  faint: "#4a5466",
  // paila's own colors in a terminal, xterm's 205, 81, 141, 42, 215 and 203 (decision 29).
  accent: "#ff5faf",
  cyan: "#5fd7ff",
  violet: "#af87ff",
  green: "#00d787",
  amber: "#ffaf5f",
  red: "#ff5f5f",
};

function tint(name, alpha) {
  const hex = PALETTE[name] || name;
  const value = parseInt(hex.slice(1), 16);
  return `rgba(${(value >> 16) & 255},${(value >> 8) & 255},${value & 255},${alpha})`;
}

// The colour of each verdict of decision 21.
function verdictColour(limit) {
  return { tool: "tool", server: "stall", none: "none" }[limit] || "muted";
}

// A rate as the command line writes it: a whole number, or one with k or M, as 2k. Null when
// the text is no rate.
function rateOf(text) {
  const match = /^(\d+(?:\.\d+)?)([kM]?)$/.exec(text || "");
  if (!match) return null;
  return Number(match[1]) * { "": 1, k: 1e3, M: 1e6 }[match[2]];
}

// A value of a flag in a command, such as the rate of `-q 2000`, or null.
function flagValue(command, flag) {
  const parts = command.split(/\s+/);
  const at = parts.indexOf(flag);
  return at >= 0 && at + 1 < parts.length ? parts[at + 1] : null;
}
