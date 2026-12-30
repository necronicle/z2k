import { stage, invalidate } from "./stage.js";
import { tube, policy, warp } from "./transit.js";
import { icon, renderIcons } from "./icons.js";
const $ = (s, n = document) => n.querySelector(s),
  each = (s, n = document) => [...n.querySelectorAll(s)];
const node = (t, k, content = "") => {
  const el = document.createElement(t);
  el.className = k;
  el.innerHTML = content;
  return el;
};
let exits = [];
function mount(where, kind, draw, labels) {
  const fig = node("figure", "explain-figure " + kind + "-drawing", '<canvas aria-hidden="true"></canvas>' + labels);
  const el = $("canvas", fig);
  where.append(fig);
  exits.push(stage(el, draw, 32));
  const sync = (patch) => {
    if (!el.__scene) return;
    let changed = false;
    for (const [k, v] of Object.entries(patch)) {
      if (el.__scene[k] === v) continue;
      el.__scene[k] = v;
      fig.dataset[k] = String(v);
      changed = true;
    }
    if (changed) invalidate(el);
  };
  const watch = (target, refresh, fields = ["hidden", "class"]) => {
    if (!target) return;
    const changes = new MutationObserver(refresh);
    changes.observe(target, { subtree: true, childList: true, attributes: true, attributeFilter: fields });
    exits.push(() => changes.disconnect());
  };
  const listen = (target, event, fn) => {
    target.addEventListener(event, fn);
    exits.push(() => target.removeEventListener(event, fn));
  };
  return { fig, sync, watch, listen };
}
function tunnelArt() {
  const badge = $("#tg-state-badge");
  if (!badge) return;
  const card = badge.closest(".card");
  const wrap = node("div", "tunnel-copy");
  wrap.append(...card.children);
  card.append(wrap);
  card.classList.add("link-section", "tg-section");
  const { sync, watch, listen } = mount(
    card,
    "telegram",
    tube,
    '<figcaption class="art-legend"><span>Роутер</span><span>Реле</span><span>Telegram</span></figcaption>'
  );
  const btnOn = $("#tg-enable"),
    btnOff = $("#tg-disable");
  let tapped = false;
  const update = () => {
    if (!btnOn.disabled || !btnOff.disabled) tapped = false;
    sync({ on: !badge.hidden && badge.classList.contains("tg-state-on"), pending: tapped });
  };
  const action = () => {
    tapped = true;
    sync({ pending: true });
  };
  listen(btnOn, "click", action);
  listen(btnOff, "click", action);
  listen(card, "pointerenter", () => sync({ hot: true }));
  listen(card, "pointerleave", () => sync({ hot: false }));
  watch(badge, update);
  watch(btnOn.parentElement, update, ["disabled"]);
  update();
}
function policyArt() {
  const card = $("#policy-card");
  if (!card) return;
  const name = $("#policy-name"),
    status = $("#policy-status"),
    mode = $("#policy-mode");
  const bottom = $(":scope>.btn-row", card);
  const pane = node("section", "policy-pair"),
    wrap = node("div", "policy-copy");
  card.prepend(pane);
  pane.append(wrap);
  for (const child of [...card.children]) if (child !== pane && child !== bottom) wrap.append(child);
  const { fig, sync, watch, listen } = mount(
    pane,
    "policy",
    policy,
    '<figcaption class="network-legend"><span class="source-a">В политике</span><span class="source-b">Остальные</span><span class="route-end">Интернет</span>' +
      '<span class="route-type"><i></i>Через Z2K</span><span class="route-type direct"><i></i>Напрямую</span><span class="draft" hidden>Предпросмотр</span></figcaption>'
  );
  let saved = "",
    savedExclude = false,
    initial = false;
  const review = node("div", "edit-status", icon("edit") + "<span>Изменения не применены</span>");
  review.hidden = true;
  status.after(review);
  renderIcons(review);
  const selected = () => !!$('.seg-btn[data-exclude="1"][aria-checked="true"]', mode);
  const update = () => {
    const text = name.value.trim(),
      ex = selected();
    const draft = text !== saved || ex !== savedExclude;
    const missing = status.dataset.state === "warn" && text === saved;
    const invalid = status.dataset.state === "error";
    const preview = draft && !invalid;
    const both = invalid || missing || !text;
    const mark = $(".draft", fig);
    mark.hidden = !preview;
    status.hidden = preview;
    review.hidden = !preview;
    const label = review.querySelector("span");
    const msg =
      !text && saved
        ? "Фильтр отключится после сохранения"
        : !text
          ? "Укажи имя политики для фильтрации"
          : "Изменения не применены";
    if (label.textContent !== msg) label.textContent = msg;
    sync({ exclude: ex, both, draft: preview });
  };
  watch(status, () => {
    if (
      !initial ||
      ["good", "warn"].includes(status.dataset.state) ||
      (!name.value && !$("#policy-save-btn").disabled && !status.textContent.includes("нажмите"))
    ) {
      saved = name.value.trim();
      savedExclude = selected();
      initial = true;
    }
    update();
  }, ["data-state"]);
  watch(mode, update, ["aria-checked"]);
  listen(name, "input", update);
  if (status.dataset.state) {
    saved = name.value.trim();
    savedExclude = selected();
    initial = true;
  }
  update();
}
function warpArt() {
  const status = $("#warp-status-grid"),
    transport = $("#warp-transport"),
    seg = $("#warp-transport-seg"),
    pending = $("#warp-pending");
  if (!status || !transport) return;
  const zone = node("section", "warp-overview"),
    text = node("div", "warp-info");
  status.before(zone);
  zone.append(text);
  text.append(status, transport);
  if (pending) zone.after(pending);
  const { sync, watch, listen } = mount(
    zone,
    "warp",
    warp,
    '<figcaption class="warp-legend"><span class="wireguard">WireGuard</span><span class="masque">MASQUE</span></figcaption>'
  );
  const redraw = () => {
    zone.hidden = status.hidden && transport.hidden;
    const cells = each(".status-cell", status),
      ready = !!cells[0]?.classList.contains("good");
    const failed = !!cells[0]?.classList.contains("bad");
    const chosen = $("[aria-checked=true]", seg)?.dataset.mode || "auto";
    const actual = cells[1]?.querySelector(".value")?.textContent || "";
    const current = !ready ? "" : actual.includes("WireGuard") ? "wg" : actual.includes("MASQUE") ? "h2" : "";
    const wait = !pending.hidden || (!ready && !failed && !zone.hidden && $("#warp-switch input").checked);
    sync({ chosen, current, wait, ready, failed, enabled: $("#warp-switch input").checked });
  };
  watch(status, redraw);
  watch(transport, redraw, ["aria-checked", "hidden"]);
  watch(pending, redraw);
  listen($("#warp-switch input"), "change", redraw);
  redraw();
}
function headings() {
  const map = {
    "panel-session-ttl-card": "key",
    "policy-card": "shield",
    "block-toggles-0": "layers",
    "block-toggles-1": "video",
    "block-toggles-2": "sliders",
    "block-toggles-4": "plane",
    "warp-devices-card": "screens",
    "warp-exclude-card": "shield",
    "block-warp-1": "pad",
    "block-warp-4": "list",
  };
  for (const h of each(".group-block h3")) {
    const el = h.closest(".group-block");
    const sym = $("#tg-state-badge", el)
      ? "plane"
      : map[el.id] || $('.jump-link[aria-controls="' + el.id + '"] i')?.dataset.icon;
    if (!sym || $(":scope>i", h)) continue;
    h.insertAdjacentHTML("afterbegin", icon(sym));
    h.classList.add("illustrated");
  }
  renderIcons($("#app"));
}
export function present(route) {
  for (const end of exits) end();
  exits = [];
  if (route === "toggles") {
    tunnelArt();
    policyArt();
  }
  if (route === "warp") warpArt();
  if (["toggles", "diag", "warp"].includes(route)) headings();
}
