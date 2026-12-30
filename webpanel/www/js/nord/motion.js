import { bindFolds, roll, rollable } from "./fold.js";
import { dress, reLabel } from "./details.js";
import { sequence, quiet, stopAll, lift, playIcon } from "./animate.js";
import { dirtyMarker, placeMarkers } from "./markers.js";
const $ = (s, n = document) => n.querySelector(s),
  list = (s, n = document) => [...n.querySelectorAll(s)];
const root = document.documentElement,
  app = $("#app");
const tappable =
  "button:not(:disabled),.strat-tab,.pool-keys button,.line-nav a,.dock a,.other-pages a,.signal-row,.profile,.toggle-row,.pick-mode,.media-options label,.site-links a,.overview-head a,summary,.brand";
let visitID = 0,
  enterUntil = 0,
  prevFocus = null;
const seen = new WeakSet();
let inSight = null,
  searchRAF = 0,
  sortRows = null,
  revealFrame = 0;
const timers = new WeakMap();
const now = () => performance.now();
const showOnce = (n, cl, ms = 630) => {
  if (!n || quiet()) return;
  const old = timers.get(n);
  if (old) clearTimeout(old);
  n.classList.add(cl);
  timers.set(
    n,
    setTimeout(() => {
      n.classList.remove(cl);
      timers.delete(n);
    }, ms)
  );
};
function flare(row) {
  if (!row || quiet() || !row.isConnected) return;
  showOnce(row, "just-did", 690);
  const spot = $(".mode-symbol", row);
  if (spot) playIcon(spot, true);
}
function press(node, ev) {
  if (!node || quiet()) return;
  if (node.matches(".toggle-row")) return;
  const glyph = $("i[data-icon]", node);
  if (glyph) playIcon(glyph, true);
  if (
    !node.matches(
      ".btn,.pool-keys button,.seg-btn,.jump-link,.strat-tab,.theme-toggle button,.log-dismiss,.job-pop .log-open,.sort-trigger,.pick-mode,.media-options label"
    )
  )
    return;
  const rect = node.getBoundingClientRect(),
    x = ev.clientX ? ev.clientX - rect.left : rect.width * 0.5,
    y = ev.clientY ? ev.clientY - rect.top : rect.height * 0.5;
  node.style.setProperty("--tap-x", Math.round(x) + "px");
  node.style.setProperty("--tap-y", Math.round(y) + "px");
  showOnce(node, "wet", 425);
}
function pointer(e) {
  if (quiet() || e.pointerType === "touch" || e.buttons > 0) return;
  const node = e.target.closest(tappable);
  if (!node || node.contains(e.relatedTarget)) return;
  playIcon(node);
  if (node.matches(".signal-row,.profile,.overview-head a")) {
    playIcon(node.querySelector("i[data-icon=chevron],i[data-icon=arrow]"));
  }
}
function choose(e) {
  const t = e.target;
  if (quiet() || !t.closest("#app")) return;
  const row = t.closest(".toggle-row");
  if (row && t.matches("input[type=checkbox],select")) flare(row);
  if (t.matches("select")) {
    showOnce(t, "choice-set", 520);
    const cell = t.closest("tr");
    if (cell) remember(cell);
  }
  if (t.matches("input[type=radio],.wl-row input[type=checkbox]")) {
    const area = t.closest("label");
    if (area) {
      playIcon(area, true);
      showOnce(area, "choice-pulse");
    }
    if (t.matches("input[type=radio]"))
      requestAnimationFrame(() => {
        const hint = t.closest("#media-form") ? $("#media-hint") : $("#pick-result");
        if (hint && hint.textContent) lift(hint, { y: 4 }, 0, 0.2, 0.75);
      });
  }
}
function adjustDiscovery(n) {
  if (quiet()) return;
  if (n.open && n.id === "pages") {
    lift(list(".other-pages a", n), { x: -7 }, 0.017, 0.29, 0.55);
    playIcon($(".other-pages .active", n), true);
  }
  if (n.open && n.id === "log-view") playIcon($(".job-symbol", n), true);
}
function fitting(nodes, limit = 8) {
  const arr = [];
  for (const e of nodes) {
    const bounds = e.getBoundingClientRect();
    if (bounds.top > innerHeight + 70 && arr.length) break;
    if (bounds.bottom > 0 && bounds.top < innerHeight + 75 && bounds.height > 0) arr.push(e);
    if (arr.length === limit) break;
  }
  return arr;
}
function search(t) {
  if (quiet() || t.type !== "search") return;
  const mark = t.parentElement.querySelector("i[data-icon]");
  if (mark) playIcon(mark);
  if (searchRAF) cancelAnimationFrame(searchRAF);
  searchRAF = requestAnimationFrame(() => {
    searchRAF = 0;
    if (!t.isConnected || quiet()) return;
    const targets = {
      "thanks-find": [".credits-card:not([hidden])", ".thanks-total"],
      "toggles-search": [".group-block:not([data-filtered]) .toggle-row:not([hidden])", ".jump-link.current"],
      "wl-search": [".wl-list li", "#wl-count"],
      "state-search": [".state-table tbody tr", "#state-search-count"],
      "warp-games-search": [".warp-games .toggle-row", "#warp-games-summary"],
      "ah-search": ["#ah-list li", null],
    }[t.id];
    if (!targets) return;
    const [selector, num] = targets;
    const arr = fitting(list(selector), 5);
    if (arr.length) lift(arr, { y: 4 }, 0.012, 0.215, 0.77);
    const count = num && $(num);
    if (count && !count.matches("button")) lift(count, { y: -2 }, 0, 0.205, 0.75);
  });
}
function remember(row) {
  const e = $("button[data-frozen],select[data-host]", row);
  if (!e) return;
  const value = e.dataset.host || $(".sg-name", row)?.textContent;
  if (!value) return;
  prevFocus = { host: value, key: e.dataset.key, at: now(), frozen: $("[data-frozen]", row)?.dataset.frozen };
}
function movementSnapshot() {
  const links = list(".state-table tbody tr:not(.sg-member)");
  sortRows = new Map();
  for (const e of fitting(links, 16)) {
    const k = stateKey(e);
    if (k) sortRows.set(k, e.getBoundingClientRect().top);
  }
}
function stateKey(row) {
  const field = $(".state-strat-sel", row);
  return field ? field.dataset.key + "|" + field.dataset.host : $(".sg-name", row)?.textContent;
}
function changeTable() {
  if (quiet()) return;
  const all = list(".state-table tbody tr");
  if (sortRows) {
    const moves = fitting(all, 16).map((n) => [n, sortRows.get(stateKey(n)), n.getBoundingClientRect().top]);
    sortRows = null;
    for (const [n, from, to] of moves) {
      if (from != null && Math.abs(to - from) > 1 && Math.abs(to - from) < innerHeight * 0.43)
        lift(n, { y: from - to }, 0, 0.36, 0.7);
      else if (from === undefined) lift(n, { y: 6 }, 0, 0.24, 0.65);
    }
  }
  if (prevFocus && now() - prevFocus.at < 2100) {
    const mem = prevFocus;
    const match = all.find((r) => {
      const e = $("button[data-frozen],select[data-host]", r);
      return (
        e && ((e.dataset.host === mem.host && e.dataset.key === mem.key) || $(".sg-name", r)?.textContent === mem.host)
      );
    });
    if (match) {
      const lock = $("[data-frozen]", match);
      const item = lock?.dataset.frozen !== mem.frozen ? lock : $("select", match) || lock;
      showOnce(match, "row-shine", 810);
      if (item && item === lock) playIcon(lock, true);
      prevFocus = null;
    }
  }
}
function constellation(n) {
  if (quiet() || !n.isConnected) return;
  const dots = list(".signature circle", n),
    north = $(".signature .north", n),
    thread = $(".signature .thread", n);
  if (!north || !thread) return;
  const t = sequence(n, "stars");
  t.fromTo(
    thread,
    { strokeDasharray: 1, strokeDashoffset: 1 },
    { strokeDashoffset: 0, duration: 0.62, ease: "power2.inOut", clearProps: "strokeDasharray,strokeDashoffset" },
    0
  )
    .fromTo(dots, { opacity: 0.12 }, { opacity: 1, stagger: 0.075, duration: 0.27, clearProps: "opacity" }, 0.04)
    .fromTo(
      north,
      { rotation: -40, scale: 0.45, transformOrigin: "50% 50%" },
      { rotation: 0, scale: 1, duration: 0.57, ease: "back.out(2.4)", clearProps: "transform,transformOrigin" },
      0.17
    );
}
function creditsMotion() {
  if (!("IntersectionObserver" in window)) return;
  inSight = new IntersectionObserver(
    (entries) => {
      let d = 0;
      for (const { target: n, isIntersecting: on } of entries) {
        if (!on || !n.isConnected) continue;
        inSight.unobserve(n);
        if (quiet()) continue;
        if (d < 7) {
          const t = lift(n, { y: 11 }, 0, 0.44, 0.7);
          if (t) t.delay(d * 0.037);
          constellation(n);
          d++;
        }
      }
    },
    { threshold: 0.045 }
  );
  list(".credits-card").forEach((n) => inSight.observe(n));
}

