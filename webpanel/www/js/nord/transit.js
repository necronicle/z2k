import { TAU, pi, rnd, ease, clamp, tint, ellipse, ramp, shape, round } from "./stage.js";
import { glow, glint } from "./night.js";
const { sin, cos, abs, exp, min, max, sqrt } = Math;
const silver = ["#71899c", "#d0e1eb", "#9babbe", "#617789", "#d1e1ee"];
const ice = "132,197,251",
  aqua = "40,222,202",
  amber = "255,173,77",
  iris = "157,131,255",
  blue = "69,151,254",
  dark = "64,91,129";
const ink = (color, a = 1) => "rgba(" + color + "," + clamp(a) + ")";
function begin(s, height) {
  const { w, h, c } = s;
  const k = min(w / 520, h / height);
  c.translate((w - 520 * k) / 2, (h - height * k) / 2);
  c.scale(k, k);
  c.lineCap = "round";
  c.lineJoin = "round";
}
function slide(s, name, target, speed = 5) {
  if (s[name] === undefined || s.still) s[name] = target;
  else if (abs(target - s[name]) < 0.0009) s[name] = target;
  else s[name] += (target - s[name]) * (1 - exp(-speed * s.dt));
  return s[name];
}
function stardust(s, y, r, color) {
  const { c, day, t } = s;
  c.save();
  c.translate(260, y);
  c.scale(1, 0.46);
  glow(c, 0, 0, r, color, day ? 0.13 : 0.145);
  c.restore();
  for (let i = 0; i < 51; i++) {
    const x = rnd(i + 4) * 500 + 10,
      q = y + (rnd(i + 381) - 0.5) * y * 1.78;
    const star = 0.32 + 0.68 * abs(sin(0.89 * t + i * 2.36));
    tint(c, x, q, 0.12 + 0.37 * star, day ? "#608397" : "#9fbddd", rnd(49 + i) * 0.8 + 0.3);
    if (i % 17 === 1) glint(c, x, q, 0.65, ice, day ? "#558abb" : "#daecff", star * 0.74);
  }
}
function orbit(c, x, y, r, b, a, k, hue, strong, day) {
  const t = cos(a),
    u = sin(a);
  const at = (q) => [x + r * cos(q) * t - b * sin(q) * u, y + r * cos(q) * u + b * sin(q) * t];
  ellipse(c, x, y, r, b, null, ink(hue, 0.075 + 0.19 * strong), 0.82, a);
  for (let m = 0; m < 16; m++) {
    const [px, py] = at(k - m * 0.016);
    tint(c, px, py, (1 - m / 16) * (0.22 + 0.65 * strong), ink(hue), 1.3 - 0.055 * m);
  }
  const [px, py] = at(k);
  glow(c, px, py, 10, hue, 0.6 * strong);
  tint(c, px, py, 0.53 + 0.47 * strong, day ? ink(hue) : "#e1ffff", 1.77);
}
function radio(c, x, y, a, day, strong, t) {
  c.save();
  c.translate(x, y);
  c.rotate(a);
  round(c, -3, -47, 6, 49, 2.8, ramp(c, -3, 0, 3, 0, ["#373e51", "#91a5b8", "#4d596c", "#2d3443"]), "#1a2637", 0.64);
  round(c, -4, -10, 8, 16, 3, "#35475b", "#768e9c", 0.82);
  if (strong > 0.005) {
    c.strokeStyle = ink(day ? "15,127,169" : ice, 0.58 * strong);
    c.lineWidth = 1.3;
    for (let i = 0; i < 3; i++) {
      const k = (t * 0.47 + i / 3) % 1;
      c.globalAlpha = sin(k * pi) * 0.9;
      c.beginPath();
      c.arc(0, -43, 7 + 16 * k, -2.14, -0.99);
      c.stroke();
    }
  }
  c.restore();
}
function router(c, x, y, t, day, strong) {
  c.save();
  c.translate(x, y);
  const on = day ? "18,152,142" : aqua;
  c.save();
  c.translate(0, 24);
  c.scale(1, 0.22);
  glow(c, 0, 0, 67, day ? dark : ice, day ? 0.33 : 0.21);
  c.restore();
  radio(c, -31, -4, -0.137, day, strong, t);
  radio(c, 31, -4, 0.137, day, strong, t + 0.16);
  round(c, -40, 10, 12, 11, 2, "#172332");
  round(c, 28, 10, 12, 11, 2, "#172332");
  round(c, -47, -3, 94, 20, 6, ramp(c, -46, 0, 49, 0, ["#314459", "#293547", "#273449", "#55647b"]), "#688096", 1);
  shape(
    c,
    "M-47 1Q-47 -2 -44 -5L-34 -16Q-32 -19 -27 -19H27Q32 -19 34 -16L44 -5Q47 -2 47 1Q47 4 41 4H-41Q-47 4 -47 1Z",
    ramp(c, 4, -21, 7, 6, day ? ["#778ca5", "#a3b7cb", "#cbd7df"] : ["#586b82", "#334761", "#718a9e"]),
    "#b2c3cd",
    0.88
  );
  for (let j = 0; j < 5; j++)
    for (const side of [-1, 1]) {
      const a = side * (16 + j * 3.7);
      shape(c, "M" + a + " 0l" + -side * 4.7 + " -11", null, "#203249", 1.35);
    }
  shape(c, "M-9 -12H8L-7 -2H9", null, day ? "#126d73" : "#99f5ea", 2.85);
  for (let j = 0; j < 6; j++) {
    const k = j === 0 ? 0.7 : strong * (0.69 + 0.3 * sin(j + 5 * t)),
      x = -36 + 6 * j;
    tint(c, x, 10, 1, "#0d2932", 1.76);
    glow(c, x, 10, 5.9, on, k);
    tint(c, x, 10, k, "#80ffcd", 1.29);
  }
  round(c, 23, 8.5, 17, 2.1, 1.02, "#0f1825");
  round(c, 23, 8.5, 17, 2.1, 1.02, ink(aqua, 0.7 * strong));
  c.restore();
}
function plane(c, x, y, k, t, day, alive) {
  c.save();
  c.translate(x, y);
  c.scale(k, k);
  c.translate(1.5 * alive * sin(t * 1.73), -4.6 * alive * sin(1.88 * t + 0.2));
  c.rotate(-0.025 + 0.118 * (1 - alive) + alive * 0.045 * cos(1.88 * t + 0.05));
  c.save();
  c.translate(-5, 40);
  c.scale(1, 0.17);
  glow(c, 0, 0, 57, day ? dark : blue, 0.3);
  c.restore();
  glow(c, 0, 0, 56, blue, 0.14 + 0.21 * alive);
  const dull = ["#c9d8e7", "#839bb3", "#61788e"];
  shape(
    c,
    "M-22 5L-10 30L28-14Z",
    ramp(c, -16, 1, 3, 17, alive > 0.56 ? ["#1d638f", "#3fa3dc", "#9ad6ff"] : dull),
    "#598bb5",
    1
  );
  shape(c, "M-10 30L-8 11L10 16Z", alive > 0.45 ? "#58a2dd" : "#7893a6");
  shape(
    c,
    "M-45 -4Q-48 -6 -43 -7L39 -30Q44 -32 42 -27L24 31Q23 34 19 31L-9 11L28 -20L-22 6Z",
    ramp(c, 12, -25, 18, 32, alive > 0.5 ? ["#f3fdff", "#a6ddff", "#3b8fd4"] : dull),
    day ? "#5790c6" : "#e1f4ff",
    1.05
  );
  shape(c, "M-45 -5L40-29L-22 6Z", ramp(c, -28, -9, 25, -18, ["#d5f3ff", "#ffffff", "#b6defd"]));
  shape(c, "M-8 10L40-28L24 29Z", ramp(c, 5, -13, 32, 28, ["#f3fcff", "#9ad2ff", "#5ca3e3"]));
  shape(c, "M-22 6L39-29L-8 11L-10 28Z", ramp(c, -8, 0, 5, 7, ["#2778ac", "#4698ce", "#c7e4ff"]));
  shape(c, "M-7 10L40-29", null, "#ffffffda", 1.15);
  glint(c, 40, -29, 1, ice, "#fff", alive * (0.5 + 0.5 * sin(2.65 * t)));
  c.restore();
}
function movingDot(c, x, y, tone, alpha, day, sz = 2.2) {
  if (alpha <= 0.001) return;
  glow(c, x, y, sz * 5.8, tone, alpha * 0.77);
  tint(c, x, y, alpha, day ? ink(tone) : "#e9ffff", sz);
}
export function tube(s) {
  begin(s, 174);
  const { c, t, day } = s;
  const k = slide(s, "strength", s.on ? 1 : 0, 4.26);
  const q = slide(s, "pendingStrength", s.pending ? 1 : 0, 7.8);
  const heat = slide(s, "heat", s.hot ? 1 : 0, 7);
  const width = 314,
    left = 105,
    mid = 94;
  const tintUp = day ? "8,153,143" : aqua,
    tintDown = day ? "85,112,219" : iris;
  const opacity = day ? 0.85 : 1;
  stardust(s, mid, 260, day ? ice : blue);
  const radius = (u) => (34 + 9 * cos(u * TAU)) * (0.39 + 0.61 * k + q * 0.065) + sin(u * 7 - t * 1.65) * 1.03;
  const center = (u) => mid + 4.3 * sin(u * 8.3 + t * 0.96) * sin(u * pi) * k;
  const entrance = (x, y, amount) => {
    const r = radius(x);
    glow(c, left + x * width, y, 1.38 * r, ice, 0.11 + 0.1 * amount);
    for (const [offset, l, a] of [
      [-3, 0.7, 0.19],
      [0, 1.87, 0.64],
      [3, 0.75, 0.35],
    ]) {
      ellipse(c, left + x * width + offset, y, 12, r, null, ink(day ? dark : ice, a * (0.49 + 0.51 * k)), l);
    }
  };
  const toMid = 0.17 + 0.86 * k;
  const beamTone = q > 0.2 ? amber : ice;
  // The two halves withdraw when the tunnel is off. Both ends remain legible.
  for (let half = 0; half <= 1; half++) {
    const lo = half ? 1 - toMid * 0.5 : 0,
      hi = half ? 1 : toMid * 0.5;
    for (const sign of [-1, 1]) {
      const hue = sign < 0 ? tintUp : tintDown;
      for (let i = 0; i < 12; i++) {
        const v = i / 11,
          path = new Path2D();
        for (let n = 0; n <= 44; n++) {
          const u = lo + ((hi - lo) * n) / 44,
            x = left + width * u;
          const y = center(u) + sign * (radius(u) * (0.44 + v * 0.56) + 1.3 * sin(7 * u + v * 3 + t * 0.85));
          path.lineTo(x, y);
        }
        const a = (0.04 + 0.16 * v + 0.2 * (i === 11) + 0.05 * sin(3 * t - i)) * (0.37 + 0.63 * k);
        shape(c, path, null, ink(hue, a), i === 11 ? 1.29 : 0.88);
      }
    }
  }
  for (let n = 1; n < 12; n++) {
    const u = n / 12;
    const lit = clamp((toMid * 0.5 - min(u, 1 - u)) * 24);
    if (lit < 0.005) continue;
    const v = 0.17 + 0.08 * sin(10 * u - t * 3.7);
    ellipse(c, left + width * u, center(u), radius(u) * 0.26, radius(u), null, ink(beamTone, lit * v), 0.8);
  }
  entrance(0, mid, k);
  entrance(1, mid, k);
  if (k > 0.002) {
    for (const sign of [-1, 1]) {
      const hue = sign < 0 ? tintUp : tintDown;
      const points = (u) => [left + u * width, center(u) + sign * (10.6 + sin(u * TAU * 1.55 + t * 1.26) * 3.4)];
      for (let j = -3; j <= 3; j++) {
        const path = new Path2D();
        for (let i = 0; i <= 85; i++) {
          const [x, y] = points(i / 85);
          path.lineTo(x, y + j * (1 + 0.53 * cos(0.97 * t + i / 11)));
        }
        shape(c, path, null, ink(hue, (j ? 0.13 : 0.71) * opacity * k), j ? 0.85 : 1.17);
      }
      for (let j = 0; j < 3; j++) {
        const v = (t * 0.24 + j / 3 + (sign < 0 ? 0.14 : 0.062)) % 1;
        const u = sign < 0 ? v : 1 - v,
          [x, y] = points(u);
        const a = sin(v * pi) ** 0.52 * k;
        for (let z = 1; z <= 15; z++) {
          const [dx, dy] = points(u + sign * z * 0.006);
          tint(c, dx, dy, (1 - z / 16) * a * 0.75, ink(hue), 1.49 - z / 13);
        }
        movingDot(c, x, y, hue, a, day, 2.11);
      }
    }
  }
  c.save();
  c.translate(262, mid);
  const event = q > 0.2 ? amber : k > 0.55 ? (day ? "10,132,145" : aqua) : day ? dark : "92,125,145";
  for (let j = 0; j < 3; j++) {
    const d = (t * (q > 0.2 ? 0.77 : 0.42) + j / 3) % 1;
    ellipse(c, 0, 0, 26 + d * 18, 26 + d * 18, null, ink(event, (1 - d) * (0.09 + 0.23 * k + 0.26 * q)), 1.09);
  }
  glow(c, 0, 0, 46, event, 0.26 + 0.14 * heat);
  ellipse(
    c,
    0,
    0,
    25,
    25,
    ramp(c, -15, -25, 6, 30, day ? ["#f9feff", "#e1f4ff"] : ["#153345", "#0a1b2e"]),
    ink(event, 0.95),
    1.4
  );
  for (let n = 0; n < 3; n++) {
    round(c, -12, -11 + 8 * n, 24, 6, 1.96, ink(event, 0.095), ink(event, 0.87), 1.15);
    tint(c, -8, 8 * n - 8, 0.9, ink(event), 1.26);
    tint(c, -4, 8 * n - 8, 0.33 + 0.58 * k, ink(event), 0.96);
  }
  c.restore();
  router(c, 56, mid + 4, t, day, k);
  plane(c, 467 - 8 * (1 - k) + 4 * heat, mid + 17 * (1 - k), 0.99, t, day, k);
}

