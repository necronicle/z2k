// One clock for all visible illustrations. Offscreen scenes own neither a timer nor a drawing loop.
const all = new Set(),
  root = document.documentElement;
let raf = 0;
function tick(now) {
  raf = 0;
  if (document.hidden || all.size === 0) {
    return;
  }
  const still = root.hasAttribute("data-still"),
    day = root.dataset.theme === "light";
  let again = false;
  for (const s of all) {
    if (!s.shown || !s.el.isConnected || !s.w || !s.h) continue;
    if (!still) again = true;
    if (!s.needs && now - s.last < 1000 / s.fps - 2.5) continue;
    const dt = s.last ? Math.min(80, now - s.last) / 1000 : 0;
    s.last = now;
    if (!still) s.t += dt;
    s.needs = false;
    s.dt = dt;
    s.still = still;
    s.day = day;
    const c = s.c;
    c.save();
    c.clearRect(0, 0, s.w, s.h);
    s.render(s);
    c.restore();
  }
  if (again && !raf) raf = requestAnimationFrame(tick);
}
const wake = () => {
  if (!raf && all.size && !document.hidden) raf = requestAnimationFrame(tick);
};
function reset() {
  for (const s of all) {
    s.needs = true;
    s.last = 0;
  }
  wake();
}
new MutationObserver(reset).observe(root, { attributes: true, attributeFilter: ["data-theme", "data-still"] });
document.addEventListener("visibilitychange", reset);
const intersection = new IntersectionObserver(
  (entries) => {
    for (const e of entries) {
      const s = e.target.__scene;
      if (!s) continue;
      s.shown = e.isIntersecting;
      s.needs = true;
      s.last = 0;
      s.el.toggleAttribute("data-away", !s.shown);
    }
    wake();
  },
  { rootMargin: "35px" }
);
function fit(el) {
  const s = el.__scene;
  if (!s) return;
  const w = el.clientWidth,
    h = el.clientHeight,
    scale = Math.min(s.limit, window.devicePixelRatio || 1);
  if (w === s.w && h === s.h && scale === s.scale) return;
  Object.assign(s, { w, h, scale, needs: true });
  if (w && h) {
    el.width = Math.round(w * scale);
    el.height = Math.round(h * scale);
    s.c.setTransform(scale, 0, 0, scale, 0, 0);
  }
}
const geometry = new ResizeObserver((entries) => {
  for (const e of entries) fit(e.target);
  wake();
});
export function stage(el, render, fps = 30, limit = 2) {
  const s = { el, c: el.getContext("2d"), last: 0, t: 0, needs: true, shown: false, render, fps, limit };
  if (!s.c) return () => {};
  el.__scene = s;
  all.add(s);
  geometry.observe(el);
  intersection.observe(el);
  fit(el);
  wake();
  return () => {
    geometry.unobserve(el);
    intersection.unobserve(el);
    all.delete(s);
    delete el.__scene;
  };
}
export function invalidate(el) {
  if (el?.__scene) {
    el.__scene.needs = true;
    wake();
  }
}
export const pi = Math.PI,
  TAU = pi * 2,
  rnd = (i) => Math.abs(Math.sin(i * 131.09 + 0.486) * 34566.219) % 1;
export const clamp = (p) => Math.max(0, Math.min(1, p));
export const ease = (p) => {
  const a = clamp(p);
  return a * a * (3 - 2 * a);
};
export function tint(c, x, y, a, color, r) {
  if (a <= 0 || r <= 0) return;
  c.save();
  c.globalAlpha *= Math.min(1, a);
  c.fillStyle = color;
  c.beginPath();
  c.arc(x, y, r, 0, TAU);
  c.fill();
  c.restore();
}
export function ramp(c, x, y, x2, y2, stops) {
  const g = c.createLinearGradient(x, y, x2, y2);
  for (let i = 0; i < stops.length; i++) {
    const p = stops[i];
    if (Array.isArray(p)) g.addColorStop(...p);
    else g.addColorStop(i / (stops.length - 1), p);
  }
  return g;
}
export function shape(c, points, fill, stroke, lw = 1) {
  const path = typeof points === "string" ? new Path2D(points) : points;
  if (fill) {
    c.fillStyle = fill;
    c.fill(path);
  }
  if (stroke) {
    c.lineWidth = lw;
    c.strokeStyle = stroke;
    c.stroke(path);
  }
}
export function round(c, x, y, w, h, r, fill, stroke, lw = 1) {
  const p = new Path2D();
  p.roundRect(x, y, w, h, r);
  shape(c, p, fill, stroke, lw);
}
export function ellipse(c, x, y, rx, ry, fill, edge, lw = 1, tilt = 0) {
  const p = new Path2D();
  p.ellipse(x, y, rx, ry, tilt, 0, TAU);
  shape(c, p, fill, edge, lw);
}
export function snapshot(w, h, scale, fn) {
  const el = document.createElement("canvas");
  el.width = Math.ceil(w * scale);
  el.height = Math.ceil(h * scale);
  const c = el.getContext("2d");
  c.scale(scale, scale);
  fn(c);
  return el;
}
