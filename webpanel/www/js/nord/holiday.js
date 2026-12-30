import { winterGreeting } from "../chrome.js";
import { stage, invalidate, TAU, rnd, ease, tint, ramp, shape, ellipse, snapshot, round } from "./stage.js";
import { glow, glint } from "./night.js";
const { sin, cos, max, min, abs, floor } = Math;
const $ = (s, node = document) => node.querySelector(s);
let dispose = () => {},
  greeting = "",
  land = null,
  entry = null,
  midnight,
  originalIcon;
const gold = "255,186,75",
  snow = "181,221,255";
const tones = ["255,177,66", "99,225,211", "255,99,100", "255,201,101", "118,171,255", "255,178,69", "202,145,255"];
const rgb = (c) => "rgb(" + c + ")";
function star(c, x, y, r, depth, fill, stroke) {
  const p = new Path2D();
  for (let i = 0; i < 10; i++) {
    const a = (i * TAU) / 10 - Math.PI / 2,
      k = i % 2 ? r * depth : r;
    p.lineTo(x + k * cos(a), y + k * sin(a));
  }
  p.closePath();
  shape(c, p, fill, stroke, 0.52);
}
function orb(c, x, y, r, color, day, sway, style) {
  c.save();
  c.translate(x, y);
  c.rotate(sway);
  c.lineWidth = 0.72;
  c.strokeStyle = day ? "#936c36" : "#b39160";
  c.beginPath();
  c.moveTo(0, -1);
  c.lineTo(0, 7);
  c.stroke();
  round(c, -2.75, 6, 5.5, 4, 1.1, ramp(c, -3, 7, 3, 7, ["#b3833d", "#fff6d6", "#f5b959", "#8c612a"]));
  c.translate(0, r + 9);
  const g = c.createRadialGradient(-r * 0.4, -r * 0.54, 0.01, -r * 0.21, -r * 0.24, r * 1.32);
  g.addColorStop(0, "#ffffee");
  g.addColorStop(0.16, "rgb(" + color + ")");
  g.addColorStop(0.48, "rgb(" + color + ")");
  g.addColorStop(0.9, "#091622");
  g.addColorStop(1, "#d7f4fa");
  glow(c, 0, 0, 2.9 * r, color, 0.29);
  tint(c, 0, 0, 1, g, r);
  c.beginPath();
  c.arc(0, 0, r, 0, TAU);
  c.strokeStyle = "rgba(255,241,205,.63)";
  c.lineWidth = 0.62;
  c.stroke();
  c.clip();
  c.lineWidth = 0.8;
  c.strokeStyle = "#fff9d8";
  if (style === 1) {
    for (const h of [-3, 0, 3]) {
      c.globalAlpha = h ? 0.48 : 0.89;
      c.beginPath();
      c.moveTo(-r, h - 1.4);
      c.quadraticCurveTo(0, h + 3.2, r, h - 1.4);
      c.stroke();
    }
  } else {
    c.save();
    c.translate(0.8, 1.05);
    c.globalAlpha = 0.87;
    for (let i = 0; i < 6; i++) {
      c.rotate(TAU / 6);
      c.beginPath();
      c.moveTo(0, 0);
      c.lineTo(0, -r * 0.7);
      c.moveTo(-1.83, -r * 0.57);
      c.lineTo(0, -r * 0.38);
      c.lineTo(1.83, -r * 0.57);
      c.stroke();
    }
    c.restore();
  }
  ellipse(c, -r * 0.37, -r * 0.52, r * 0.18, r * 0.1, "rgba(255,255,255,.8)", null, 1, -0.5);
  c.restore();
}
function lamps({ c, w, h, day, t }) {
  const flat = h < 34,
    swags = flat ? 3 : w > 325 ? 2 : 1,
    pad = flat ? 5 : 11;
  const extent = (w - 2 * pad) / swags,
    dip = flat ? 7 : min(22, extent * 0.123);
  const at = (q) => -1 + 4 * q * (1 - q) * dip;
  const ink = day ? "#b18a54" : "#796b50";
  if (w < 65) return;
  for (let i = 0; i < swags; i++) {
    const x = pad + i * extent;
    c.strokeStyle = ink;
    c.lineWidth = 0.95;
    c.beginPath();
    c.moveTo(x, -1);
    c.quadraticCurveTo(x + extent * 0.5, dip * 2 - 1, x + extent, -1);
    c.stroke();
    const n = max(3, floor(extent / (flat ? 16 : 21)));
    for (let j = 0; j < n; j++) {
      const u = (j + 0.5) / n,
        k = i * n + j,
        xp = x + extent * u,
        y = at(u);
      if (!flat && abs(u - 0.5) < 0.055) continue;
      const intensity = 0.67 + 0.27 * sin(2.8 * t + k * 0.83) + 0.055 * sin(5.1 * t + 3 * k);
      const hue = tones[(k + 1) % tones.length];
      c.save();
      c.translate(xp, y);
      c.rotate(0.13 * sin(t * 1.7 + k) + (1 - 2 * u) * 0.29);
      const r = flat ? 1.45 : 2.25;
      glow(c, 0, r * 2.4, 7 * r, hue, (day ? 0.56 : 0.84) * intensity);
      round(c, -r * 0.62, -0.1, 1.24 * r, 1.51 * r, 0.55, ink);
      ellipse(c, 0, 2.57 * r, r, 1.49 * r, rgb(hue));
      ellipse(c, -0.15, 2.57 * r, r * 0.61, r * 1.06, "rgba(255,254,215," + intensity + ")");
      glow(c, 0, 2.67 * r, 3.52 * r, hue, intensity * 0.42);
      c.restore();
    }
    if (!flat && extent > 105)
      orb(
        c,
        x + extent * 0.5,
        dip - 1,
        extent < 155 ? 6.2 : 8.1,
        i % 2 ? "246,72,72" : "31,192,189",
        day,
        sin(t * 1.36 + i) * 0.071,
        1 - i
      );
  }
  const x = w / 2,
    y = swags === 2 ? 0 : at(0.5);
  if (!flat && swags === 1) return;
  const scale = flat ? 0.57 : 1;
  c.save();
  c.translate(x, y);
  c.rotate(0.037 * sin(t * 1.4));
  c.scale(scale, scale);
  c.strokeStyle = ink;
  c.beginPath();
  c.moveTo(0, 0);
  c.lineTo(0, 13);
  c.stroke();
  glow(c, 0, 21, 27, gold, 0.55 + 0.18 * sin(t * 2.2));
  star(
    c,
    0,
    21,
    10.6,
    0.46,
    ramp(c, -7, 10, 8, 32, ["#df8c35", "#fff6bf", "#f8b951", "#ee9b33"]),
    day ? "#a76e21" : "#ffe8b5"
  );
  glint(c, 0, 20, 0.86, gold, "#fffbe5", 0.83 + 0.13 * cos(3 * t));
  c.restore();
}
function pine(c, x, y, h, fill, cap, salt, detail = false) {
  c.save();
  c.translate(x, y);
  c.scale(h / 100, h / 100);
  c.fillStyle = fill;
  c.fillRect(-1.6, -34, 3.2, 35);
  const layers = detail ? 16 : 10;
  for (let i = 0; i < layers; i++) {
    const u = i / (layers - 1),
      w = (3 + u * (detail ? 28 : 24)) * (0.85 + 0.22 * rnd(i + salt)),
      top = -100 + u * 77;
    const path = new Path2D(),
      tips = detail ? 11 : 5;
    path.moveTo(0, top - 2);
    for (let j = 0; j <= tips; j++) {
      const k = j / tips;
      const a = top + (10 + u * 8) * k;
      const z = k === 0 ? 0 : rnd(j * 19 + salt + i);
      path.lineTo(-k * w, a - z * 1.7);
      path.lineTo(-k * w + 1.7, a + z * 2.9);
    }
    path.lineTo(0, top + 13 + u);
    for (let j = tips; j >= 0; j--) {
      const k = j / tips,
        a = top + (10 + u * 8) * k,
        z = rnd(7 * j + i + salt);
      path.lineTo(k * w * (0.83 + 0.16 * z) - 1.4, a + z * 3);
      path.lineTo(k * w, a - z * 1.6);
    }
    path.closePath();
    c.fillStyle = fill;
    c.fill(path);
    if (cap) {
      c.globalAlpha = detail ? 0.49 + 0.28 * rnd(18 * i + salt) : 0.32;
      c.lineWidth = detail ? 1.24 : 1.52;
      c.strokeStyle = cap;
      c.lineJoin = "round";
      for (const v of [-1, 1]) {
        c.beginPath();
        c.moveTo(0, top + 0.25);
        for (let j = 1; j <= tips; j++) {
          const k = j / tips;
          c.lineTo(v * k * w, top + (9 + u * 8) * k + rnd(j * 19 + salt + i) * 1.8);
        }
        c.stroke();
      }
      c.globalAlpha = 1;
    }
  }
  c.restore();
}
function chalet(c, x, y, k, day) {
  c.save();
  c.translate(x, y);
  c.scale(k, k);
  glow(c, 0, -13, 52, gold, day ? 0.26 : 0.37);
  shape(c, "M-24-22H4V0H-24Z", day ? "#4f6380" : "#1e3446");
  shape(c, "M1-22L14-34 28-22V0H1Z", "#644137");
  shape(c, "M-29-20L-16-36H15L2-20Z", day ? "#f6fcff" : "#9ebfda");
  shape(c, "M-30-19L-17-35H15L30-20", "", day ? "#fdfdff" : "#e1edf7", 2.1);
  shape(c, "M-2-19L14-35 30-20", null, "#fee1b6", 1.2);
  c.fillStyle = day ? "#666a7d" : "#355063";
  c.fillRect(-10, -41, 5, 8);
  for (const [xx, yy] of [
    [-19, -14],
    [-10, -14],
    [8, -16],
    [17, -16],
    [13, -25],
  ]) {
    const s = yy === -25 ? 3 : 4.3;
    glow(c, xx + 1.5, yy + 2, s * 2.87, gold, 0.74);
    c.fillStyle = "#ffcf65";
    c.fillRect(xx, yy, s, s * 1.5);
    c.fillStyle = "#ad5737";
    c.fillRect(xx + s / 2, yy, 0.48, s * 1.5);
    c.fillRect(xx, yy + s * 0.63, s, 0.5);
  }
  c.restore();
}
function landscape(c, w, h, day, x0, y0, ht) {
  const m = matchMedia("(max-width:740px)").matches,
    y = h - 8;
  const hill = (x, i) =>
    y -
    h * (0.046 + 0.023 * sin(x * 0.016 + i * 0.4) + 0.012 * cos(x * 0.042 + i) + 0.014 * cos(x * 0.033 + i * 0.5)) +
    (i - 1) * h * 0.055;
  const blue = day ? "#cadae5" : "#132939",
    shade = day ? "#91aec3" : "#0b1923";
  const g = ramp(c, 0, h * 0.55, 0, h, ["#2657b100", day ? "#b7d4e92a" : "#1b3d5b44", day ? "#bcdaed9a" : "#1b374f9a"]);
  c.fillStyle = g;
  c.fillRect(0, h * 0.55, w, h * 0.45);
  for (let i = 0; i < 2; i++) {
    const points = [];
    const slope = new Path2D();
    for (let x = 0; x < w + 6; x += 6) {
      const u = x / w;
      const top =
        h -
        h *
          ((i ? 0.107 : 0.167) +
            0.041 * cos(22 * u + i) +
            0.019 * cos(54 * u) +
            0.059 * Math.abs(sin(21 * u + 2 * i)) +
            0.011 * cos(128 * u + i) +
            0.008 * rnd(x));
      points.push([x, top]);
      slope.lineTo(x, top);
    }
    slope.lineTo(w + 6, h);
    slope.lineTo(0, h);
    slope.closePath();
    const s = day
      ? [
          ["#bbd6e9", "#eff8fc"],
          ["#a5c5dc", "#dbe9f2"],
        ]
      : [
          ["#29435b", "#0c1a2a"],
          ["#1b3951", "#0a1823"],
        ];
    c.fillStyle = ramp(c, 0, h * 0.7, 0, h, s[i]);
    c.fill(slope);
    for (let j = 1; j < points.length; j++) {
      const [x, z] = points[j],
        [a, b] = points[j - 1];
      if (z < b) continue;
      c.fillStyle = day ? "#f7fdffa3" : "rgba(156,201,236," + (0.053 + 0.15 * rnd(j)) + ")";
      c.beginPath();
      c.moveTo(x, z);
      c.lineTo(a, b);
      c.lineTo(a - 6 - rnd(j) * 16, b + 5 + rnd(j) * 20);
      c.fill();
    }
  }
  for (let i = 0; i < 2; i++) {
    const p = new Path2D();
    p.moveTo(0, h);
    for (let x = 0; x <= w + 5; x += 5) p.lineTo(x, hill(x, i));
    p.lineTo(w + 6, h);
    c.fillStyle = ramp(c, 0, h * 0.85, 0, h, [i ? blue : shade, day ? "#e8f3f7" : "#0b1825"]);
    c.fill(p);
    const n = Math.floor(w / (i ? 6.5 : 3.9));
    for (let j = 0; j < n; j++) {
      const x = (j * w) / n + 3 * rnd(j + i),
        k = (0.24 + 0.76 * rnd(j + 100 + i)) * h * (i ? 0.109 : 0.061);
      const intensity = 0.46 + 0.5 * rnd(j * 6 + i * 88);
      c.save();
      c.globalAlpha = intensity;
      pine(c, x, hill(x, i) + 3, k, i ? shade : blue, i === 1 && k > 27 ? (day ? "#eefaff" : "#5c859c") : null, j);
      c.restore();
    }
  }
  const house = x0 + (m ? ht * 0.67 : -ht * 0.78),
    size = ht / 137;
  chalet(c, house, y0 + 2, size, day);
  const field = new Path2D();
  field.moveTo(0, h);
  for (let i = 0; i <= w + 6; i += 4) field.lineTo(i, y0 + 0.6 + 5.5 * sin((i - x0) * 0.019) + 3.5 * sin((i - x0) * 0.061));
  field.lineTo(w + 6, h);
  c.fillStyle = ramp(c, 0, y0 - 8, 0, h, day ? ["#f5fbff", "#d4e5f3"] : ["#7295ae", "#294661", "#102c42"]);
  c.fill(field);
  c.strokeStyle = day ? "#ffffffb2" : "#a4defa70";
  c.lineWidth = 0.75;
  c.stroke(field);
  c.save();
  c.translate(x0, y0);
  c.scale(1, 0.24);
  glow(c, 0, 0, ht * 0.76, gold, day ? 0.18 : 0.44);
  c.restore();
  for (const side of [-1, 1])
    for (let j = 0; j < 3; j++) {
      const x = x0 + side * ht * (1.3 + j * 0.33),
        k = ht * (0.41 + 0.34 * rnd(j * 19 + side));
      pine(c, x, h - 2, k, shade, day ? "#fafcff" : "#89afcc", 332 + j * 17);
    }
  const foliage = ramp(
    c,
    x0 - ht * 0.3,
    y0 - ht * 0.6,
    x0 + ht * 0.3,
    y0,
    day ? ["#348478", "#1c575c", "#4b7d86"] : ["#26615a", "#082a2b", "#233b44"]
  );
  pine(c, x0, y0 + 1, ht, foliage, day ? "#feffff" : "#9ad2e3", 55, true);
  const b = [];
  c.save();
  c.lineWidth = 0.78;
  c.strokeStyle = day ? "#cb8b38" : "#ffda87b8";
  for (let j = 0; j < 5; j++) {
    const k = 0.17 + j * 0.155,
      wide = (k * 0.226 + 0.02) * ht;
    c.beginPath();
    for (let i = 0; i <= 30; i++) {
      const q = i / 30,
        z = x0 + wide * (2 * q - 1),
        y = y0 - ht + ht * (k + 0.036 * sin(q * 0.99 * Math.PI) + 0.032 * (j % 2 === 0 ? q : 1 - q));
      c.lineTo(z, y);
      if (i % max(2, 6 - j) === 0)
        b.push([z, y, 1 + rnd(j + i) * 0.65, (i + j) % 3 ? gold : tones[(j * 9 + i) % tones.length]]);
    }
    c.stroke();
  }
  c.restore();
  star(c, x0, y0 - ht - 1, ht * 0.069, 0.46, day ? "#da8627" : "#ffd260", "#fff1c9");
  return b;
}

