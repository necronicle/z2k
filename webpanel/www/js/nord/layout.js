import { icon, renderIcons } from "./icons.js";
import { disclose } from "./fold.js";
const $ = (s, e = document) => e.querySelector(s),
  all = (s, e = document) => [...e.querySelectorAll(s)],
  a = $("#app");
const make = (tag, c, h = "") => {
  const e = document.createElement(tag);
  e.className = c;
  e.innerHTML = h;
  return e;
};
const setMark = (node, key) => {
  if (node && !node.querySelector(":scope>i")) node.insertAdjacentHTML("afterbegin", icon(key));
};
const routeIcons = {
  state: "auto",
  testing: "test",
  pick: "radar",
  strategies: "code",
  whitelist: "globe",
  exclude: "router",
  "extra-domains": "folder",
  autohostlist: "broadcast",
};
const settingIndex = {
  toggles: [
    ["Категории обхода", "layers"],
    ["Видео YouTube", "video"],
    ["Другие настройки", "sliders"],
    ["Вход в панель", "key"],
    ["Туннель Telegram", "plane"],
    ["Политика доступа", "shield"],
  ],
  warp: [
    ["Подключение", "cloud"],
    ["Игровые списки", "pad"],
    ["Устройства", "screens"],
    ["Исключения", "shield"],
    ["Списки адресов", "list"],
  ],
  diag: [
    ["Проверка домена", "globe"],
    ["Проверка DNS", "broadcast"],
    ["Сводка z2k-diag", "record"],
  ],
};
let cleanup;
function groupNav(route, aside, body, heading) {
  const menu = make("nav", "jump-index");
  menu.setAttribute("aria-label", "На странице");
  const cards = all(":scope>.card", body),
    items = [];
  const compact = make(
    "details",
    "compact-index",
    "<summary>" + icon("list") + "<span>Перейти к разделу</span>" + icon("down") + "</summary>"
  );
  const label = $("summary span", compact);
  const slot = make("div", "index-slot");
  const query = matchMedia("(max-width:920px)");
  const relocate = () => {
    if (!query.matches) compact.open = false;
    (query.matches ? $(".unfold-body", compact) || compact : slot).append(menu);
  };
  aside.append(compact, slot);
  const signal = new AbortController();
  const listen = (obj, k, fn) => obj.addEventListener(k, fn, { passive: true, signal: signal.signal });
  let frame = 0,
    chosen = null;
  const current = () => {
    frame = 0;
    const visible = items.filter(({ card }) => card.isConnected && !card.hidden && !card.hasAttribute("data-filtered"));
    const nearEnd = window.scrollY > 0 && window.scrollY + innerHeight >= document.documentElement.scrollHeight - 2;
    const top = Math.max(88, innerHeight * 0.21);
    if (chosen) {
      const b = chosen.card.getBoundingClientRect();
      if (!visible.includes(chosen) || b.bottom < 110 || b.top > innerHeight - 85) chosen = null;
    }
    const mark =
      chosen ||
      (nearEnd
        ? visible.at(-1)
        : visible.filter(({ card }) => card.getBoundingClientRect().top < top).at(-1) || visible[0]);
    for (const item of items) {
      const yes = visible.includes(item);
      item.btn.hidden = !yes;
      item.btn.classList.toggle("current", item === mark);
      if (mark === item) item.btn.setAttribute("aria-current", "location");
      else item.btn.removeAttribute("aria-current");
    }
    compact.hidden = !visible.length;
    if (mark && label.textContent !== mark.name) label.textContent = mark.name;
  };
  const sync = () => {
    if (!frame) frame = requestAnimationFrame(current);
  };
  const follow = () => {
    chosen = null;
    sync();
  };
  listen(window, "wheel", follow);
  listen(window, "touchmove", follow);
  listen(window, "keydown", (e) => {
    if (["PageDown", "PageUp", "ArrowDown", "ArrowUp", "Home", "End"].includes(e.key)) follow();
  });
  const picked = (card) => {
    chosen = items.find((item) => item.card === card) || null;
    sync();
  };
  listen(body, "focusin", (e) => {
    const card = e.target.closest(".group-block");
    if (card) picked(card);
  });
  listen(body, "pointerdown", (e) => {
    const card = e.target.closest(".group-block");
    if (card) picked(card);
  });
  for (const [i, [name, key]] of settingIndex[route].entries()) {
    const card = cards[i];
    if (!card) continue;
    card.classList.add("group-block");
    if (!card.id) card.id = "block-" + route + "-" + i;
    if (i === 1 && route === "toggles") card.prepend(make("h3", "", "Настройки YouTube"));
    const btn = make("button", "jump-link", icon(key) + name);
    btn.type = "button";
    btn.setAttribute("aria-controls", card.id);
    btn.onclick = () => {
      picked(card);
      const base = card.getBoundingClientRect().top + scrollY;
      let closing = 0;
      if (compact.open) {
        const summary = $("summary", compact);
        closing = compact.clientHeight - summary.offsetHeight;
        disclose(compact, false);
        summary.focus({ preventScroll: true });
      }
      const top = base - closing - (query.matches ? 16 : 79);
      window.scrollTo({ top, behavior: document.documentElement.hasAttribute("data-still") ? "instant" : "smooth" });
      card.setAttribute("tabindex", "-1");
      card.focus({ preventScroll: true });
      card.classList.remove("find-me");
      requestAnimationFrame(() => card.classList.add("find-me"));
    };
    items.push({ card, btn, name, key });
    menu.append(btn);
  }
  relocate();
  current();
  listen(query, "change", relocate);
  listen(window, "scroll", sync);
  listen(window, "resize", sync);
  const ro = new ResizeObserver(sync);
  ro.observe(body);
  const mo = new MutationObserver(sync);
  mo.observe(body, { childList: true });
  items.forEach(({ card }) => mo.observe(card, { attributes: true, attributeFilter: ["hidden", "data-filtered"] }));
  if (route === "toggles") {
    const search = $("#toggles-search"),
      wrap = search.parentNode;
    wrap.classList.add("settings-find");
    heading.append(wrap);
    const msg = make("div", "empty-settings", icon("search") + "<span>Подходящих настроек нет</span>");
    msg.hidden = true;
    msg.setAttribute("role", "status");
    body.append(msg);
    search.addEventListener("input", () => {
      const q = search.value.trim().toLocaleLowerCase("ru");
      let count = 0;
      for (const { card, name } of items) {
        const rows = all(":scope>.toggle-row[data-key]", card);
        if (rows.length && q && name.toLocaleLowerCase("ru").includes(q)) for (const row of rows) row.hidden = false;
        const match =
          !q ||
          (rows.length ? rows.some((r) => !r.hidden) : (card.textContent + " " + name).toLocaleLowerCase("ru").includes(q));
        if (match) count++;
        card.toggleAttribute("data-filtered", !match);
      }
      msg.hidden = count > 0;
      aside.toggleAttribute("data-filtered", count === 0);
      current();
    });
  }
  cleanup = () => {
    signal.abort();
    ro.disconnect();
    mo.disconnect();
    cancelAnimationFrame(frame);
  };
}
function signature(card, i) {
  const name = $(".credits-name", card)?.textContent || String(i);
  let salt = 0;
  for (const c of name) salt = (salt * 31 + c.charCodeAt(0)) % 7667;
  const unit = (n) => Math.abs(Math.sin((salt + n) * 61.72) * 492.78) % 1;
  const pts = Array.from({ length: 6 }, (_, p) => [
    5 + 15 * p + Math.round(unit(p) * 6),
    6 + Math.round(unit(p + 12) * 23),
  ]);
  const lead = (salt % 4) + 1;
  const svg =
    '<svg width="94" height="36" viewBox="0 0 94 36" fill="none" class="signature" aria-hidden="true">' +
    '<path class="thread" d="M' +
    pts.map((p) => p.join(",")).join("L") +
    '" stroke="currentColor" pathLength="1"/>' +
    pts
      .map(([x, y], k) =>
        k === lead
          ? '<g transform="translate(' +
            x +
            " " +
            y +
            ')"><path class="north" d="M0-6Q.7-.7 5.8 0 1 1 0 6-.9.8-5.8 0-1-.7 0-6Z" fill="currentColor"/></g>'
          : '<circle cx="' + x + '" cy="' + y + '" r="' + (1.1 + unit(24 + k)).toFixed(1) + '" fill="currentColor"/>'
      )
      .join("") +
    "</svg>";
  card.insertAdjacentHTML("afterbegin", svg);
}
function catalogue(aside, body) {
  const lib = $(".library", body);
  if (!lib) return;
  const detail = $("#library-body", lib);
  aside.append(lib);
  body.prepend(detail);
  const voice = $(".state-voice", body);
  setMark($("summary", voice), "mic");
  const domainCard = $(".state-help").closest(".card");
  domainCard.classList.add("domain-strats");
  const row = make("div", "table-actions");
  const group = make("div", "table-heading");
  const help = $(".state-help"),
    search = $(".state-search-wrap"),
    tools = $(".state-tools"),
    count = $("#state-search-count");
  group.append($("h3", domainCard), count, help);
  for (const el of [$("#state-refresh"), $("#state-clear-all"), $("summary", help)]) el.title = el.textContent.trim();
  row.append(search, tools);
  domainCard.prepend(group, row);
  const go = (b) => {
    if (b.getAttribute("aria-expanded") === "true") {
      const y = detail.getBoundingClientRect().top;
      if (y < 55 || y > innerHeight * 0.72)
        detail.scrollIntoView({
          block: "start",
          behavior: document.documentElement.hasAttribute("data-still") ? "instant" : "smooth",
        });
    }
  };
  all("[data-library]", lib).forEach((btn) => btn.addEventListener("click", () => go(btn)));
}
function lists(root) {
  const card = $("#wl-card", root),
    actions = $(":scope>.wl-actions", card),
    selection = $(".wl-selection", card),
    tools = $(".wl-tools", card);
  const edit = $("#wl-edit-selected", actions),
    del = $("#wl-delete-selected", actions),
    count = $("#wl-count", card),
    table = $("#wl-list", card);
  const foot = make("div", "list-foot");
  actions.append($("#wl-clear", card), $("#wl-undo", card));
  selection.append(edit, del);
  tools.after(count);
  table.after(foot);
  foot.append($(".wl-tip", card), actions);
  for (const n of all(":scope>.wl-selection button,:scope>.wl-tools button", card)) n.title = n.textContent.trim();
  const entries = make("div", "list-toolbar");
  selection.before(entries);
  entries.append(count, selection);
}
export function layout(route, focusTab = false) {
  cleanup?.();
  cleanup = null;
  if (route === "dashboard") return;
  const h = $(".page-title", a),
    hint = $(".strat-tabhint,.credits-intro", a),
    tabs = $(".strat-tabs", a);
  if (!h) {
    const wait = new MutationObserver(() => {
      if ($(".page-title", a) && document.body.dataset.page === route) {
        wait.disconnect();
        layout(route, focusTab);
      }
    });
    wait.observe(a, { childList: true });
    cleanup = () => wait.disconnect();
    return;
  }
  const heading = make("header", "view-head"),
    title = make("div", "view-title");
  title.append(h);
  if (hint) title.append(hint);
  heading.append(title);
  if (route === "credits") {
    heading.append($(".credits-filter", a));
    a.prepend(heading);
    const grid = $(".credits-grid", a);
    all(".credits-card", grid).forEach(signature);
    const blank = make(
      "div",
      "empty-settings",
      icon("search") + "<span>Никого не нашли. Попробуй часть имени или текста.</span>"
    );
    blank.hidden = true;
    grid.after(blank);
    $("#thanks-find").addEventListener("input", () => {
      blank.hidden = !!$(".credits-card:not([hidden])", grid);
    });
    return;
  }
  const split = make("div", "workbench"),
    aside = make("aside", "sidemap"),
    hold = make("div", "map-stick"),
    body = make("div", "workpane");
  if (tabs) {
    tabs.setAttribute("aria-label", h.textContent);
    // Подсказки могут занимать разное число строк. Одна ячейка сетки
    // резервирует высоту самой длинной при текущем шрифте и ширине.
    if (hint) {
      const text = make("span", "current-hint");
      text.append(...hint.childNodes);
      hint.append(text);
      for (const tab of all("a[title]:not(.active)", tabs)) {
        const spacer = make("span", "hint-size");
        spacer.setAttribute("aria-hidden", "true");
        spacer.textContent = tab.title;
        hint.append(spacer);
      }
    }
    for (const tab of all("a", tabs)) {
      if (tab.classList.contains("active")) tab.setAttribute("aria-current", "page");
      setMark(tab, routeIcons[tab.hash.slice(2)]);
    }
    hold.append(tabs);
  }
  body.append(...a.children);
  aside.append(hold);
  split.append(aside, body);
  if (!tabs && !settingIndex[route]) {
    aside.hidden = true;
    split.classList.add("wide");
  }
  a.append(heading, split);
  if (tabs && focusTab) $(".strat-tab.active", tabs)?.focus({ preventScroll: true });
  if (settingIndex[route]) groupNav(route, hold, body, heading);
  if (route === "state") catalogue(hold, body);
  if ($("#wl-card", body)) lists(body);
  renderIcons(a);
}
