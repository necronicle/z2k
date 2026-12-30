import { night, ignition, glow } from "./night.js";
// The lines end at the real component rows. No samples of bandwidth are implied.
const tau = Math.PI * 2,
  sin = Math.sin,
  max = Math.max,
  min = Math.min;
const ease = (n) => {
  n = max(0, min(1, n));
  return n * n * (3 - 2 * n);
};
const palette = ["39,249,198", "83,238,254", "83,168,255", "143,114,255", "65,213,249"];
const lightPalette = ["0,167,130", "12,171,183", "45,117,236", "115,88,211", "8,134,176"];
const textures = new Map();
function texture(color, light) {
  const id = color + light;
  if (textures.has(id)) return textures.get(id);
  const c = document.createElement("canvas");
  c.width = 3;
  c.height = 192;
  const ctx = c.getContext("2d"),
    g = ctx.createLinearGradient(0, 0, 0, 192);
  const alpha = light ? 0.8 : 1;
  for (const [p, a] of [
    [0, 0],
    [0.08, 0.015],
    [0.24, 0.042],
    [0.46, 0.12],
    [0.61, 0.22],
    [0.69, 0.39],
    [0.74, 0.62],
    [0.773, 0.9],
    [0.782, 0.74],
    [0.8, 0.4],
    [0.84, 0.145],
    [0.92, 0.04],
    [1, 0],
  ])
    g.addColorStop(p, "rgba(" + color + "," + a * alpha + ")");
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, 3, 192);
  textures.set(id, c);
  return c;
}
const random = (i) => Math.abs(sin(i * 76.2279 + 7.883) * 67943.254) % 1;
const stars = Array.from({ length: 160 }, (_, i) => [
  random(i * 4),
  random(i * 4 + 1),
  random(i * 4 + 2),
  random(i * 4 + 3),
]);
const reduce = matchMedia("(prefers-reduced-motion: reduce)");
let allow = !reduce.matches,
  focus = -1,
  mount = null,
  loop = 0,
  last = 0,
  elapsed = 0,
  transit = -3000,
  paused = false;