function snowDrift(c, w, h, t, day, count) {
  c.save();
  const tint = day ? "#649cc0" : "#e1f4ff";
  c.fillStyle = tint;
  for (let i = 0; i < count; i++) {
    const v = rnd(i * 9 + 2),
      r = 0.44 + v * v * 1.24;
    const y = (((h + 15) * rnd(i * 9 + 3) + t * (9 + v * 23)) % (h + 15)) - 5;
    const x = (rnd(i * 9 + 7) * w + t * (3.1 + v * 3) + 11 * sin(t * 0.75 + i * 21) + w) % (w + 4);
    const f = 1 - Math.abs(0.48 - x / w) * 1.31;
    c.globalAlpha = (0.09 + 0.5 * rnd(i * 9 + 4)) * f * (0.79 + 0.2 * sin(t * 1.4 + i)) * ease(y / 16);
    c.beginPath();
    c.arc(x, y, r, 0, TAU);
    c.fill();
    if (v > 0.953) glow(c, x, y, 5.2, snow, 0.54);
  }
  c.restore();
}
function display(s) {
  const { c, w, h, day, t, scale, still } = s;
  const tiny = matchMedia("(max-width:740px)").matches;
  const ht = tiny ? min(69, w * 0.163) : max(75, min(w * 0.086, h * 0.289, 126));
  const x0 = w * (tiny ? 0.181 : w < 940 ? 0.494 : 0.477),
    y0 = h - 9;
  const sig = [w, h, day, scale].join("/");
  if (sig !== s.sig) {
    s.sig = sig;
    s.hills = snapshot(w, h, scale, (ctx) => {
      s.bulbs = landscape(ctx, w, h, day, x0, y0, ht);
    });
  }
  c.save();
  // A soft mask keeps the status text clear while the forest spreads right across the sky.
  const flat = ramp(
    c,
    0,
    0,
    w,
    0,
    tiny
      ? [
          [0, "#ffffffdd"],
          [0.21, "white"],
          [0.55, "#ffffff40"],
          [1, "#ffffff34"],
        ]
      : [
          [0, "#ffffff40"],
          [0.24, "#ffffff88"],
          [0.38, "#fff"],
          [0.58, "#fff"],
          [0.76, "#ffffff48"],
          [1, "#ffffff29"],
        ]
  );
  c.drawImage(s.hills, 0, 0, w, h);
  c.globalCompositeOperation = "destination-in";
  c.fillStyle = flat;
  c.fillRect(0, 0, w, h);
  c.restore();
  c.save();
  c.globalCompositeOperation = day ? "source-over" : "lighter";
  for (let i = 0; i < s.bulbs.length; i++) {
    const [x, y, r, color] = s.bulbs[i],
      k = r * (tiny ? 0.59 : 0.91),
      bright = 0.69 + 0.3 * sin(3.16 * t + 1.38 * i);
    glow(c, x, y, 6 * k, color, 0.72 * bright);
    tint(c, x, y, 0.95, rgb(color), k);
    tint(c, x, y, 0.77, "#fffbe2", k * 0.59);
  }
  const starY = y0 - ht - 1;
  glow(c, x0, starY, ht * 0.32, gold, 0.62 + 0.19 * sin(t * 1.95));
  glint(c, x0, starY, ht * 0.016 * (1 + 0.13 * sin(t * 1.95)), gold, day ? "#ffedab" : "#fff8cb", 1, 1.1);
  c.restore();
  snowDrift(c, w, h, t, day, min(182, Math.floor(w / 7) + 17));
  if (s.burst != null) {
    const dt = t - s.burst;
    if (still || dt > 3.25) {
      delete s.burst;
      s.el.classList.remove("winter-fireworks");
      return;
    }
    c.save();
    c.lineCap = "round";
    c.globalCompositeOperation = day ? "source-over" : "lighter";
    for (let j = 0; j < 4; j++) {
      const time = dt - j * 0.36,
        dx = (tiny ? [0.22, 0.67, 0.39, 0.77] : [0.43, 0.57, 0.51, 0.36])[j];
      if (time <= 0 || time > 2.15) continue;
      const x = dx * w,
        y = h * (tiny ? [0.63, 0.345, 0.48, 0.7] : [0.36, 0.27, 0.5, 0.24])[j],
        tintColor = [gold, "62,214,227", "247,112,139", "164,144,255"][j];
      if (time < 0.35) {
        const u = time / 0.35,
          px = x0 + (x - x0) * u,
          py = starY + (y - starY) * u;
        c.strokeStyle = day ? "#b64535" : "#fff4d3";
        c.globalAlpha = 0.76;
        c.lineWidth = 1.15;
        c.beginPath();
        c.moveTo(px + (x0 - x) * 0.07, py + (starY - y) * 0.088);
        c.lineTo(px, py);
        c.stroke();
        glow(c, px, py, 9, tintColor);
        continue;
      }
      const age = time - 0.35,
        R = min(w * 0.205, h * 0.26),
        drag = 1.95;
      for (let i = 0; i < 68; i++) {
        const a = (TAU * i) / 68 + rnd(j * 7 + i) * 0.16,
          v = R * (0.47 + 0.53 * rnd(i * 11 + 7)),
          f = (q) => [
            (1 - Math.exp(-q * drag)) * cos(a) * v + x,
            (1 - Math.exp(-q * drag)) * sin(a) * v + y + 0.14 * q * q * R,
          ];
        const [x1, y1] = f(age),
          [x2, y2] = f(max(0, age - 0.09));
        c.globalAlpha = 1 - ease(age / (0.8 + 0.88 * rnd(i + 65 * j)));
        if (c.globalAlpha <= 0) continue;
        c.beginPath();
        c.moveTo(x2, y2);
        c.lineTo(x1, y1);
        c.strokeStyle = i % 5 ? rgb(tintColor) : day ? "#cf8525" : "#fff9cb";
        c.lineWidth = 1.28;
        c.stroke();
        glow(c, x1, y1, 4.5, tintColor, 0.61);
      }
    }
    c.restore();
  }
}
function startShow() {
  if (!land?.__scene || document.documentElement.hasAttribute("data-still")) return;
  const s = land.__scene;
  s.burst = s.t;
  land.classList.add("winter-fireworks");
  invalidate(land);
}
function makeCanvas(parent, cls) {
  const canvas = document.createElement("canvas");
  canvas.className = cls;
  canvas.setAttribute("aria-hidden", "true");
  parent.append(canvas);
  return canvas;
}
const rocket =
  '<svg width="22" height="22" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" stroke-linecap="round" aria-hidden="true"><path d="m3 21 3-12 9 9Z" fill="currentColor" fill-opacity=".15"/><path d="m5.4 13.2 5.5 5.6M12 9c0-4 3-3 1-7m2 10c4-4 6 0 7-4M8 6 6 3m12 11 2 2m-2-9 2-2m-2 15 1 1"/></svg>';