// The two groups are symbolic, never a count of clients.
function screen(c, x, y, phone, t, day, k) {
  c.save();
  c.translate(x, y);
  const w = phone ? 37 : 68,
    h = phone ? 62 : 42;
  c.save();
  c.translate(0, h / 2 + (phone ? 5 : 15));
  c.scale(1, 0.19);
  glow(c, 0, 0, w * 0.84, day ? dark : ice, 0.23);
  c.restore();
  const metal = ramp(c, -32, -28, 26, 24, silver);
  if (!phone) {
    shape(c, "M-7 17H7L10 32H-10Z", ramp(c, 0, 18, 0, 32, ["#1c2c40", "#8091aa"]));
    round(c, -19, 31, 38, 2.9, 1, metal);
  }
  round(c, -w / 2, -h / 2, w, h, phone ? 7.8 : 4.1, metal, day ? "#41546d" : "#c7def1", 0.86);
  round(c, -w / 2 + 1.35, -h / 2 + 1.4, w - 2.7, h - 2.8, phone ? 6.4 : 2.7, "#172538");
  c.save();
  const area = new Path2D();
  area.roundRect(-w / 2 + 2.9, -h / 2 + 2.85, w - 5.8, h - 6.2, phone ? 5.6 : 1.18);
  c.clip();
  const hue = k > 0.46 ? aqua : ice;
  c.fillStyle = ramp(c, 0, -32, 0, 27, ["#18375b", "#101e32", "#0c111c"]);
  c.fill(area);
  c.save();
  c.scale(1, 0.6);
  glow(c, 0, 0, 31, hue, 0.27);
  c.restore();
  for (let j = -6; j <= 6; j++) {
    const p = new Path2D();
    for (let x = -w / 2; x <= w / 2; x += 1) {
      const q = x / w;
      p.lineTo(x, 6.5 * sin(q * 7 + t + j * 0.11) + 0.96 * j + 2 * sin(q * 15 - t * 0.67 + j * 0.3));
    }
    shape(c, p, null, ink(j < 0 ? blue : hue, 0.7 - 0.068 * abs(j)), 0.91);
  }
  c.restore();
  if (phone) {
    round(c, -7, -h * 0.5 + 3.6, 14, 2.95, 1.6, "#090f1c");
    round(c, -7, h * 0.5 - 6, 14, 1.1, 0.55, "#c8dced");
  }
  c.restore();
}
function chip(c, x, y, day, k, t) {
  c.save();
  c.translate(x, y);
  const edge = day ? "0,144,127" : aqua;
  glow(c, 0, 0, 96, edge, 0.11 + 0.16 * k);
  for (let i = 0; i < 4; i++) {
    c.rotate(pi / 2);
    for (let j = -4; j <= 4; j++) round(c, -2.85 + 7 * j, -44, 5.7, 12, 1.4, ramp(c, 0, -46, 0, -34, silver));
  }
  round(c, -38, -38, 76, 76, 9, ramp(c, -39, -31, 39, 41, ["#203446", "#537889", "#1d3347", "#0d1b28"]), "#95adbf", 1.08);
  round(c, -34, -34, 68, 68, 7, ramp(c, 0, -34, 0, 30, ["#152e3f", "#081622"]), "#0b1923", 1.35);
  round(
    c,
    -29,
    -29,
    58,
    58,
    6,
    ramp(c, -26, -26, 31, 38, ["#154853", "#11343c", "#123346"]),
    ink(edge, 0.57 + 0.31 * k),
    0.94
  );
  tint(c, -23, -23, 0.76, ink(edge), 1.37);
  const hue = k > 0.18 ? "#56ead4" : "#aec1d0";
  c.lineJoin = "miter";
  c.save();
  c.scale(0.286, 0.31);
  c.translate(-86, -28);
  shape(c, "M0 0H48V14L16 42H48V56H0V42L32 14H0Z", "#eefaff");
  shape(c, "M62 0H106V28L76 42H106V56H62V42L92 22V14H62Z", hue);
  shape(c, "M120 0H134V20L157 0H175L144 27L176 56H156L134 36V56H120Z", "#eefaff");
  c.restore();
  c.lineJoin = "round";
  const phase = (t * 0.48) % 1;
  glint(c, -19 + phase * 40, -29, 0.88, aqua, "#cafffc", k * sin(phase * pi) * 0.93);
  c.restore();
}
function world(c, x, y, t, day) {
  const hue = day ? "32,110,166" : ice;
  c.save();
  c.translate(x, y);
  c.rotate(0.22);
  glow(c, 0, 0, 62, ice, 0.23);
  const g = c.createRadialGradient(-11, -14, 1, -8, -6, 44);
  for (const [p, v] of [
    [0, day ? "#fdffff" : "#1d6178"],
    [0.46, day ? "#d9f2ff" : "#14344a"],
    [0.86, day ? "#acd3e8" : "#0c2439"],
    [1, day ? "#c6e2ff" : "#6993b0"],
  ])
    g.addColorStop(p, v);
  ellipse(c, 0, 0, 30, 30, g, ink(hue, 0.92), 1.34);
  c.save();
  c.beginPath();
  c.arc(0, 0, 29.92, 0, TAU);
  c.clip();
  for (let i = 0; i < 7; i++) {
    const f = ((i / 7 + t * 0.043) % 1) * pi;
    c.beginPath();
    c.moveTo(0, -30);
    c.bezierCurveTo(cos(f) * 40, -30, cos(f) * 40, 30, 0, 30);
    c.lineWidth = 1.09;
    c.strokeStyle = ink(hue, 0.69);
    c.stroke();
  }
  for (let i = -2; i <= 2; i++) shape(c, "M-35 " + i * 12 + "Q0 " + i * 5.87 + " 35 " + i * 12, null, ink(hue, 0.65), 1);
  c.restore();
  orbit(c, 0, 0, 48, 15, -0.6, t * 0.98, day ? blue : aqua, 0.96, day);
  c.restore();
}
function channel(c, path, amount, hue, time, speed, direct, day) {
  const base = day ? "88,113,131" : "106,136,161";
  c.save();
  if (direct) c.setLineDash([4, 5]);
  shape(c, path, null, ink(base, 0.14 + amount * 0.21), 1.04);
  if (amount > 0.001) {
    c.setLineDash([]);
    shape(c, path, null, ink(hue, amount * (direct ? 0.14 : 0.085)), 6.1);
    shape(c, path, null, ink(hue, amount * (direct ? 0.5 : 0.76)), direct ? 1.2 : 1.52);
    const f = (time * speed) % 1;
    for (let j = 6; j >= 0; j--) {
      const len = j === 0 ? 2 : 32,
        offset = (1 - f) * 460 + 4 * j;
      c.lineDashOffset = offset;
      c.setLineDash([len, 460 - len]);
      shape(c, path, null, ink(hue, amount * (j === 0 ? 0.95 : (7 - j) * 0.047)), j === 0 ? 5.2 : 1.02 + j * 0.69);
    }
  }
  c.restore();
}
const policyPaths = [];
for (const side of [-1, 1]) {
  const y = 123 + side * 67;
  policyPaths.push({
    y,
    to: new Path2D(
      "M94 " + y + "H139q10 0 20 " + side * -10 + "l32 " + side * -31 + "q10 " + side * -10 + " 20 " + side * -10 + "H240"
    ),
    direct: new Path2D(
      "M94 " +
        y +
        "H116q9 0 17 " +
        side * 8 +
        "l21 " +
        side * 20 +
        "q8 " +
        side * 8 +
        " 16 " +
        side * 8 +
        "H352q10 0 20 " +
        side * -10 +
        "L442 " +
        (123 + side * 20)
    ),
  });
}
const result = new Path2D("M319 123H440");
export function policy(s) {
  begin(s, 246);
  const { c, t, day } = s;
  const top = slide(s, "upper", s.both || !s.exclude ? 1 : 0, 6.4);
  const low = slide(s, "lower", s.both || s.exclude ? 1 : 0, 6.4);
  const through = day ? "0,143,125" : aqua,
    direct = day ? "62,114,175" : ice;
  stardust(s, 125, 255, through);
  for (let i = 0; i < 2; i++) {
    const { y, to, direct: via } = policyPaths[i],
      k = i ? low : top;
    channel(c, to, k, through, t + i * 0.76, 0.4, false, day);
    channel(c, via, 1 - k, direct, t + i * 0.76, 0.36, true, day);
    screen(c, 54, y - 2, i, t, day, k);
    const active = 1 - abs(k - 1),
      tone = k > 0.5 ? through : direct;
    const x = i ? 75 : 89;
    shape(c, "M" + x + " " + y + "H94", null, ink(tone, 0.69), 1.45);
    ellipse(c, 94, y, 5.2, 5.2, day ? "#eaf1f7" : "#0d1927", ink(tone, 0.97), 1.32);
    tint(c, 94, y, 0.91, ink(tone), 2.3);
    glow(c, 94, y, 11, tone, 0.28 + 0.22 * active);
  }
  channel(c, result, 1, through, t, 0.55, false, day);
  world(c, 473, 123, t, day);
  chip(c, 280, 123, day, 1, t);
}

