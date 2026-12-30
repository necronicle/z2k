import { setJobView } from "../job.js";
import { watchJob } from "./journal.js";
import { setPageTransition } from "../router.js";
import { observeStatus } from "../core/loadorder.js";
import { hiddenStrategyPool } from "../pages/strategies.js";
import { apiGet, apiGetText } from "../core/api.js";
import { escapeHtml } from "../core/dom.js";
import { icon, renderIcons, drawings } from "./icons.js";
import { aurora } from "./aurora.js";
import { holiday } from "./holiday.js";
import { present } from "./scenes.js";
import { engrave } from "./symbols.js";
import { layout } from "./layout.js";
import { runMotion, visit } from "./motion.js";
import { sequence } from "./animate.js";
import { roll, disclose } from "./fold.js";

const $ = (q, node = document) => node.querySelector(q),
  all = (q, node = document) => Array.from(node.querySelectorAll(q));
const app = $("#app"),
  nav = $("#nav"),
  dock = $(".dock"),
  sheet = $("#pages");
const names = {
  rkn_tcp: "Заблокированные сайты",
  yt_tcp: "YouTube",
  gv_tcp: "Видео YouTube",
  quic: "QUIC",
  discord_udp: "Голос Discord",
};
const abbr = { rkn_tcp: "RKN", yt_tcp: "YouTube", gv_tcp: "Googlevideo", quic: "QUIC", discord_udp: "Discord" };
const types = { rkn_tcp: "TCP", yt_tcp: "TCP", gv_tcp: "TCP", quic: "UDP", discord_udp: "UDP" };
const colors = { rkn_tcp: "globe", yt_tcp: "yt", gv_tcp: "video", quic: "quic", discord_udp: "mic" };
const wsNames = { "ws-disorder": "WS Disorder", "ws-disorder2": "WS Disorder 2", "ws-fake": "WS Fake" };
const profileOrder = ["yt_tcp", "gv_tcp", "rkn_tcp", "quic", "discord_udp"];
Object.assign(drawings, {
  yt: "M2 8C2 4.8 4 4.5 12 4.5S22 4.8 22 8V16C22 19.2 20 19.5 12 19.5S2 19 2 16ZM10 9 15 12 10 15Z",
  video: "M6 4h12q3 0 3 3v10q0 3-3 3H6q-3 0-3-3V7q0-3 3-3Zm4 5v6l5-3-5-3",
  mic: "M9 5a3 3 0 0 1 6 0v6a3 3 0 0 1-6 0ZM5 10v1a7 7 0 0 0 14 0v-1m-7 8v4m-4 0h8",
  quic: "M14 2 3 13h8L10 22l11-12h-8Z",
  shield: "m12 2 9 4v6q-1 6-9 10-8-4-9-10V6Zm-4 10 3 3 5-6",
  search: "M17 17l4.5 4.5M18.5 10.5a8 8 0 1 1-16 0 8 8 0 1 1 16 0Z",
  refresh: "M20 5v5h-5M4 19v-5h5M4.7 8.5A8 8 0 0 1 20 10m-.7 5.5A8 8 0 0 1 4 14",
});
engrave();
const element = (tag, cls, html = "") => {
  const e = document.createElement(tag);
  e.className = cls;
  e.innerHTML = html;
  return e;
};
let tabLink = null,
  target = null,
  dir = 1;