function attach() {
  if (entry === $(".hero") && greeting === document.body.getAttribute("data-season-label")) return;
  dispose();
  land = null;
  entry = $(".hero");
  document.body.setAttribute("data-season-label", greeting);
  document.body.toggleAttribute("data-holiday", !!greeting);
  const area = $(".festoon"),
    ic = $("link[rel=icon]");
  if (!greeting) {
    ic.href = originalIcon;
    return;
  }
  const hat = $("#winter-hat")?.outerHTML,
    mark = $(".brand svg > g")?.outerHTML;
  if (hat && mark)
    ic.href =
      "data:image/svg+xml," +
      encodeURIComponent('<svg xmlns="http://www.w3.org/2000/svg" viewBox="135 -8 136 136">' + mark + hat + "</svg>");
  const nodes = [],
    release = [];
  const add = (parent, name, fn, fps, scale = 2) => {
    const n = makeCanvas(parent, name);
    nodes.push(n);
    release.push(stage(n, fn, fps, scale));
    return n;
  };
  add(area, "party-lights", lamps, 24);
  if (entry) {
    $(".winter-message", entry).textContent = greeting;
    const btn = $(".winter-spark", entry);
    btn.innerHTML = rocket;
    btn.onclick = startShow;
    land = add(entry, "solstice", display, 30, 1.6);
  } else {
    add(
      $("#sky"),
      "northern-snow",
      ({ c, w, h, t, day }) => snowDrift(c, w, h, t, day, Math.floor(w * 0.095) + 25),
      22,
      1.5
    );
  }
  dispose = () => {
    for (const fn of release) fn();
    for (const n of nodes) n.remove();
  };
}
function calendar() {
  clearTimeout(midnight);
  const now = new Date(),
    next = new Date(now);
  next.setHours(24, 0, 0, 0);
  greeting = winterGreeting(now);
  attach();
  midnight = setTimeout(calendar, max(1000, next.getTime() - now.getTime()));
}
let saluting = false;
export function holiday() {
  if (!originalIcon) {
    originalIcon = $("link[rel=icon]").getAttribute("href");
    $(".brand").addEventListener("click", (e) => {
      if (!greeting || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey) return;
      if (entry?.isConnected) startShow();
      else saluting = true;
    });
    document.addEventListener("visibilitychange", () => {
      if (!document.hidden) calendar();
    });
    window.addEventListener("pageshow", calendar);
  }
  calendar();
  if (saluting && entry?.isConnected) {
    saluting = false;
    requestAnimationFrame(startShow);
  }
}
