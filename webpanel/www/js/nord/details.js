import { icon, renderIcons } from "./icons.js";
const $ = (s, e = document) => e.querySelector(s);
const pools = { rkn_tcp: "globe", yt_tcp: "yt", gv_tcp: "video", quic: "quic", discord_udp: "mic" };
const switches = {
  category_youtube: ["yt", "rose"],
  category_rkn: ["globe"],
  category_discord_voice: ["mic", "violet"],
  gv_preflight: ["video", "blue"],
  yt_quic_off: ["quic", "gold"],
  quic_off: ["quic", "gold"],
  customd: ["terminal", "violet"],
  dynamic_ttl: ["gauge", "blue"],
  autohostlist: ["broadcast"],
  media_nightly: ["moon", "violet"],
  auto_update: ["refresh"],
  game_warp: ["cloud", "gold"],
  "warp-wdtt-row": ["router", "blue"],
};
const colors = { globe: "cyan", yt: "rose", video: "blue", mic: "violet", quic: "gold" };
const actions = {
  "upd-recheck": "refresh",
  "upd-history-link": "history",
  "probe-run": "pulse",
  "dns-run": "broadcast",
  "pick-run": "radar",
  "diag-download": "download",
  "diag-copy": "copy",
  "diag-refresh": "refresh",
  "dns-own-save": "save",
  "tg-enable": "play",
  "tg-disable": "stop",
  "dv-apply": "done",
  "policy-save-btn": "save",
  "state-refresh": "refresh",
  "state-clear-all": "trash",
  "state-sort-btn": "sliders",
  "media-run": "play",
  "warp-install-btn": "download",
  "warp-remove-btn": "trash",
  "warp-rereg-btn": "refresh",
  "warp-exclude-save": "save",
  "warp-transport-save": "done",
  "warp-import-btn": "upload",
  "warp-plus-apply": "key",
  "warp-new-btn": "plus",
  "warp-devices-save": "save",
  "wl-add-btn": "plus",
  "ex-add-btn": "plus",
  "wl-import-btn": "upload",
  "wl-edit-all": "edit",
  "wl-refresh": "refresh",
  "wl-select": "checkList",
  "wl-edit-selected": "edit",
  "wl-delete-selected": "trash",
  "wl-clear": "trash",
  "wl-undo": "back",
  "wl-save": "save",
  "wl-unselect": "x",
  "uninstall-btn": "trash",
  "typed-ok": "trash",
  "confirm-ok": "done",
  "library-close": "down",
  "ah-clear": "trash",
};
function put(e, name, replace = false) {
  if (!name || !e) return;
  let i = $(":scope>i[data-icon]", e);
  if (i && i.dataset.icon === name) return;
  if (i) i.remove();
  if (replace) e.querySelector(":scope > svg")?.remove();
  e.insertAdjacentHTML("afterbegin", icon(name));
  renderIcons(e);
}
function button(el) {
  if (el.classList.contains("btn-icon")) {
    if (el.hasAttribute("data-edit") || el.hasAttribute("data-download") || /скачать|редактировать/i.test(el.title)) return;
    if (el.hasAttribute("data-frozen")) put(el, el.dataset.frozen === "1" ? "lock" : "unlock", true);
    else if (el.matches(".state-del,.sg-reset,.wl-list .btn-icon") && !el.matches("[data-act=edit]"))
      put(el, "trash", true);
    return;
  }
  let key =
    actions[el.id] ||
    {
      mode: /Вернуть/.test(el.textContent) ? "auto" : "code",
      save: "save",
      test: "test",
      check: "check",
      edit: "edit",
      del: "trash",
    }[el.dataset.act];
  if (el.id === "media-run") key = /Остановить/.test(el.textContent) ? "stop" : "play";
  if (el.id === "state-freeze-visible") key = el.textContent.includes("Разморозить") ? "unlock" : "lock";
  put(el, key);
}
let serial = 0;
function mode(row) {
  const sw = $(".switch", row),
    box = sw && $("input", sw);
  if (sw && box) {
    const name = $(".t-name", row)?.textContent;
    if (name && !box.getAttribute("aria-label") && !box.hasAttribute("aria-labelledby")) {
      const ref = $(".t-name", row);
      ref.id = ref.id || "switch-name-" + ++serial;
      box.setAttribute("aria-labelledby", ref.id);
    }
    const slider = $(".slider", row);
    if (slider && !$(".knob", slider)) {
      slider.innerHTML = '<span class="knob" aria-hidden="true">' + icon("done") + '<span class="offbar"></span></span>';
      renderIcons(slider);
    }
  }
  if ($(".mode-symbol", row)) return;
  const p = pools[row.closest("[data-pool]")?.dataset.pool];
  const mark =
    switches[row.dataset.key || row.id] ||
    (p ? [p, colors[p]] : row.dataset.game ? ["pad", "violet"] : row.hasAttribute("data-mac") ? ["screens", "blue"] : null);
  if (mark) {
    row.insertAdjacentHTML(
      "afterbegin",
      '<span class="mode-symbol" aria-hidden="true" data-color="' + (mark[1] || "cyan") + '">' + icon(mark[0]) + "</span>"
    );
    renderIcons(row);
  }
}
function decorate(e) {
  if (e.matches(".probe-stage")) {
    const mark = { DNS: "globe", TCP: "link", TLS: "shield", HTTP: "screen" }[e.firstChild?.textContent?.trim()] || "pulse";
    put(e, mark);
    return;
  }
  if (e.matches(".probe-lat")) {
    put(e, "clock");
    return;
  }
  if (e.matches(".dns-path")) {
    put(e, /DoH/i.test(e.textContent) ? "shield" : /DoT/i.test(e.textContent) ? "lock" : "server");
    return;
  }
  if (e.matches(".media-options label")) {
    put(e, e.querySelector("#media-all") ? "media" : "globe");
    return;
  }
  if (e.matches(".media-row:not(.media-head)")) {
    const slot = e.firstElementChild;
    if (!slot) return;
    const host = slot.querySelector("b")?.textContent || "";
    const key = /youtube|youtu\.|ytimg/.test(host)
      ? "yt"
      : /googlevideo/.test(host)
        ? "video"
        : /instagram|cdninstagram/.test(host)
          ? "lens"
          : "globe";
    put(slot, key);
    slot.classList.add("media-host");
    return;
  }
  if (e.localName === "button" && !e.matches(".seg-btn")) {
    button(e);
    return;
  }
  if (e.matches(".toggle-row")) {
    mode(e);
    return;
  }
  if (e.matches("input[type=search]") && e.id !== "thanks-find") {
    if (e.parentElement.classList.contains("lookup")) return;
    const place = document.createElement("span");
    place.className = "lookup";
    place.innerHTML = icon("search");
    e.before(place);
    place.append(e);
    renderIcons(place);
    return;
  }
  if (e.matches('.state-table td[data-label="Профиль"]')) {
    put(e, pools[e.textContent.trim()]);
    return;
  }
  if (e.localName === "summary") {
    if (e.closest("#library-body,.compact-index")) return;
    if (e.closest(".state-help")) put(e, "info");
    if (!e.querySelector(':scope>i[data-icon="down"]') && !e.querySelector(":scope>svg")) {
      e.dataset.unfold = "";
      e.insertAdjacentHTML("beforeend", icon("down"));
      renderIcons(e);
    }
    return;
  }
  if (e.matches(".pick-mode")) {
    const index = [...e.parentElement.children].indexOf(e);
    const glyph = ["screen", "history", "screens", "quic", "mic"][index];
    if (glyph) put($(".pick-mode-name", e), glyph);
    return;
  }
  if (e.matches(".segmented .seg-btn[data-mode]")) {
    put(e, { auto: "auto", wg: "shield", h2: "cloud", wireguard: "shield", masque: "cloud" }[e.dataset.mode]);
    return;
  }
  if (e.matches("select")) {
    if (e.matches(".state-strat-sel") && !e.hasAttribute("title")) e.title = "Стратегия · " + e.dataset.host;
    return;
  }
}
const targets =
  '.probe-stage,.probe-lat,.dns-path,.media-options label,.media-row,button,.toggle-row,input[type=search],summary,.state-table td[data-label="Профиль"],.pick-mode,select';
export function dress(node) {
  if (
    node.nodeType !== 1 ||
    node.matches("svg,svg *,i[data-icon],option,.mode-symbol,.knob,.glide,.ink,.lookup,.signature")
  )
    return;
  if (node.matches(targets)) decorate(node);
  for (const child of node.querySelectorAll(targets)) decorate(child);
}
export function reLabel(node) {
  if (node.nodeType === 1 && node.localName === "button" && node.isConnected) decorate(node);
}
