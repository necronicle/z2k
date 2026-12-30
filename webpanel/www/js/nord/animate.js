const g = window.gsap;
const root = document.documentElement;
export const quiet = () => !g || root.hasAttribute("data-still") || document.hidden;
const pending = new Set(),
  latest = new WeakMap();
export function sequence(target, channel = "icon") {
  if (!target || quiet()) return;
  const last = latest.get(target) || {};
  if (last[channel]) last[channel].progress(1).kill();
  const tidy = () => {
    pending.delete(t);
    if (last[channel] === t) delete last[channel];
  };
  const t = g.timeline({
    defaults: { duration: 0.24, ease: "power2.out", overwrite: "auto" },
    onComplete: tidy,
    onInterrupt: tidy,
  });
  pending.add(t);
  last[channel] = t;
  latest.set(target, last);
  return t;
}
export function stopAll() {
  for (const t of [...pending]) {
    t.progress(1);
    t.kill();
  }
  pending.clear();
}
export function lift(nodes, axes = { y: 6 }, stagger = 0.022, duration = 0.28, alpha = 0.62) {
  if (quiet()) return;
  const arr = [...(nodes instanceof Element ? [nodes] : nodes)].filter((v) => v && v.isConnected).slice(0, 13);
  if (!arr.length) return;
  const vars = { ...axes, opacity: alpha };
  const clear = { opacity: 1, duration, stagger, ease: "power3.out", clearProps: "opacity,transform" };
  if ("x" in axes) clear.x = 0;
  if ("y" in axes) clear.y = 0;
  if ("scale" in axes) clear.scale = 1;
  const t = sequence(arr[0], "lift");
  t.fromTo(arr, vars, clear);
  return t;
}
function trace(el, t, at = 0, d = 0.37) {
  if (!el) return;
  const len = el.getTotalLength?.() || 45;
  t.fromTo(
    el,
    { strokeDasharray: len, strokeDashoffset: len * 0.87 },
    { strokeDashoffset: 0, duration: d, ease: "power2.inOut", clearProps: "strokeDasharray,strokeDashoffset" },
    at
  );
}
export function playIcon(node, press = false, reverse = false) {
  if (!node || quiet()) return;
  const i = node.matches("i[data-icon]") ? node : node.querySelector("i[data-icon]");
  if (!i || !i.isConnected || i.closest(".knob") || !i.querySelector("svg") || !i.getClientRects().length) return;
  const time = performance.now(),
    name = i.dataset.icon;
  if (!press && time - (+i.dataset.beat || -500) < 390) return;
  i.dataset.beat = Math.round(time);
  const svg = i.firstElementChild,
    a = [...svg.querySelectorAll("path")];
  const t = sequence(i);
  const part = (el, params, at = 0, span = 0.135, settle = 0.265) => {
    if (!el) return;
    const base = { x: 0, y: 0, scale: 1, rotation: 0 };
    const home = Object.fromEntries(Object.keys(params).map((k) => [k, base[k] ?? 1]));
    if (el !== svg && (params.rotation || params.scale)) g.set(el, { transformOrigin: "50% 50%" });
    t.to(el, { ...params, duration: span, ease: "power2.out" }, at).to(
      el,
      { ...home, duration: settle, ease: "back.out(1.65)", clearProps: "transform,transformOrigin" },
      at + span
    );
  };
  switch (name) {
    case "grid":
      [0, 1, 3, 2].forEach((d, k) => part(a[d], { scale: 0.68 }, 0.044 * k));
      break;
    case "sliders":
      part(a[1], { x: 5 });
      part(a[2], { x: -5 }, 0.045);
      break;
    case "layers":
      part(a[0], { y: -2.7 });
      part(a[1], { y: -1 }, 0.035);
      part(a[2], { y: 1.8 }, 0.055);
      break;
    case "cloud":
      part(a[0], { y: -1.6 });
      part(a[1], { x: 2.5 }, 0.045);
      break;
    case "shield":
    case "check":
      part(a[0], { scale: 1.08 });
      trace(a[1], t, 0.055);
      break;
    case "domains":
      part(a[2], { rotation: 90, scale: 1.18 });
      break;
    case "heart":
      t.to(svg, { scale: 1.2, duration: 0.115 })
        .to(svg, { scale: 0.94, duration: 0.103 })
        .to(svg, { scale: 1.12, duration: 0.105 })
        .to(svg, { scale: 1, duration: 0.23, clearProps: "transform" });
      break;
    case "pulse":
    case "done":
    case "list":
    case "checkList":
    case "terminal":
    case "record":
      a.forEach((p, k) => trace(p, t, k * 0.045));
      break;
    case "auto":
    case "restart":
    case "refresh":
    case "sun":
      t.fromTo(
        svg,
        { rotation: 0 },
        {
          rotation: (name === "sun" ? 90 : press || name === "restart" ? 360 : 180) * (name === "restart" ? -1 : 1),
          duration: name === "sun" ? 0.4 : 0.48,
          ease: "power2.inOut",
          clearProps: "transform",
        }
      );
      break;
    case "radar":
      part(a[2], { rotation: 35 }, 0, 0.2, 0.34);
      trace(a[0], t, 0, 0.38);
      break;
    case "history":
    case "clock":
      part(a[1], { rotation: 50 });
      break;
    case "test":
      part(svg, { rotation: 13 });
      part(a[2], { y: -3.8 }, 0.08);
      break;
    case "code":
      part(a[0], { x: -1.9 });
      part(a[1], { rotation: 10 }, 0.03);
      part(a[2], { x: 1.9 }, 0.03);
      break;
    case "play":
    case "arrow":
    case "chevron":
      part(svg, { x: 2.5 });
      break;
    case "yt":
    case "video":
    case "copy":
      part(a[1], { x: 2.1 });
      break;
    case "more":
    case "broadcast":
      a.forEach((p, k) => part(p, { y: -3.7 }, k * 0.048));
      break;
    case "lock":
    case "unlock":
      part(a[1], { y: name === "lock" ? -2.5 : 1.9, x: name === "lock" ? 0.3 : 0 });
      part(a[0], { y: 0.7 }, 0.035);
      break;
    case "edit":
      part(a[1], { x: 2, y: -2 });
      break;
    case "trash":
      part(a[1], { rotation: 12, y: -2.6, x: 1.1 });
      part(a[0], { rotation: -4 }, 0.05);
      break;
    case "upload":
    case "download":
      part(a[1], { y: name === "upload" ? -3 : 3 });
      break;
    case "server":
      part(a[1], { scale: 1.36 });
      trace(a[2], t, 0.04);
      break;
    case "lens":
      part(a[1], { scale: 0.7 }, 0.03);
      part(a[0], { scale: 1.1 });
      break;
    case "link":
      part(a[0], { x: 1.7 });
      part(a[1], { x: -1.7 });
      break;
    case "media":
      part(a[2], { x: 2.1 });
      part(a[1], { y: -1.6 });
      break;
    case "pad":
      part(svg, { rotation: -12 });
      part(a[2], { scale: 0.65 }, 0.027);
      break;
    case "plane":
      part(svg, { x: 2.65, y: -2.65, rotation: 5 });
      break;
    case "globe":
      part(a[2], { scaleX: 0.24 }, 0, 0.19, 0.29);
      part(svg, { rotation: 9 }, 0, 0.17);
      break;
    case "stop":
      part(svg, { scale: 0.8 });
      break;
    case "search":
      part(svg, { scale: 1.12, rotation: -15 });
      break;
    case "plus":
    case "x":
      part(svg, { rotation: 38 });
      break;
    case "down":
      part(svg, { y: 1.9 });
      break;
    case "mic":
      part(svg, { rotation: 12 });
      trace(a[0], t, 0, 0.28);
      break;
    case "quic":
    case "flash":
      part(svg, { x: -1.5, y: 2.1, scale: 1.16 });
      break;
    case "screen":
    case "screens":
    case "router":
      part(svg, { y: -1.6, scale: 1.06 });
      break;
    case "back":
      part(svg, { x: -2.5 });
      break;
    case "key":
    case "moon":
      part(svg, { rotation: -18, scale: 1.11 });
      break;
    default:
      part(svg, { y: reverse ? 1.6 : -1.6, scale: 1.1 });
  }
}
