import { sequence, quiet } from "./animate.js";
const g = window.gsap;
const selectors = [
  [".theme-toggle", "[data-theme-btn][aria-pressed=true]"],
  [".jump-index", ".jump-link.current"],
  [".strat-tabs", ".strat-tab.active"],
  [".segmented", ".seg-on,[aria-checked=true]"],
];
const holders = new Map();
function mount(box, s) {
  const bar = document.createElement("span");
  bar.setAttribute("aria-hidden", "true");
  bar.className = "glide";
  const state = { box, s, bar, active: null, x: 0, y: 0, w: 0, h: 0 };
  holders.set(box, state);
  box.append(bar);
  box.classList.add("has-marker");
  return state;
}
const dirty = new Set();
let raf = null;
function draw(states, resize = false) {
  const metrics = [];
  for (const h of states) {
    if (!h.box.isConnected) continue;
    const a = h.box.querySelector(h.s);
    if (!a || !a.clientWidth) {
      h.bar.hidden = true;
      continue;
    }
    metrics.push([h, a, a.offsetLeft, a.offsetTop, a.offsetWidth, a.offsetHeight]);
  }
  for (const [h, a, x, y, w, n] of metrics) {
    const b = h.bar;
    if (h.active === a && x === h.x && y === h.y && w === h.w && n === h.h && !b.hidden) continue;
    const idle = resize || !h.active || b.hidden || quiet();
    b.hidden = false;
    b.style.width = w + "px";
    b.style.height = n + "px";
    const lastX = h.x,
      lastY = h.y,
      sw = h.w / w,
      sh = h.h / n;
    if (idle) {
      g?.killTweensOf(b);
      if (g) g.set(b, { x, y, scaleX: 1, scaleY: 1 });
      else b.style.transform = "translate(" + x + "px," + y + "px)";
    } else {
      const t = sequence(b, "bar");
      t.fromTo(
        b,
        { x: lastX, y: lastY, scaleX: sw, scaleY: sh },
        { x, y, scaleX: 1, scaleY: 1, duration: 0.34, ease: "power3.out" }
      );
    }
    Object.assign(h, { x, y, w, h: n, active: a });
  }
}
const flush = () => {
  raf = null;
  draw(dirty);
  dirty.clear();
};
export function dirtyMarker(source) {
  const box = source.closest?.(".has-marker");
  const h = holders.get(box);
  if (!h) return;
  dirty.add(h);
  if (!raf) raf = requestAnimationFrame(flush);
}
const ro = new ResizeObserver((entries) => draw(entries.map((e) => holders.get(e.target)).filter(Boolean), true));
export function placeMarkers() {
  for (const [k, state] of holders)
    if (!k.isConnected) {
      dirty.delete(state);
      holders.delete(k);
      ro.unobserve(k);
    }
  const current = [];
  for (const [s, a] of selectors)
    for (const box of document.querySelectorAll(s)) {
      if (holders.has(box)) continue;
      const item = mount(box, a);
      ro.observe(box);
      current.push(item);
    }
  draw(current, true);
}
document.fonts.ready.then(() => draw(holders.values(), true));