function crest(c, x, y, u, day, selected, k, kind, pulse, t) {
  const hue = kind === "wg" ? (day ? "0,131,121" : aqua) : day ? "83,88,189" : iris;
  c.save();
  c.translate(x, y);
  glow(c, 0, 0, 51, hue, 0.045 + 0.21 * selected + 0.15 * k);
  const a = day ? "#f5fafd" : "#101d29";
  const color = selected > 0.32 ? ink(hue, 0.94) : day ? "#7890a6" : "#839bb2";
  ellipse(c, 0, 0, 24, 24, a, ink(day ? dark : ice, 0.31), 1.23);
  if (selected > 0.001) {
    c.save();
    c.rotate(t * 0.84);
    c.beginPath();
    c.lineWidth = 1.63;
    c.strokeStyle = ink(hue, 0.45 + 0.33 * Math.sin(t * 2.14));
    c.arc(0, 0, 25.1, 0, TAU * selected * 0.82);
    c.stroke();
    c.restore();
  }
  if (kind === "wg") {
    shape(c, "M0-13 11-9V-2Q11 9 0 14Q-11 9-11-2V-9Z", ink(hue, 0.09 + 0.2 * selected), color, 1.85);
    shape(c, "M-5-1l3 4L5-5", null, color, 1.9);
  } else {
    for (const a of [-7, 0, 7]) {
      c.save();
      c.translate(0, a + (a ? sin(t * 2) * selected * a * 0.088 : 0));
      const d = a === -7 ? "M-12 0L0-6L12 0L0 6Z" : "M-12 0L0 6L12 0";
      shape(c, d, a === -7 ? ink(hue, 0.16) : null, color, 1.85);
      c.restore();
    }
  }
  if (pulse > 0) {
    const v = (t * 0.96) % 1;
    ellipse(c, 0, 0, 26 + v * 17, 26 + v * 17, null, ink(hue, pulse * (1 - v)), 1.4);
  }
  c.restore();
}
const pCloud = new Path2D("M-33 20C-53 19-56-10-32-11C-24-42 19-44 27-14C51-17 57 18 35 20Z");
function cloud(c, x, y, t, day, k, busy, bad) {
  c.save();
  c.translate(x, y + 2.75 * sin(t * 1.17));
  const warm = bad ? "247,108,94" : amber;
  const top = day ? "#fff9d7" : "#fff4ba";
  const shine = 0.46 + 0.34 * k + 0.17 * sin(t * 2.29) * busy;
  glow(c, 0, 0, 103, warm, shine * 0.48);
  c.save();
  c.translate(0, 6.1);
  shape(c, pCloud, ramp(c, -19, -27, 10, 24, ["#e99234", "#83412d", "#562b1e"]), day ? "#c2642f" : "#d38854", 0.87);
  c.restore();
  const fill = ramp(
    c,
    -6,
    -36,
    6,
    23,
    bad ? ["#ffc7ae", "#e57755", "#994844"] : ["#fff6b5", "#ffbf54", "#f99230", "#db5f27"]
  );
  shape(c, pCloud, fill, day ? "#e79d40" : "#ffd991", 1.21);
  c.save();
  c.clip(pCloud);
  const segment = c.createRadialGradient(-10, -18, 0, -8, -7, 31);
  segment.addColorStop(0, "#fff3c293");
  segment.addColorStop(0.53, "#ffe2991c");
  segment.addColorStop(0.97, "#99371924");
  segment.addColorStop(1, "#a3462000");
  ellipse(c, -7, -8, 31, 31, segment);
  shape(c, "M-55 14Q-28 1-19 6Q4 20 22 6Q43-6 60 7V27H-55Z", "#ffed911b");
  shape(c, "M-54 12Q-13 8-5 10Q34 17 50 2", null, "#ffebae70", 1.54);
  const x0 = ((t * 0.164) % 1) * 248 - 120;
  shape(c, "M" + x0 + " -45l18 0l-31 80h-28Z", "#fff0c52a");
  c.restore();
  shape(c, "M-30 -11C-23-40 16-43 25-14", null, top, 1.4);
  shape(c, "M-10 3h17l-4 6M9-4H-7l4-6", null, "#692d18", 2.8);
  shape(c, "M-10 2h17l-4 6M9-5H-7l4-6", null, "#fff9e3", 2.8);
  glint(c, -23, -26, 1.06, warm, top, 0.25 + 0.69 * abs(sin(t * 0.84)));
  c.restore();
}
// A single continuous path folds behind the cloud and then crosses its front.
// Keep angular progress independent of the wall clock so an interrupted switch
// can change direction without dropping a frame or moving the leading edge.
function threadState(s) {
  const enabled = s.enabled && !s.failed;
  const target = enabled ? (s.ready ? 1 : s.wait ? 0.32 : 0) : 0;
  if (s.thread === undefined || s.still) {
    s.thread = s.still ? target : 0;
    s.radiance = s.still ? Number(target > 0) : 0;
    s.turn = 0;
    s.track = 0;
    s.sweep = 0;
  }
  if (!s.radiance && target > 0) s.fromRight = s.current === "h2" || (!s.current && s.chosen === "h2");
  if (target > 0) {
    s.radiance = min(1, s.radiance + s.dt * 3.25);
    if (s.thread < target) s.thread = min(target, s.thread + s.dt * (target < 1 ? 0.35 : 0.58));
  } else {
    s.radiance = max(0, s.radiance - s.dt * 0.88);
    if (!s.radiance) s.thread = 0;
  }
  const phase =
    target > 0 ? (s.thread === 1 && s.radiance === 1 ? "connected" : "drawing") : s.radiance ? "fading" : "idle";
  if (s.el.dataset.orbit !== phase) s.el.dataset.orbit = phase;
  return ease(s.radiance);
}
function ribbons(s, front, hueL, hueR, masque, live, power) {
  if (!power || !s.thread) return;
  const { c, day, t, thread, fromRight } = s;
  const pos = front ? 1 : 0,
    dir = fromRight ? -1 : 1;
  const fade = power;
  const warm = day ? "208,106,23" : amber;
  const cool = day ? [0, 131, 121] : [40, 222, 202],
    violet = day ? [85, 96, 191] : [157, 131, 255];
  const color =
    masque < 0.005 ? hueL : masque > 0.995 ? hueR : cool.map((k, j) => Math.round(k + (violet[j] - k) * masque)).join(",");
  for (let i = 0; i <= 13; i++) {
    const v = i / 13,
      shift = v - 0.5,
      bright = i % 3 === 0,
      ton = i < 5 ? warm : color;
    // A slight stagger lets the two bundles close the orbit strand by strand.
    const progress = clamp((thread - v * 0.124) / 0.876);
    const length = progress - 0.057 * sin(TAU * progress);
    const depth = clamp(length * 2 - pos);
    if (!depth) continue;
    const coords = (u) => {
      const a = (fromRight ? TAU : pi) + pi * (pos + u) * dir;
      const x = (131 + 13 * shift) * cos(a);
      const y = sin(a) * 41 + sin(a * 3 + t * 0.72 + v * 2) * 4.9 + shift * 12 + 4;
      return [x, y - x * 0.195];
    };
    const path = new Path2D();
    path.moveTo(...coords(0));
    for (let j = 1; j < depth * 76; j++) path.lineTo(...coords(j / 76));
    const head = coords(depth);
    path.lineTo(...head);
    const visibility = power * (0.56 + 0.44 * ease(s.radiance * 1.46 - v * 0.46));
    const alpha = (0.135 + 0.093 * live + 0.29 * Number(bright)) * (0.84 + 0.16 * sin(t + i));
    shape(c, path, null, ink(ton, visibility * alpha), bright ? 1.35 : 0.86);
    if (depth < 1 && bright) {
      const light = ease(progress * 30) * ease((1 - progress) * 13) * fade;
      const p = new Path2D();
      const start = max(0, depth - 0.105);
      for (let j = 0; j <= 9; j++) p.lineTo(...coords(start + ((depth - start) * j) / 9));
      shape(c, p, null, ink(ton, light * 0.58), 1.74);
      movingDot(c, ...head, ton, light * (i === 0 || i === 12 ? 1 : 0.62), day, i === 0 || i === 12 ? 2.3 : 1.54);
    }
    if ((i === 2 || i === 11) && progress > 0.86) {
      const f = (s.track + i * 0.195) % 1,
        u = f * 2 - pos;
      if (u >= 0 && u < depth)
        movingDot(
          c,
          ...coords(u),
          ton,
          visibility * ease((progress - 0.86) * 7.15) * ease((depth - u) * 14) * ease(u * 14),
          day,
          2
        );
    }
  }
}
export function warp(s) {
  begin(s, 244);
  const { c, t, day } = s;
  const power = threadState(s);
  const live = slide(s, "level", s.ready && s.enabled ? 1 : 0, 3.42);
  const wait = slide(s, "progress", s.wait ? 1 : 0, 5.9);
  const wg = slide(s, "wg", s.current === "wg" || (!s.ready && s.chosen === "wg") ? 1 : 0, 6.3);
  const masque = slide(s, "ms", s.current === "h2" || (!s.ready && s.chosen === "h2") ? 1 : 0, 6.3);
  const auto = s.chosen === "auto";
  const activity = live + 0.7 * wait;
  const left = live * wg,
    right = live * masque;
  if (!s.still) {
    s.turn += s.dt * (0.013 + 0.019 * activity);
    s.track += s.dt * (0.107 + 0.128 * live + 0.1 * wait);
    s.sweep += s.dt * (0.21 + 0.35 * wait + 0.14 * live);
  }
  const hueL = day ? "0,131,121" : aqua,
    hueR = day ? "85,96,191" : iris;
  const mid = 117,
    center = 260,
    tilt = (masque - wg) * 0.125 + 0.041 * sin(t * 0.52);
  const hue = s.failed ? "237,98,108" : wait > 0.2 ? amber : masque > 0.5 ? hueR : wg > 0.5 ? hueL : ice;
  stardust(s, mid, 240, day ? ice : blue);
  for (const side of [-1, 1]) {
    const a = side < 0 ? left : right,
      color = side < 0 ? hueL : hueR;
    const p = new Path2D(
      "M" +
        (center + side * 176) +
        " 121 C" +
        (center + side * 128) +
        " 117 " +
        (center + side * 146) +
        " 64 " +
        (center + side * 81) +
        " 88"
    );
    channel(c, p, a, color, t, 0.57, false, day);
  }
  c.save();
  c.translate(center, mid);
  c.rotate(tilt);
  // Two layers of the globe surround the hollow transit ring.
  const pole = ink([96 - 61 * live, 65 + 9 * live, 49 + 47 * live].map(Math.round).join(","));
  const g = c.createRadialGradient(-17, -28, 1, 0, 0, 98);
  for (const [at, paint] of [
    [0, day ? "#fff8db" : pole],
    [0.63, day ? "#cee9f688" : "#162644ab"],
    [0.95, day ? "#b4e2ff33" : "#24487157"],
    [1, day ? "#a8cddd00" : "#9fd4ff00"],
  ])
    g.addColorStop(at, paint);
  ellipse(c, 0, 0, 95, 95, g, ink(day ? dark : ice, 0.24 + live * 0.27), 1);
  for (let j = -3; j <= 3; j++) {
    const y = j * 23,
      x = sqrt(94 * 94 - y * y);
    const d = "M" + -x + " " + y + "Q0 " + (y + 19 * (1 - abs(j * 0.184))) + " " + x + " " + y;
    shape(c, d, null, ink(day ? dark : ice, 0.11), 0.86);
  }
  for (let i = 0; i < 8; i++) {
    const k = cos(((i / 8 + s.turn) % 1) * pi);
    const p = new Path2D();
    p.moveTo(0, -94);
    p.bezierCurveTo(125 * k, -94, 125 * k, 94, 0, 94);
    shape(c, p, null, ink(day ? dark : ice, 0.15), 0.86);
  }
  c.save();
  c.globalAlpha *= power;
  for (let i = 0; i < 75; i++) {
    const a = (i * TAU) / 75 + 0.056 * t;
    const r = 103 + (i % 5 === 0 ? 5 : 1);
    c.beginPath();
    c.moveTo(cos(a) * 100.5, sin(a) * 100.5);
    c.lineTo(cos(a) * r, sin(a) * r);
    c.strokeStyle = ink(day ? dark : ice, i % 5 === 0 ? 0.65 : 0.31);
    c.lineWidth = 1;
    c.stroke();
  }
  for (let i = 0; i < 3; i++) {
    const u = i % 2 === 0 ? 1 : -1;
    c.save();
    c.rotate((i * 2 + s.sweep) * u);
    c.lineWidth = i === 1 ? 1.6 : 1;
    c.strokeStyle = ink(i === 1 ? amber : hue, (day ? 0.43 : 0.61) + 0.28 * live);
    c.beginPath();
    c.arc(0, 0, 96 + i, 0, 1.23 * ease(s.thread * 1.75));
    c.stroke();
    glow(c, 96, 0, 7, i === 1 ? amber : hue, 0.8);
    c.restore();
  }
  c.restore();
  ribbons(s, false, hueL, hueR, masque, live, power);
  cloud(c, 0, 0, t, day, live, wait, s.failed);
  ribbons(s, true, hueL, hueR, masque, live, power);
  c.restore();
  crest(c, 55, 120, -1, day, wg, left, "wg", auto ? wait : wg * wait, t);
  crest(c, 465, 120, 1, day, masque, right, "h2", auto ? wait : masque * wait, t);
}