function decorateMutations(updates) {
  const inserted = new Set(),
    text = new Set(),
    labels = new Set(),
    filled = new Set(),
    glyphs = new Set();
  let table = false,
    segments = false;
  for (const m of updates) {
    const e = m.target;
    if (m.type === "attributes") {
      if (e === root && m.attributeName === "data-still") {
        if (quiet()) stopAll();
        continue;
      }
      if (e.namespaceURI !== "http://www.w3.org/1999/xhtml") continue;
      if (e.matches(".jump-link,.seg-btn,[data-theme-btn]")) dirtyMarker(e);
      if (m.attributeName === "hidden" && e.isConnected && e.hidden === (m.oldValue === null)) {
        if (now() > enterUntil && e.matches(rollable)) roll(e);
        else if (!e.hidden && e.matches("#warp-transport,#warp-plus,.policy-status")) filled.add(e);
      }
      if (m.attributeName === "data-stage" && e.matches(".job-pop,#log-view") && e.dataset.stage !== "running")
        glyphs.add(e);
      if (
        e.matches(".switch") &&
        m.attributeName === "class" &&
        m.oldValue?.includes("loading") &&
        !e.classList.contains("loading")
      )
        flare(e.closest(".toggle-row"));
      continue;
    }
    if (e.localName === "button") text.add(e);
    else if (e.id === "state-body") table = true;
    if (
      e.id &&
      [
        "service-label",
        "warp-transport-hint",
        "warp-pending",
        "media-status",
        "media-hint",
        "discord-voice-status",
        "tg-state-badge",
        "tcp16-state",
        "policy-status",
        "probe-result",
        "pick-result",
        "dns-result",
        "media-groups",
        "warp-status-grid",
        "panel-session-ttl-note",
        "warp-plus-state",
        "au-hour-note",
        "job-log",
        "state-search-count",
      ].includes(e.id)
    )
      labels.add(e);
    for (const node of m.addedNodes)
      if (node.nodeType === 1 && node.isConnected) {
        if (node.namespaceURI !== "http://www.w3.org/1999/xhtml") continue;
        inserted.add(node);
        if (node.matches(".view-head,.workbench")) segments = true;
      }
  }
  for (const n of inserted) {
    if (inserted.has(n.parentElement)) continue;
    dress(n);
    if (n.matches(".job-pop,.modal-backdrop,.toast-item,.sheet") && !seen.has(n)) {
      seen.add(n);
      if (n.matches(".modal-backdrop")) lift($(".modal", n) || n, { scale: 0.982, y: 10 }, 0, 0.27, 0.6);
      if (n.matches(".job-pop")) lift(n, { y: 18, scale: 0.97 }, 0, 0.355, 0.38);
    }
    if (n.id === "library-body") continue;
    if (n.matches("ol[data-index]") && !n.previousElementSibling?.previousElementSibling?.previousElementSibling) {
      const items = list(":scope>li", n).slice(0, 10);
      lift(items, { y: 6 }, 0.018, 0.28, 0.55);
    }
  }
  if (segments) placeMarkers();
  for (const n of text) reLabel(n);
  if (quiet()) return;
  for (const n of glyphs) playIcon($(".job-symbol", n), true);
  if (filled.size && now() > enterUntil) lift(fitting(filled), { y: -6 }, 0.02, 0.28, 0.52);
  for (const n of labels) {
    if (!n.isConnected || now() < enterUntil || n.hidden || !n.textContent.trim()) continue;
    if (n.id === "service-label") {
      lift(n, { y: 6 }, 0, 0.39, 0.27);
      continue;
    }
    if (n.id === "job-log") continue;
    if (n.id === "media-groups") {
      lift(fitting(list(".media-row", n)), { y: 5 }, 0.023, 0.25, 0.72);
      continue;
    }
    lift(n, { y: 4 }, 0, 0.235, 0.63);
  }
  if (table && (prevFocus || sortRows)) {
    if (revealFrame) cancelAnimationFrame(revealFrame);
    revealFrame = requestAnimationFrame(changeTable);
  }
}
export function runMotion() {
  bindFolds();
  dress(document.body);
  new MutationObserver(decorateMutations).observe(root, {
    subtree: true,
    childList: true,
    attributes: true,
    attributeOldValue: true,
    attributeFilter: ["aria-pressed", "aria-checked", "hidden", "class", "data-stage", "data-still"],
  });
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) stopAll();
  });
  document.addEventListener("pointerover", pointer, { passive: true });
  document.addEventListener(
    "pointerover",
    (e) => {
      const card = e.target.closest(".credits-card");
      if (!card || e.pointerType === "touch" || card.contains(e.relatedTarget)) return;
      constellation(card);
    },
    { passive: true }
  );
  document.addEventListener(
    "pointerdown",
    (e) => {
      if (e.button !== 0 || quiet()) return;
      const t = e.target;
      const node = t.closest(tappable);
      if (node) press(node, e);
      const card = t.closest(".credits-card");
      if (card) constellation(card);
    },
    { passive: true }
  );
  document.addEventListener(
    "click",
    (e) => {
      if (quiet()) return;
      const t = e.target;
      if (e.detail === 0) press(t.closest(tappable), e);
      if (t.closest(".state-freeze,.sg-freeze")) remember(t.closest("tr"));
      if (t.closest("th.sortable,.sheet [data-sort]")) movementSnapshot();
    },
    true
  );
  document.addEventListener("focusin", (e) => {
    if (quiet()) return;
    const t = e.target;
    if (t.matches("input[type=search]")) playIcon($("i[data-icon]", t.parentNode));
    else if (t.matches(":focus-visible")) playIcon(t.closest(tappable));
  });
  document.addEventListener("change", choose, true);
  document.addEventListener("input", (e) => search(e.target));
  document.addEventListener("toggle", (e) => adjustDiscovery(e.target), true);
}
export function visit(route) {
  const stamp = ++visitID;
  sortRows = null;
  prevFocus = null;
  inSight?.disconnect();
  inSight = null;
  enterUntil = now() + 460;
  dress(app);
  placeMarkers();
  if (route === "credits") creditsMotion();
  if (quiet()) return;
  const sub = root.classList.contains("sub-transition");
  const initial = stamp === 1;
  const drive = () => {
    if (stamp !== visitID || quiet()) return;
    const btn = $(innerWidth > 920 ? "#nav .active" : ".dock .active");
    if (!sub) playIcon(btn, true);
    else playIcon($(".strat-tab.active"), true);
    if (route === "dashboard") {
      if (initial) lift(list(".service .app-installed,.service .page-title,.service .btn-row"), { y: 9 }, 0.06, 0.52, 0.55);
      lift(list(".signal-row"), { x: 9 }, 0.042, 0.47, 0.57);
      lift(list(".profile"), { y: 6 }, 0.027, 0.36, 0.6);
    } else {
      const visible = list(
        ".workpane>.card:not([hidden]),.workpane>.group-block:first-child .toggle-row,.state-table tbody tr:not(.sg-member),#strategy-pools>.card,#media-groups .media-row"
      );
      if (!sub)
        lift(list(".sidemap .strat-tab,.sidemap .jump-link,.sidemap .pool-keys button"), { x: -5 }, 0.016, 0.32, 0.7);
      lift(fitting(visible, 8), { y: 7 }, 0.024, 0.35, 0.61);
    }
  };
  requestAnimationFrame(() => requestAnimationFrame(drive));
}
