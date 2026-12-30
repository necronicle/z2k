import { apiGet, errHtml } from "./api.js";
import { $app, escapeHtml, statusIcon } from "./dom.js";

// mod_cgi обслуживает запросы ПАРАЛЛЕЛЬНО, и ответы приходят не в том
// порядке, в каком уходили: /state на роутере занимает ~2.4 с, и ответ,
// ушедший первым, приходит последним. Без этого счётчика более старый
// снимок дорисовывался поверх свежего — удалённая строка «воскресала»
// сразу после тоста «Удалено», а кэш оставался отравленным. Рисует только
// тот вызов загрузчика, который стартовал последним.
const _loadSeq = {};

export function _newLoad(name) { _loadSeq[name] = (_loadSeq[name] || 0) + 1; return _loadSeq[name]; }

export function _stale(name, seq) { return _loadSeq[name] !== seq; }

export function showMediaWarnings(text) {
  const box = document.getElementById("media-warnings");
  if (!box) return;
  box.hidden = !text;
  box.innerHTML = text ? `<h3>Загрузка ухудшилась две ночи подряд</h3>
    <div class="media-warning-list">${escapeHtml(text)}</div>
    <p>Тест пока не подтвердил замену. Замок сохранён. Снять его можно в <a href="#/state">«Авторотации»</a>.</p>` : "";
}

// Подписка принадлежит конкретному экрану. У индикаторов и сводки
// один снимок /status, при смене страницы отписка не нужна.
const statusViews = new WeakMap();
export function observeStatus(grid, render) { statusViews.set(grid, render); }

export async function refreshStatus() {
  const grid = document.getElementById("status-grid");
  if (!grid) return;
  const seq = _newLoad("status");
  try {
    const s = await apiGet("/status");
    if (_stale("status", seq)) return;
    renderStatusGrid(s);
    showMediaWarnings(s.mediaWarnings);
  } catch (e) {
    if (_stale("status", seq)) return;
    // ОТКАЗ ЧТЕНИЯ — НЕ ПОВОД ОСТАВИТЬ ЧЕЛОВЕКА БЕЗ ДЕЙСТВИЙ.
    //
    // Здесь рисовалась одна ячейка со словом «Ошибка», а syncServiceButtons
    // в этой ветке не вызывался вовсе — то есть при неизвестном состоянии
    // оставались видны все три кнопки сразу, и «Запустить» уходило на роутер
    // посреди переустановки. Вдобавок для 404/502/503/504 сообщение
    // намеренно пустое (в этот момент отвечает lighttpd, а не наш CGI) —
    // человек видел «Ошибка» и пустоту. Автоповтора у страницы нет: сюда
    // попадали на всё время обновления и до перезагрузки вкладки.
    //
    // Правка была сделана в r-75.7 и потерялась при возврате прежней
    // раскладки — она к раскладке отношения не имеет.
    const why = errHtml(e);
    grid.innerHTML =
      '<div class="status-cell warn">' +
        '<div class="label">Состояние роутера</div>' +
        '<div class="value">Не удалось прочитать</div>' +
      '</div>' +
      '<p class="desc" id="status-why">' + why + '</p>' +
      '<div class="btn-row"><button class="btn" id="status-retry" type="button">Повторить</button></div>';
    const retry = document.getElementById("status-retry");
    if (retry) retry.addEventListener("click", () => {
      retry.disabled = true;
      retry.textContent = "Читаю…";
      refreshStatus();
    });
    // Кнопки сервиса не прячем: когда отвалился именно CGI состояния,
    // «Перезапустить» — ровно то, что помогает. Вердикт при этом честный.
    syncServiceButtons(undefined);
    statusViews.get(grid)?.(null);
  }
}

