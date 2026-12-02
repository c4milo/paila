// The film: it builds each chapter's scene once, and `render(T)` draws the frame at second `T`
// from `T` alone. A paused GSAP timeline holds the clock, and HyperFrames seeks it frame by frame.
"use strict";

const SESSION = JSON.parse(document.getElementById("session").textContent);
const FILM = JSON.parse(document.getElementById("chapters").textContent);

// A caption's words, with each {name} of the session filled in.
function filled(text) {
  const stall = stallMs(SESSION.servers.stall.command);
  return text.replace(/\{stall\}/g, `${stall} ms`);
}

const stage = document.getElementById("stage");
const built = FILM.chapters.map((chapter) => {
  const root = element(stage, "div", "scene");
  const scene = Object.create(SCENES[chapter.id]);
  scene.build(root, { session: SESSION, chapter });
  return { chapter, root, scene };
});

const tag = document.getElementById("chapter");
const tagNumber = tag.querySelector(".number");
const tagTitle = tag.querySelector(".title");
const mark = document.getElementById("mark");
const caption = document.getElementById("caption");
const progress = document.getElementById("progress");
const numbered = FILM.chapters.filter((chapter) => chapter.number);
const fills = numbered.map((chapter) => {
  const segment = element(progress, "div", "segment", `flex:${chapter.duration} 1 0`);
  return element(segment, "div", "fill");
});

// The opacity of a chapter at `t` seconds into it: it fades in and out over FILM.fade, but the
// first chapter starts shown and the last one ends shown.
function chapterOpacity(chapter, t) {
  const first = chapter.start === 0;
  const last = chapter === FILM.chapters[FILM.chapters.length - 1];
  const fadeIn = first ? 1 : eased(t, 0, FILM.fade, "out");
  const fadeOut = last ? 1 : 1 - eased(t, chapter.duration - FILM.fade, chapter.duration, "in");
  return Math.min(fadeIn, fadeOut);
}

function drawCaption(chapter, t) {
  const captions = chapter.captions || [];
  let index = -1;
  captions.forEach(([at], position) => {
    if (t >= at) index = position;
  });
  if (index < 0) {
    caption.innerHTML = "";
    return;
  }
  const [at, text] = captions[index];
  const end = index + 1 < captions.length ? captions[index + 1][0] : chapter.duration;
  const opacity = shown(t, at + 0.15, end, 0.35);
  const offset = (1 - eased(t, at + 0.15, at + 0.7)) * 14;
  caption.innerHTML = `<div style="opacity:${opacity.toFixed(3)};transform:translateY(${offset.toFixed(1)}px)">${prose(filled(text))}</div>`;
}

function render(T) {
  let current = null;
  for (const { chapter, root, scene } of built) {
    const t = T - chapter.start;
    if (t < 0 || t >= chapter.duration + (chapter === FILM.chapters[FILM.chapters.length - 1] ? 1 : 0)) {
      root.style.display = "none";
      continue;
    }
    current = chapter;
    const opacity = chapterOpacity(chapter, t);
    root.style.display = "";
    root.style.opacity = opacity.toFixed(3);
    root.style.transform = `translateY(${((1 - eased(t, 0, FILM.fade * 1.6)) * (chapter.start === 0 ? 0 : 18)).toFixed(1)}px)`;
    scene.update(t);
  }
  if (!current) return;
  const t = T - current.start;
  const chrome = current.number ? chapterOpacity(current, t) : 0;
  tag.style.opacity = chrome.toFixed(3);
  mark.style.opacity = chrome.toFixed(3);
  progress.style.opacity = (current.number ? 1 : shown(T, 6, Infinity)).toFixed(3);
  tagNumber.textContent = current.number || "";
  tagTitle.textContent = current.title || "";
  caption.style.opacity = chrome.toFixed(3);
  drawCaption(current, t);
  numbered.forEach((chapter, index) => {
    fills[index].style.width = `${(span(T, chapter.start, chapter.start + chapter.duration) * 100).toFixed(2)}%`;
  });
}

const clock = { t: 0 };
const timeline = gsap.timeline({ paused: true });
timeline.to(clock, { t: FILM.duration, duration: FILM.duration, ease: "none", onUpdate: () => render(clock.t) }, 0);
window.__timelines = window.__timelines || {};
window.__timelines["main"] = timeline;
render(0);
timeline.seek(0);
