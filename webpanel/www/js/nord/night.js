// Vector and canvas assets for the two service states. Coordinates in logical pixels.
const TAU = Math.PI * 2,
  sin = Math.sin,
  cos = Math.cos,
  max = Math.max,
  min = Math.min;
const rand = (i) => Math.abs(Math.sin(i * 137.131 + 79.89) * 37839.71) % 1;
const stars = Array.from({ length: 590 }, (_, i) => [
  rand(i * 5),
  rand(i * 5 + 1),
  rand(i * 5 + 2),
  rand(i * 5 + 3),
  rand(i * 5 + 4),
]);
const mist = new Map();
export function glow(c, x, y, r, color, a = 1) {
  if (a < 0.001 || r < 0.1) return;
  if (!mist.has(color)) {
    const el = document.createElement("canvas"),
      z = el.getContext("2d");
    el.width = el.height = 96;
    const g = z.createRadialGradient(48, 48, 0, 48, 48, 48);
    for (const [at, v] of [
      [0, 1],
      [0.14, 0.59],
      [0.32, 0.29],
      [0.53, 0.112],
      [0.74, 0.039],
      [1, 0],
    ])
      g.addColorStop(at, "rgba(" + color + "," + v + ")");
    z.fillStyle = g;
    z.fillRect(0, 0, 96, 96);
    mist.set(color, el);
  }
  const p = c.globalAlpha;
  c.globalAlpha = min(1, p * a);
  c.drawImage(mist.get(color), x - r, y - r, 2 * r, 2 * r);
  c.globalAlpha = p;
}
export function glint(ctx, x, y, r, tonic, shade, a = 1, stretch = 1) {
  if (a < 0.006 || r < 0.05) return;
  ctx.save();
  ctx.translate(x, y);
  ctx.globalAlpha *= min(1, a);
  glow(ctx, 0, 0, 9 * r, tonic, 0.45);
  ctx.fillStyle = shade;
  ctx.beginPath();
  ctx.arc(0, 0, r * 0.88, 0, TAU);
  ctx.fill();
  ctx.scale(r, r * stretch);
  ctx.beginPath();
  ctx.moveTo(0, -6.1);
  for (let i = 0; i < 4; i++) {
    ctx.quadraticCurveTo(0.32, -0.37, 6.1, 0);
    ctx.rotate(Math.PI / 2);
  }
  ctx.fill();
  ctx.restore();
}
function meteor(c, x, y, len, alpha, light) {
  const tint = light ? "47,107,213" : "142,218,255";
  const g = c.createLinearGradient(x, y, x + len, y - 0.42 * len);
  g.addColorStop(0, "rgba(" + tint + ",.95)");
  g.addColorStop(0.25, "rgba(" + tint + ",.42)");
  g.addColorStop(1, "rgba(" + tint + ",0)");
  c.save();
  c.globalAlpha *= alpha;
  c.strokeStyle = g;
  c.beginPath();
  c.moveTo(x, y);
  c.lineTo(x + len, y - len * 0.42);
  c.lineWidth = 1;
  c.stroke();
  glow(c, x, y, 5, tint, 0.94);
  c.restore();
}
const dipper = [
  [0, 0.25],
  [0.16, 0.14],
  [0.32, 0.16],
  [0.5, 0.27],
  [0.72, 0.22],
  [0.77, 0.4],
  [0.56, 0.46],
];
export function night(c, w, h, t, exposure, light, still) {
  if (exposure <= 0) return;
  const slim = w < 190,
    s = Math.min(w * 0.84, h * 1.12),
    cx = w * 0.51,
    cy = h * (slim ? 0.44 : 0.484),
    gold = light ? "180,104,12" : "255,209,129";
  const ink = light ? "46,96,179" : "150,209,255",
    white = light ? "#3878ac" : "#f6ffff";
  c.save();
  c.globalAlpha = exposure;
  // Faint, oblique band of stars. No static copy of the running aurora is used here.
  const haze = light ? "65,147,220" : "48,96,174";
  c.save();
  c.translate(cx, cy);
  c.rotate(-0.56);
  c.scale(w / 280, h / 445);
  glow(c, 10, 0, 178, haze, light ? 0.16 : 0.37);
  glow(c, -41, 13, 120, light ? "135,148,227" : "85,60,135", light ? 0.12 : 0.24);
  c.restore();
  const count = max(115, min(stars.length, Math.floor(w * h * 0.0035)));
  for (let i = 0; i < count; i++) {
    const [x, y, a, v, u] = stars[i];
    const pos = i % 3 === 0 ? 0.74 - 0.52 * x + ((y + u) * 0.5 - 0.5) * 0.64 : y;
    const k = 0.6 + 0.4 * sin(t * (0.58 + v * 1.55) + a * 42 + u * 23);
    const rim = min(1, x * 8, (1 - x) * 8, pos * 5, (1 - pos) * 5);
    if (rim < 0) continue;
    c.globalAlpha = (0.14 + 0.56 * a) * (0.42 + k * 0.58) * exposure * rim;
    c.fillStyle = light ? "#437abd" : v > 0.91 ? "#fff3d2" : "#c6ebff";
    const r = (slim ? 0.55 : 0.61) + Math.pow(a, 4) * 1.03;
    c.fillRect(x * w, pos * h, r, r);
    if (u > 0.938 && a > 0.51) glint(c, x * w, pos * h, 0.6 + 0.51 * k, ink, white, k * 0.86);
  }
  // Polaris and Ursa Minor. The stars breathe independently of the service lights.
  const pts = dipper.map(([x, y]) => [cx + (x - 0.38) * s, cy + (y - 0.301) * s]);
  c.globalAlpha = exposure * (light ? 0.35 : 0.25);
  c.lineWidth = 0.7;
  c.strokeStyle = "rgb(" + ink + ")";
  c.beginPath();
  for (const [x, y] of [...pts, pts[3]]) c.lineTo(x, y);
  c.stroke();
  for (const [i, [x, y]] of pts.entries()) {
    const p = 0.5 + 0.5 * cos(t * (i ? 0.82 : 1.19) + i * 1.8);
    c.globalAlpha = exposure * (0.68 + 0.3 * p);
    glow(c, x, y, (i ? 14 : 34) + (i ? 5 : 10) * p, i ? ink : gold, i ? 0.49 : 0.6);
    const k = (i ? 1.08 : 1.73) * (slim ? 0.78 : 1);
    glint(c, x, y, k * (0.78 + 0.35 * p), i ? ink : gold, i ? white : light ? "#9b5c12" : "#fff0b3", 1, i ? 1.08 : 1.33);
  }
  const u = (t + 2.87) % 11.75;
  if (!still && u < 1.38) {
    c.globalAlpha = exposure;
    meteor(c, w * (0.89 - u * 0.49), h * (0.21 + u * 0.37), min(91, w * 0.35), 0.84 * sin((Math.PI * u) / 1.38), light);
  }
  c.restore();
}
export function ignition(c, w, h, t, power, lighting, light) {
  if (power >= 1 || power <= 0) return;
  c.save();
  const spot = 0.11 + 0.72 * Math.pow(power, 1.43);
  const x = w * spot,
    y = h * (0.516 + 0.04 * sin(8 * spot));
  const intensity = sin(power * Math.PI);
  const hue = light ? "0,144,169" : "81,228,217";
  c.globalAlpha = Math.max(0.01, intensity);
  glow(c, x, y, Math.min(w * 0.39, h * 0.42), hue, lighting ? 0.42 : 0.19);
  if (lighting) glint(c, x, y, 1.6 + 2.3 * intensity, hue, light ? "#2b9aa9" : "#ecfff8", 0.85, 1.6);
  for (let i = 0; i < (w < 170 ? 23 : 76); i++) {
    const [a, b, u, v, r] = stars[i];
    const flight = lighting ? power : 1 - power;
    const u0 = flight * (0.25 + u * 0.94),
      side = i % 2 ? -1 : 1;
    const px = lighting ? x + w * (a - 0.44) * (0.095 + u0 * 0.52) : w * a;
    const py = lighting
      ? y + h * (side * u0 * b * 0.56 + sin(4 * u0 + v * 13) * 0.028)
      : h * (0.51 + (b - 0.5) * (0.35 + flight * 0.46) - flight * flight * v * 0.18);
    const k = 0.3 + 0.7 * Math.abs(sin(t * 3 + r * 7));
    c.globalAlpha = intensity * k * (lighting ? 0.94 : 0.66);
    const tint = i % 2 ? hue : light ? "84,102,230" : "169,146,255";
    glow(c, px, py, 3 + r * 3, tint, 0.76);
    c.fillStyle = "rgb(" + tint + ")";
    c.fillRect(px, py, r + 0.48, r + 0.48);
  }
  c.restore();
}