function renderStatusGrid(s) {
  const grid = document.getElementById("status-grid");
  if (!grid) return;
  const cells = [
    { key: "installed", label: "Установлен", value: s.installed ? "Да" : "Нет", kind: s.installed ? "good" : "bad" },
    { key: "service", label: "Сервис", value: fmtSvc(s.service), kind: s.service === "active" ? "good" : (s.service === "stopped" ? "warn" : "bad") },
    { key: "telegram", label: "Туннель ТГ", value: s.tunnel?.running ? "работает" : "остановлен", kind: s.tunnel?.running ? "good" : "warn" },
    { key: "warp", label: "WARP", value: bool(s.toggles.game_warp), kind: s.toggles.game_warp === "1" ? "good" : "" },
    { key: "auto_update", label: "Автообновление", value: bool(s.toggles.auto_update), kind: s.toggles.auto_update === "1" ? "good" : "warn" },
    // kind вычисляется, а не зашит: плитка с зашитым "" не получала ни иконки,
    // ни цвета и выглядела сломанной рядом с соседями при том же значении
    // «Вкл» (скриншот с роутера 01.09.2026). Семантика как у WARP, а не как у
    // автообновления: выключенный custom.d — законный выбор, а не тревога,
    // поэтому «выкл» остаётся нейтральным, без warn.
    { key: "customd", label: "custom.d", value: bool(s.toggles.customd), kind: s.toggles.customd === "1" ? "good" : "" },
  ];
  if (s.rutracker) {
    const { mode, live, total } = s.rutracker;
    const states = {
      proxy: ["Прокси", "good"],
      direct: ["Напрямую", "good"],
      traffic: ["Через мост", "good"],
      fallback: [s.toggles.category_rkn === "0" ? "Без подмены DNS" : "Стратегии", "warn"],
      checking: ["Проверка", ""],
      legacy: ["Нужно обновить мост", "warn"],
      down: ["Проверка связи", "warn"],
      off: ["Отключён", ""],
      error: ["Ошибка переключения", "bad"],
    };
    const [route, kind] = states[mode] || ["Нет данных", "warn"];
    const count = Number.isInteger(total) && Number.isInteger(live)
      ? " · " + (mode === "proxy" ? "" : "прокси ") + live + "/" + total
      : "";
    cells.push({ key: "rutracker", label: "RuTracker", value: route + count, kind, row: "status-rt" });
  }
  grid.innerHTML = cells.map(c => {
    const icon = statusIcon(c.kind);
    const classes = ["status-cell", c.kind, c.row].filter(Boolean).join(" ");
    return `<div class="${classes}" data-signal="${c.key}"><div class="label">${c.label}</div><div class="value">${icon ? `<span class="status-ico">${icon}</span>` : ""}${escapeHtml(c.value)}</div></div>`;
  }).join("");
  syncServiceButtons(s.service);
  statusViews.get(grid)?.(s);
}

// Скрываем / показываем service-кнопки по реальному состоянию:
// active        → «Перезапустить» + «Остановить»; «Запустить» скрыта
// stopped       → только «Запустить»
// not_installed → все три скрыты (нечего управлять)
//
// Используем style.display а не hidden attribute, потому что
// `.btn { display: inline-block }` переопределяет [hidden] {display:none}
// по специфичности (one-class > attribute).
function syncServiceButtons(svc) {
  const startBtn   = $app.querySelector('[data-svc="start"]');
  const restartBtn = $app.querySelector('[data-svc="restart"]');
  const stopBtn    = $app.querySelector('[data-svc="stop"]');
  if (!startBtn || !restartBtn || !stopBtn) return;
  const show = (el, on) => { el.style.display = on ? "" : "none"; };
  if (svc === "active") {
    show(startBtn, false);
    show(restartBtn, true);
    show(stopBtn, true);
  } else if (svc === "stopped") {
    show(startBtn, true);
    show(restartBtn, false);
    show(stopBtn, false);
  } else if (svc === undefined) {
    show(startBtn, true);
    show(restartBtn, true);
    show(stopBtn, true);
  } else {
    show(startBtn, false);
    show(restartBtn, false);
    show(stopBtn, false);
  }
}

function bool(v) { return v === "1" ? "Вкл" : "Выкл"; }

function fmtSvc(s) {
  return { active: "работает", stopped: "остановлен", not_installed: "не установлен" }[s] || s;
}