const mediaChange = (e) => {
  allow = !e.matches;
  reflow();
};
reduce.addEventListener?.("change", mediaChange);
function reflow() {
  document.documentElement.toggleAttribute("data-still", !allow);
  if (mount) request();
}
reflow();
let knownActive = true;
function request() {
  if (!mount) return;
  if (loop) cancelAnimationFrame(loop);
  loop = 0;
  last = 0;
  draw(performance.now(), true);
}
function draw(now, force = false) {
  if (!mount || document.hidden || paused || !mount.el.isConnected) return;
  const { el, ctx, w, h, hero, points, hues, active } = mount;
  const target = active ? 1 : 0;
  const raw = min(1, max(0, (now - mount.joint) / mount.span));
  const power = (mount.power = allow ? mount.start + (target - mount.start) * raw : target);
  const changing = power !== target;
  const time = now - transit;
  const fade = time < 1200 && allow ? Math.pow(sin((Math.PI * time) / 1200), 2) : 0;
  const moving = allow;
  if (moving) loop = requestAnimationFrame(draw);
  if (!force && last && now - last < (changing ? 15 : hero ? (power > 0 ? 30 : 61) : fade ? 23 : 63)) return;
  elapsed += last && allow ? min(90, now - last) : 0;
  last = now;
  const t = elapsed * 0.001,
    light = document.documentElement.dataset.theme === "light";
  const colors = light ? lightPalette : palette;
  const pulse = hero ? 1 : 0.6;
  const boost = (hero ? 0.88 : 0.53) + fade * 0.4;
  const swirl = t * (hero ? 0.69 : 0.43) + fade * 0.85;
  const sx = w < 190;
  ctx.clearRect(0, 0, w, h);
  ctx.globalCompositeOperation = light ? "source-over" : "lighter";
  if (!light) {
    ctx.fillStyle = "rgb(164,229,255)";
    for (const [x, y, size, rate] of stars) {
      const bright = sin(t * (1 + rate) + x * 76);
      const k = max(0, size * 0.7 + 0.28 * bright);
      ctx.globalAlpha = k * 0.62 * ease(x * 6) * ease((1 - x) * 7) * ease((1 - y) * 6) * ease(y * 6) * (hero ? 1 : 0.65);
      const r = size > 0.92 ? 1.3 : 0.76;
      ctx.fillRect(x * w, y * h, r, r);
      if (size > 0.966 && bright > 0.5) {
        ctx.globalAlpha *= 0.62;
        ctx.fillRect(x * w - 1.7, y * h + 0.4, 5, 0.6);
        ctx.fillRect(x * w + 0.4, y * h - 1.7, 0.6, 5);
      }
    }
  }
  ctx.globalAlpha = 1;
  const exposure = 1 - ease((power - 0.09) / 0.78);
  night(ctx, w, h, t, exposure, light, !allow);
  const stage = changing ? (active ? "igniting" : "dimming") : active ? "active" : "stars";
  if (el.dataset.phase !== stage) el.dataset.phase = stage;
  if (power < 0.0001) {
    ctx.globalAlpha = 1;
    return;
  }
  if (changing) ignition(ctx, w, h, t, power, active, light);
  const span = hero ? w - 6 : w;
  const step = w > 900 ? 2 : w < 250 ? 0.9 : 1.3;
  const muted = light ? "130,147,166" : "101,128,153";
  const order = hero ? [4, 3, 2, 1, 0] : [2, 1, 0];
  for (const i of order) {
    const state = hues[i] || "ok",
      off = state === "off";
    const grow = ease((power - 0.029 * i) / 0.875);
    if (grow <= 0.001) continue;
    const edgeAt = Math.min(1.18, grow * 1.19);
    const spread = ease((power - 0.025 * i - 0.072) * 1.27);
    const gain = (u) => (power === 1 ? 1 : ease((edgeAt - u + 0.04) * 6.1));
    const hue = off ? muted : state === "warn" ? "235,151,40" : state === "bad" ? "247,80,103" : colors[i];
    const tex = texture(hue, light);
    const luma = boost * ease(grow * 2.1) * (focus === -1 || !hero ? 1 : focus === i ? 1.22 : 0.3) * (off ? 0.26 : 1);
    const phase = swirl * (1 + 0.091 * i) + i * 0.92;
    const anchor = points[i] || h * 0.5;
    const field = (u) => {
      const split = hero ? ease((u - 0.4) * 1.75) : 0;
      const main = 0.51 + 0.123 * sin(7.35 * u + swirl * 0.87 - 0.85) + 0.078 * sin(13 * u - swirl * 0.7 + 0.46);
      const secondary =
        0.136 * sin(7.9 * u - phase + 1.3) + 0.051 * sin(12 * u + phase * 1.4) + 0.022 * sin(20 * u + phase * 0.86);
      const wave = hero
        ? main + (i - 2) * 0.054 + secondary * 0.72
        : 0.61 + 0.12 * sin(u * 7.5 + phase) + 0.22 * sin(u * 8.8 + swirl + i * 0.46) + 0.067 * sin(19 * u - phase);
      const targetY = off ? anchor + (h * 0.56 - anchor) * (1 - ease(u)) * 1.25 : wave * h * (1 - split) + anchor * split;
      const seedY = h * (0.51 + 0.05 * sin(7.2 * u + swirl * 0.87 - 0.85));
      return seedY + (targetY - seedY) * spread;
    };
    const pointsData = [];
    const waveAmplitude = (hero ? 1 : 0.85) * (light ? 0.98 : 1);
    for (let x = 0; x <= span + step; x += step) {
      const u = min(1, x / span),
        y = field(u);
      const edge = gain(u) * ease(u * (hero ? 3.9 : 3.25)) * (hero ? 1 : ease((1 - u) * 4));
      const narrow = (hero ? 1 - ease((u - 0.56) * 2.32) : 1) * (0.24 + 0.76 * spread);
      const beam =
        sin(phase * 1.8 + u * 187 + 0.86 * sin(phase * 1.3 + u * 45)) * 0.097 +
        sin(u * 67 + phase * 2.76) * 0.102 +
        sin(u * 713 - phase) * 0.087 +
        random(Math.floor(x) + i * 319) * 0.14;
      const sheen = 0.68 + sin(phase * 1.38 + u * 16) * 0.17 + sin(phase * 1.17 - u * 26) * 0.13;
      const plume = (0.78 + 0.27 * sin(phase + u * 12) + beam) * sheen;
      const len = (hero ? h * (sx ? 0.32 : 0.47) : h * 0.76) * waveAmplitude * (0.5 + 0.62 * plume) * narrow + 5;
      const strong = luma * edge * (hero ? 0.92 : 0.67) * (0.79 + 0.2 * sin(phase + u * 7));
      const a = max(0, strong * min(1.1, 0.43 + beam + sheen * 0.27));
      if (!off && a > 0.002) {
        ctx.globalAlpha = min(1, a);
        ctx.drawImage(tex, x, y - len * 0.775, step + 0.32, len);
        ctx.globalAlpha = a * 0.27;
        ctx.drawImage(tex, x, y - len * 1.13, step + 0.5, len * 1.47);
      }
      pointsData.push([u * span, y, edge, narrow]);
    }
    const lines = off ? 1 : hero ? 7 : 3;
    for (let j = 0; j < lines; j++) {
      const mid = j - (lines - 1) / 2;
      ctx.beginPath();
      for (let k = 0; k < pointsData.length; k += 2) {
        const [x, y, , narrow] = pointsData[k];
        const dy = mid * narrow * (1.46 + sin((x / span) * 15 + phase * 1.46 + j * 0.25) * 1.14);
        ctx.lineTo(x, y + dy);
      }
      if (hero) ctx.lineTo(span, anchor);
      const g = ctx.createLinearGradient(0, 0, w, 0);
      g.addColorStop(0, "rgba(" + hue + ",0)");
      if (edgeAt < 1.18) {
        const end = min(1, edgeAt + 0.035);
        g.addColorStop(min(0.25, end * 0.37), "rgba(" + hue + ",.45)");
        g.addColorStop(end * 0.79, "rgba(" + hue + ",.87)");
        g.addColorStop(end, "rgba(" + hue + "," + (hero ? gain(1) : 0) + ")");
      } else {
        g.addColorStop(hero ? 0.26 : 0.38, "rgba(" + hue + ",0.36)");
        g.addColorStop(0.63, "rgba(" + hue + ",1)");
        g.addColorStop(1, "rgba(" + hue + "," + (hero ? 1 : 0) + ")");
      }
      ctx.strokeStyle = g;
      ctx.lineWidth = off ? 1 : mid === 0 ? 1.1 : 0.53;
      ctx.globalAlpha = min(1, (luma * (mid === 0 ? 1 : 0.47)) / (1 + Math.abs(mid) * 0.21));
      if (off) ctx.setLineDash([3, 5]);
      ctx.stroke();
      if (off) ctx.setLineDash([]);
    }
    if (!hero) continue;
    if (changing && !off && grow < 0.876) {
      const x = Math.min(0.999, edgeAt * 0.89);
      ctx.globalAlpha = Math.min(1, luma * (active ? 0.96 : 0.55));
      glow(ctx, x * span, field(x), 17, hue, 0.89);
      ctx.fillStyle = light ? "rgb(" + hue + ")" : "#f3ffff";
      ctx.beginPath();
      ctx.arc(x * span, field(x), 1.48, 0, tau);
      ctx.fill();
    }
    if (!off) {
      for (let j = 0; j < 3; j++) {
        const progress = (t * (0.125 + 0.007 * i) * pulse + j * 0.33333 + 0.173 * i) % 1;
        const px = progress * span,
          py = field(progress);
        ctx.globalAlpha = min(1, luma * gain(progress) * ease(progress * 3.5) * ease((1 - progress) * 12));
        const glow = ctx.createRadialGradient(px, py, 0, px, py, 6.5);
        glow.addColorStop(0, "rgba(" + hue + ",.88)");
        glow.addColorStop(1, "rgba(" + hue + ",0)");
        ctx.fillStyle = glow;
        ctx.fillRect(px - 7, py - 7, 14, 14);
        ctx.fillStyle = light ? "rgb(" + hue + ")" : "white";
        ctx.beginPath();
        ctx.arc(px, py, j === 0 ? 1.7 : 1.05, 0, tau);
        ctx.fill();
      }
    }
    const cap = gain(1) * ease((power - 0.677) * 3.34);
    if (cap < 0.001) continue;
    ctx.globalAlpha = cap * (off ? 0.61 : 1);
    const r = focus === i ? 4.6 : 3.2;
    ctx.fillStyle = "rgb(" + hue + ")";
    ctx.strokeStyle = "rgb(" + hue + ")";
    ctx.beginPath();
    ctx.arc(span, anchor, r, 0, tau);
    ctx.lineWidth = 1.4;
    if (!off) ctx.fill();
    else ctx.stroke();
    if (!off) {
      ctx.globalAlpha = cap * (0.28 + 0.16 * sin(t * 2.3 + i));
      ctx.beginPath();
      ctx.arc(span, anchor, r + 2.1, 0, tau);
      ctx.lineWidth = 1;
      ctx.stroke();
    }
  }
  ctx.globalAlpha = 1;
}
function size() {
  if (!mount) return;
  const { el, hero, rows } = mount;
  const r = el.getBoundingClientRect();
  const w = r.width,
    h = r.height;
  if (w < 1 || h < 1) return;
  const ratio = Math.min(1.75, devicePixelRatio || 1);
  el.width = Math.round(w * ratio);
  el.height = Math.round(h * ratio);
  mount.w = w;
  mount.h = h;
  mount.ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
  mount.points = hero
    ? rows.map((row) => {
        const b = row.getBoundingClientRect();
        return b.top + b.height * 0.5 - r.top;
      })
    : [];
  request();
}
const ro = new ResizeObserver(size);
const io = new IntersectionObserver(([e]) => {
  if (e?.target === mount?.el) {
    paused = !e.isIntersecting;
    if (!paused) request();
  }
});
new MutationObserver(() => request()).observe(document.documentElement, {
  attributes: true,
  attributeFilter: ["data-theme"],
});
document.addEventListener("visibilitychange", () => {
  if (!document.hidden) request();
});
export function aurora(el, rows = [], active = true) {
  ro.disconnect();
  io.disconnect();
  if (loop) cancelAnimationFrame(loop);
  loop = 0;
  focus = -1;
  paused = false;
  last = 0;
  if (!el) {
    mount = null;
    return;
  }
  const hero = !!rows.length;
  const hues = rows.map((row) =>
    row.classList.contains("bad")
      ? "bad"
      : row.classList.contains("good")
        ? "ok"
        : row.dataset.alert === "true"
          ? "warn"
          : "off"
  );

  const ctx = el.getContext("2d");
  if (!ctx) return;
  if (hero) knownActive = active;
  else active = knownActive;
  const prev = mount?.el === el ? mount : null,
    target = active ? 1 : 0;
  const power = prev ? prev.power : target;
  const same = prev && prev.active === active;
  mount = {
    el,
    ctx,
    hero,
    rows,
    hues,
    active,
    points: [],
    w: 1,
    h: 1,
    power,
    start: same ? prev.start : power,
    joint: same ? prev.joint : performance.now(),
    span: same ? prev.span : Math.max(140, (active ? 1650 : 1260) * Math.abs(power - target)),
  };
  rows.forEach((r, i) => {
    for (const type of ["pointerenter", "focusin", "focusout", "pointerleave"])
      r.addEventListener(type, () => {
        focus = type === "pointerenter" || type === "focusin" ? i : -1;
        if (!allow) request();
      });
  });
  if (!hero) transit = performance.now();
  ro.observe(el);
  for (const row of rows) ro.observe(row);
  io.observe(el);
  size();
}