const title = $("#nord-version span");
// При прямом переходе на вкладку нет запроса баннера. До его ответа
// показываем версию ресурсов из индекса, которую проставляет выпуск.
const boot = $('script[type="module"][src]');
title.textContent = new URL(boot.src).searchParams.get("v") || "Версии";
const host = $(".device-host");
host.title = host.textContent = location.hostname;
const routes = ["dashboard", "toggles", "strategies", "warp", "exclude", "extra-domains", "diag", "credits"];
const symbols = ["grid", "sliders", "layers", "cloud", "shield", "domains", "pulse", "heart"];
all("a", nav).forEach((a, i) => {
  if (!$("i", a)) a.insertAdjacentHTML("afterbegin", icon(symbols[i]));
  const link = a.cloneNode(false);
  link.classList.remove("active");
  link.innerHTML = icon(symbols[i]) + escapeHtml(a.textContent) + icon("chevron");
  $(".other-pages").append(link);
});
$(".more-bottom").append($(".site-links").cloneNode(true));
const closeSheet = () => {
  if (sheet.open) sheet.close();
  $("#more-open").setAttribute("aria-expanded", "false");
  document.documentElement.classList.remove("in-sheet");
};
$("#more-open").onclick = () => {
  sheet.showModal();
  document.documentElement.classList.add("in-sheet");
  $("#more-open").setAttribute("aria-expanded", "true");
};
$("#more-close").onclick = closeSheet;
sheet.addEventListener("close", closeSheet);
sheet.addEventListener("click", (e) => {
  if (e.target.closest("a") || (e.target === sheet && e.clientY < sheet.getBoundingClientRect().top)) closeSheet();
});
$(".to-content").onclick = (e) => {
  e.preventDefault();
  app.focus();
};
document.addEventListener("click", (e) => {
  const link = e.target.closest('a[href^="#/"]');
  if (!link || e.defaultPrevented || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return;
  tabLink = link.closest(".strat-tabs") ? link : null;
  if (link.dataset.jump) target = link.dataset.jump;
  if (link.dataset.poolRef) target = "pool:" + link.dataset.poolRef;
  if (link.hash === location.hash) {
    e.preventDefault();
    closeSheet();
    if (tabLink) {
      tabLink = null;
      return;
    }
    window.scrollTo(0, 0);
    handleTarget();
  }
});
$("#nord-version").onclick = () => {
  target = "history";
  if (document.body.dataset.page === "dashboard") handleTarget();
  else location.hash = "#/dashboard";
};
function indicators(moving = true) {
  for (const parent of [nav, dock]) {
    const active = $(".active", parent),
      line = $(".line-indicator", parent);
    if (!active || !line || !parent.clientWidth) continue;
    const x = active.offsetLeft,
      w = active.offsetWidth;
    const old = line.getBoundingClientRect(),
      dx = old.left - parent.getBoundingClientRect().left - parent.clientLeft - x;
    const t =
      moving && old.width && w && (Math.abs(dx) > 0.5 || Math.abs(w - old.width) > 0.5) ? sequence(line, "route") : null;
    line.style.left = x + "px";
    line.style.width = w + "px";
    if (t)
      t.fromTo(
        line,
        { x: dx, scaleX: old.width / w },
        { x: 0, scaleX: 1, duration: 0.435, ease: "power3.out", clearProps: "transform" }
      );
    else if (!moving) {
      window.gsap?.killTweensOf(line);
      line.style.removeProperty("transform");
    }
  }
}
function reposition() {
  indicators(false);
}
const observeWidth = new ResizeObserver((changes) => {
  if (changes.some((c) => c.target.clientWidth !== +c.target.dataset.measured)) {
    for (const c of changes) c.target.dataset.measured = String(c.target.clientWidth);
    reposition();
  }
});
for (const n of [nav, dock]) observeWidth.observe(n);
window.addEventListener("resize", reposition, { passive: true });
document.fonts.ready.then(reposition);
function selectRoute() {
  const current = $(".active", nav)?.dataset.route;
  const prev = nav.dataset.current;
  dir = routes.indexOf(current) >= routes.indexOf(prev) ? 1 : -1;
  nav.dataset.current = current;
  app.style.setProperty("--direction", dir);
  for (const link of all("#nav a,.dock a,.other-pages a")) {
    const active = link.dataset.route === current;
    link.classList.toggle("active", active);
    if (active) link.setAttribute("aria-current", "page");
    else link.removeAttribute("aria-current");
  }
  $("#more-open").classList.toggle("active", !$("a.active", dock));
  indicators();
}
function handleTarget() {
  const go = target;
  target = null;
  if (!go) return;
  const mainNode = app.firstElementChild;
  let attempts = 0;
  const place = () => {
    if (!mainNode?.isConnected) return;
    if (go === "history") {
      const h = $("#upd-history-link");
      if (h) {
        h.click();
        return;
      }
    } else if (go.startsWith("pool:")) {
      const key = go.slice(5);
      if (key === "discord_udp" && $(".state-voice")) {
        $(".state-voice").open = true;
        $(".state-voice").scrollIntoView({ block: "center" });
        return;
      }
      const control = $('[data-library="' + key + '"]');
      if (control) {
        control.click();
        $("#library-body").scrollIntoView({ block: "start", behavior: "instant" });
        return;
      }
    } else {
      const el = $(go);
      if (el) {
        const row = el.closest(".toggle-row") || el.closest(".card") || el;
        if (row.matches(".tg-section")) {
          const y = row.getBoundingClientRect().top + scrollY - (innerWidth > 920 ? 76 : 10);
          window.scrollTo({ top: y, behavior: "instant" });
          row.tabIndex = -1;
          row.focus({ preventScroll: true });
          row.classList.add("find-me");
          return;
        }
        row.scrollIntoView({ block: "center", behavior: "instant" });
        row.classList.add("jump-to");
        setTimeout(() => row.classList.remove("jump-to"), 1800);
        return;
      }
    }
    if (attempts++ < 100) setTimeout(place, 35);
  };
  requestAnimationFrame(place);
}
function components(section, summary) {
  let loaded = false;
  const fallback = () => {
    $(".profile-body", summary).innerHTML = '<a href="#/state">Открыть стратегии</a>';
  };
  const grid = $("#status-grid"),
    title = $("#service-label"),
    ins = $("#installed-label");
  const badges = [
    { id: "telegram", icon: "plane", name: "Туннель Telegram", jump: "#tg-enable", page: "toggles" },
    { id: "rutracker", icon: "globe", name: "RuTracker" },
    { id: "warp", icon: "cloud", name: "WARP", page: "warp" },
    { id: "customd", icon: "terminal", name: "custom.d", jump: '[data-key="customd"]', page: "toggles" },
    { id: "auto_update", icon: "refresh", name: "Автообновление", jump: '[data-key="auto_update"]', page: "toggles" },
  ];
  observeStatus(grid, (status) => {
    if (!grid.isConnected) return;
    if (!status) {
      if ($("#status-retry")) {
        section.dataset.running = "unknown";
        title.textContent = "Нет связи";
        title.parentElement.setAttribute("aria-label", title.textContent);
        ins.classList.remove("missing");
        ins.textContent = "Статус неизвестен";
        aurora(null);
        if (!loaded) fallback();
      }
      return;
    }
    if (!loaded) {
      loaded = true;
      fillSummary(summary, status).catch(() => {
        loaded = false;
        fallback();
      });
    }
    const service = $('[data-signal="service"]', grid);
    const running = status.service === "active";
    section.dataset.running = String(running);
    ins.textContent = status.installed ? "Z2K установлен" : "Z2K не установлен";
    ins.classList.toggle("missing", !status.installed);
    title.textContent = $(".value", service).textContent.trim();
    title.parentNode.setAttribute("aria-label", "Сервис " + title.textContent);
    const rows = [];
    for (const b of badges) {
      if (b.id === "customd" && document.documentElement.dataset.platform === "openwrt") continue;
      const c = grid.querySelector('[data-signal="' + b.id + '"]');
      if (!c) continue;
      const value = $(".value", c).textContent.trim();
      const el = element(b.page ? "a" : "div", c.className + " signal-row");
      if (b.page) {
        el.href = "#/" + b.page;
        if (b.jump) el.dataset.jump = b.jump;
      }
      el.dataset.service = b.icon;
      el.dataset.alert = String(c.classList.contains("warn") && !/^(Выкл|остановлен)$/i.test(value));
      const label = $(".label", c);
      label.textContent = b.name;
      label.insertAdjacentHTML("afterbegin", icon(b.icon));
      el.append(label, $(".value", c));
      if (b.page) el.insertAdjacentHTML("beforeend", icon("chevron"));
      rows.push(el);
    }
    grid.replaceChildren(...rows);
    renderIcons(grid);
    aurora($("#lights"), rows, running);
  });
}
async function fillSummary(section, status) {
  const [state, live] = await Promise.all([apiGet("/state"), apiGet("/pools")]);
  if (!section.isConnected) return;
  const entries = (state.entries || []).filter((e) => !hiddenStrategyPool(e.key)),
    t = status.toggles || {};
  const count = entries.filter((e) => e.host !== "nohost").length;
  const fixed = entries.filter((e) => e.mode === "frozen" && e.host !== "nohost").length;
  $(".metrics", section).innerHTML =
    "<span>" +
    icon("auto") +
    "Авторотация <b>" +
    (count - fixed) +
    "</b></span><span>" +
    icon("lock") +
    "Закреплено <b>" +
    fixed +
    "</b></span>";
  const view = profileOrder
    .map((k) => {
      const list = entries.filter((e) => e.key === k),
        total = Number(live.pools[k]);
      const special =
        k === "gv_tcp" &&
        t.category_youtube === "1" &&
        t.gv_preflight === "1" &&
        Object.hasOwn(wsNames, t.youtube_ws_mode) &&
        wsNames[t.youtube_ws_mode];
      const active = Number.isInteger(total) && total > 0;
      const registered = list.filter((e) => e.host !== "nohost"),
        held = registered.filter((e) => e.mode === "frozen").length,
        rotating = registered.length - held;
      const meter = registered.length
        ? '<span class="count-meter" title="Авторотация · ' +
          rotating +
          " / Закреплено · " +
          held +
          '" aria-hidden="true">' +
          Array.from(
            { length: Math.min(22, registered.length) },
            (_, idx) => '<i class="' + (idx < rotating ? "revolving" : "held") + '" style="--i:' + idx + '"></i>'
          ).join("") +
          "</span>"
        : "";
      const label =
        special ||
        (!active
          ? "Вне ротации"
          : k === "discord_udp"
            ? list.length
              ? "Стратегия " + list[0].strategy
              : "До звонка"
            : list.length + " " + plural(list.length));
      return (
        '<a class="profile" href="' +
        (special ? '#/toggles" data-jump="#youtube-ws-mode' : '#/state" data-pool-ref="' + k) +
        '">' +
        '<span class="profile-name" data-group="' +
        k +
        '">' +
        icon(colors[k]) +
        names[k] +
        '</span><span class="nettype">' +
        types[k] +
        '</span><span class="profile-qty">' +
        escapeHtml(label) +
        meter +
        '</span><span class="profile-count">' +
        (active ? "1 – " + total : "—") +
        "</span>" +
        icon("chevron") +
        "</a>"
      );
    })
    .join("");
  $(".profile-body", section).innerHTML = view;
  renderIcons(section);
}
function plural(n) {
  const x = n % 100,
    y = n % 10;
  return x > 10 && x < 15 ? "записей" : y === 1 ? "запись" : y > 1 && y < 5 ? "записи" : "записей";
}
function dashboard() {
  const head = $(".page-title"),
    buttons = $("[data-svc]").parentNode,
    control = buttons.closest(".card"),
    update = $("#update-banner"),
    stats = $("#status-card"),
    line = $("#tcp16-card"),
    danger = $("#uninstall-card"),
    winter = $(".winter-wish"),
    warn = $("#media-warnings");
  const hero = element(
    "section",
    "hero",
    '<div class="service"><div id="installed-label" class="app-installed"></div></div>' +
      '<div class="aura-map"><canvas id="lights" aria-hidden="true"></canvas></div>'
  );
  head.innerHTML = '<span>Сервис</span> <span id="service-label">…</span>';
  $(".service", hero).append(head, buttons, winter);
  buttons.classList.add("service-controls");
  buttons.setAttribute("aria-label", "Управление сервисом nfqws2");
  for (const btn of all("[data-svc]", buttons)) {
    btn.insertAdjacentHTML("afterbegin", icon(btn.dataset.svc === "start" ? "play" : btn.dataset.svc));
    btn.title = btn.textContent + " nfqws2";
  }
  control.remove();
  $(".aura-map", hero).append(stats);
  const groups = element("section", "insights");
  const summary = element(
    "div",
    "profiles",
    '<div class="overview-head"><h2>Стратегии</h2><a href="#/state">Все стратегии ' +
      icon("arrow") +
      '</a></div><div class="metrics"></div><div class="profile-labels"><span>Профиль</span><span>Протокол</span><span>Состояние</span><span>Номера</span></div><div class="profile-body"><span class="desc">Загрузка…</span></div>'
  );
  const tools = element(
    "div",
    "checks",
    '<div class="release-pane"><div class="overview-head"><h2>Обновления</h2></div></div>'
  );
  $(".release-pane", tools).append(update);
  tools.prepend(line);
  const detail = element("details", "line-desc", "<summary>Как работает проверка</summary>");
  detail.append($(".desc", line));
  line.append(detail);
  $("h3", line).innerHTML = "Проверка линии <small>16 КБ</small>";
  $("#tcp16-probe-btn", line).insertAdjacentHTML("afterbegin", icon("pulse"));
  groups.append(summary, tools);
  app.replaceChildren(warn, hero, groups, danger);
  renderIcons(app);
  components(hero, summary);
}
// Имена и параметры — текст из штатных наборов роутера. Один номер
// может объединять несколько действий, их порядок важен.
function readCatalog(text) {
  const groups = new Map(profileOrder.map((k) => [k, new Map()]));
  for (const line of text.split("\n")) {
    const [k, word] = line.split("\t");
    const pool = groups.get(k);
    if (!pool || !word) continue;
    const index = Number(word.match(/:strategy=(\d+)\b/)?.[1]);
    if (!Number.isSafeInteger(index) || index < 1) continue;
    if (!pool.has(index)) pool.set(index, { number: index, labels: [], params: [] });
    const item = pool.get(index);
    item.params.push(word);
    const label = word.match(/^--lua-desync=([^: ]+)/)?.[1];
    if (label) item.labels.push(label);
  }
  return Object.fromEntries([...groups].map(([k, items]) => [k, [...items.values()].sort((a, b) => a.number - b.number)]));
}
function catalog() {
  let groups = null,
    error = false;
  const section = element(
    "section",
    "library",
    '<div class="library-bar"><span class="library-label">Наборы<span> стратегий</span></span><button aria-controls="library-body" aria-expanded="false" data-library="all">Все <b>…</b>' +
      icon("down") +
      "</button></div>" +
      '<div class="pool-keys">' +
      profileOrder
        .map(
          (k) =>
            '<button aria-expanded="false" aria-controls="library-body" data-library="' +
            k +
            '" data-group="' +
            k +
            '">' +
            icon(colors[k]) +
            "<span>" +
            abbr[k] +
            "</span> <b>…</b></button>"
        )
        .join("") +
      '</div><div id="library-body" hidden></div>'
  );
  $(".state-voice").before(section);
  const body = $("#library-body", section),
    triggers = all("[data-library]", section);
  triggers.forEach((button) =>
    button.addEventListener("click", () => {
      const was = button.getAttribute("aria-expanded") === "true";
      triggers.forEach((b) => b.setAttribute("aria-expanded", String(!was && b === button)));
      const before = body.offsetHeight;
      body.hidden = was;
      if (was) {
        roll(body, () => {
          if (body.hidden) body.replaceChildren();
        });
        return;
      }
      display(button, before);
    })
  );
  function display(button, before) {
    const group = button.dataset.library;
    if (!groups) {
      body.textContent = error ? "Не удалось загрузить штатные наборы." : "Загрузка наборов…";
      roll(body, null, before);
      return;
    }
    body.innerHTML =
      '<div class="library-note">Штатные наборы ' +
      escapeHtml(title.textContent) +
      '. Раскройте номер, чтобы увидеть его параметры. Общие настройки пула задаются отдельно. <button id="to-domain">К записям ' +
      icon("down") +
      "</button></div>" +
      (group === "all" ? profileOrder : [group])
        .map(
          (k) =>
            "<h3>" +
            names[k] +
            " · " +
            types[k] +
            "</h3>" +
            (!groups[k].length
              ? "<p>Набор недоступен</p>"
              : '<ol data-index="' +
                k +
                '">' +
                groups[k]
                  .map(
                    ({ number, labels, params }) =>
                      "<li><details><summary><b>" +
                      number +
                      "</b><span>" +
                      escapeHtml(labels.join(" + ") || "Вариант " + number) +
                      "</span>" +
                      icon("down") +
                      "</summary><pre>" +
                      escapeHtml(params.join("\n")) +
                      "</pre></details></li>"
                  )
                  .join("") +
                "</ol>")
        )
        .join("") +
      '<button class="btn" id="library-close">Свернуть список</button>';
    $("#library-close").onclick = () => {
      button.click();
      button.focus({ preventScroll: true });
      button.scrollIntoView({ block: "center" });
    };
    $("#to-domain").onclick = () => {
      const voice = group === "discord_udp",
        dest = voice ? $(".state-voice") : $("#state-search");
      const position =
        dest.getBoundingClientRect().top + scrollY - body.offsetHeight - parseFloat(getComputedStyle(body).marginBottom);
      button.click();
      if (voice) disclose(dest, true);
      const top = position - Math.min(250, innerHeight * 0.32);
      window.scrollTo({ top, behavior: document.documentElement.hasAttribute("data-still") ? "instant" : "smooth" });
      (voice ? $("summary", dest) : dest).focus({ preventScroll: true });
    };
    renderIcons(body);
    roll(body, null, before);
  }
  renderIcons(section);
  async function load() {
    try {
      groups = readCatalog(await apiGetText("/strategy/catalog"));
    } catch (_) {
      error = true;
    }
    if (!section.isConnected) return;
    const count = groups ? profileOrder.reduce((n, k) => n + groups[k].length, 0) : 0;
    for (const button of triggers) {
      const k = button.dataset.library;
      $("b", button).textContent = (k === "all" ? count : groups?.[k].length) || "—";
      if (button.getAttribute("aria-expanded") === "true") display(button, body.offsetHeight);
    }
  }
  load();
}
function credits() {
  const grid = $(".credits-grid");
  const cards = all(".credits-card", grid);
  const filter = element(
    "div",
    "credits-filter",
    icon("search") +
      '<input type="search" autocomplete="off" id="thanks-find" placeholder="Поиск по имени или тексту" aria-label="Поиск по благодарностям"><span class="thanks-total" role="status"></span>'
  );
  grid.before(filter);
  const counter = $(".thanks-total", filter),
    field = $("input", filter);
  function refresh() {
    const q = field.value.trim().toLocaleLowerCase("ru");
    let found = 0;
    for (const card of cards) {
      card.hidden = !!q && !card.textContent.toLocaleLowerCase("ru").replace(/\s+/g, " ").includes(q);
      if (!card.hidden) found++;
    }
    counter.textContent = q ? found + " из " + cards.length : String(cards.length);
    grid.classList.toggle("filtered", !!q);
  }
  field.addEventListener("input", refresh);
  refresh();
  renderIcons(filter);
}
// В длинной таблице боковое меню закреплено. Начало новой вкладки
// должно встать рядом с ним, даже если таблицу прокрутили на сотни строк.
function tabPosition(link) {
  const menu = link.closest(".strat-tabs");
  const shift = menu.getBoundingClientRect().top - menu.closest(".workbench").getBoundingClientRect().top;
  return Math.max(0, window.scrollY - Math.max(0, shift));
}
function show(tab = null) {
  aurora(null);
  closeSheet();
  const route = document.body.dataset.page;
  selectRoute();

  if (route === "dashboard") dashboard();
  else {
    aurora($("#sky canvas"));
    if (route === "state") catalog();
    else if (route === "credits") credits();
  }
  app.classList.remove("route-enter");
  if (!tab && !document.documentElement.classList.contains("nord-transition")) {
    void app.offsetWidth;
    app.classList.add("route-enter");
  }
  layout(route, tab?.focus);
  window.scrollTo({ top: tab?.top ?? 0, behavior: "instant" });
  present(route);
  holiday();
  renderIcons();
  visit(route);
  handleTarget();
}
export function mountPanel() {
  setJobView(watchJob);
  runMotion();
  show();
  let changeId = 0,
    changing = null;
  setPageTransition((navigate) => {
    const ticket = ++changeId;
    const url = location.href;
    const root = document.documentElement;
    const oldSky = $("#lights") || $("#sky");
    const here = $(".strat-tab.active"),
      there = all(".strat-tab").find((tab) => tab.hash === location.hash);
    const tab = there && there === tabLink ? { top: tabPosition(there), focus: document.activeElement === there } : null;
    tabLink = null;
    root.classList.toggle("sub-transition", !!here && !!there);
    root.style.setProperty(
      "--move-dir",
      String(
        here && there
          ? all(".strat-tab").indexOf(there) > all(".strat-tab").indexOf(here)
            ? 1
            : -1
          : routes.indexOf(
                {
                  state: "strategies",
                  testing: "strategies",
                  pick: "strategies",
                  whitelist: "exclude",
                  autohostlist: "extra-domains",
                }[location.hash.slice(2)] || location.hash.slice(2)
              ) > routes.indexOf(nav.dataset.current)
            ? 1
            : -1
      )
    );
    const drawPage = () => {
      if (ticket !== changeId || url !== location.href) return;
      // Короткая вкладка и ожидание ответа роутера не должны сбросить
      // прокрутку, пока предыдущая разметка уже снята.
      document.body.style.minHeight = tab?.top ? "calc(100dvh + " + Math.ceil(tab.top) + "px)" : "";
      navigate();
      show(tab);
    };
    const hadSheet = sheet.open;
    closeSheet();
    changing?.skipTransition();
    changing = null;
    if (
      !document.startViewTransition ||
      document.hidden ||
      root.hasAttribute("data-still") ||
      hadSheet ||
      window.scrollY > 150 ||
      $(".modal-backdrop") ||
      oldSky?.getBoundingClientRect().bottom < 0
    ) {
      root.classList.remove("nord-transition");
      drawPage();
      return;
    }
    root.classList.add("nord-transition");
    const tx = document.startViewTransition(drawPage);
    changing = tx;
    tx.ready.catch(() => {});
    tx.finished
      .catch(() => {})
      .then(() => {
        if (changing === tx) {
          changing = null;
          root.classList.remove("nord-transition");
        }
      });
  });
}
