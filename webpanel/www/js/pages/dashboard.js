import { apiGet, apiPost, toastErr } from "../core/api.js";
import { $app, escapeHtml, skeletonBlocks, statusIcon } from "../core/dom.js";
import { refreshStatus } from "../core/loadorder.js";
import { toast } from "../core/toast.js";
import { JOB_FAIL, _updateGlobalUILock, awaitPanelBack, confirmTypedModal, jobOutcome, jobUnresolved, openJobModal, unresolvedMsg } from "../job.js";
import { refreshUpdateBanner } from "./update.js";

export async function renderDashboard() {
  $app.innerHTML = `
    <div class="winter-wish">
      <span class="winter-snow" aria-hidden="true"></span>
      <span class="winter-message"></span>
      <button type="button" class="winter-spark" title="Запустить салют" aria-label="Запустить салют"></button>
    </div>
    <div id="update-banner" hidden></div>
    <h1 class="page-title"><span class="dashboard-heading">Дашборд</span></h1>
    <div id="media-warnings" class="card" role="status" hidden></div>
    <div class="card" id="status-card">
      <h3>Состояние</h3>
      <div class="status-grid" id="status-grid">${skeletonBlocks(7)}</div>
    </div>
    <div class="card">
      <h3>Управление сервисом</h3>
      <p class="desc">Запуск, остановка и перезапуск nfqws2.</p>
      <div class="btn-row">
        <button class="btn btn-primary" data-svc="start" data-target="active">Запустить</button>
        <button class="btn" data-svc="restart" data-target="active">Перезапустить</button>
        <button class="btn btn-danger" data-svc="stop" data-target="stopped">Остановить</button>
      </div>
    </div>
    <!-- Обрыв на 16 КБ живёт отдельной системой: проба линии по опорным
         адресам, карта «сеть → имя», подстановка имени. В ротацию стратегий
         он не входит, поэтому и карточка своя, а не строка в состоянии.
         Строка состояния и под ней кнопка слева, как во всех карточках:
         плитки на всю ширину под три слова — пустое место, кнопка справа —
         единственная в панели; владелец снял и то и другое 11.09.2026. -->
    <div class="card" id="tcp16-card">
      <h3>Обрыв на 16 КБ</h3>
      <p class="desc">
        Сайт открывается, а страница обрывается на первых 16 КБ. Перебор
        стратегий это не лечит: z2k проверяет линию каждую ночь и подбирает
        сетям с обрывом другое имя.
      </p>
      <div class="tcp16-state" id="tcp16-state"><span class="tcp16-dot"></span><span class="tcp16-text">проверяю…</span></div>
      <div class="btn-row">
        <button class="btn btn-primary" id="tcp16-probe-btn">Пробить 16 КБ</button>
      </div>
    </div>
    <details class="card router-tools" id="router-monitor">
      <summary>События роутера</summary>
      <div class="event-toolbar">
        <span data-event-count></span>
        <label class="event-filter"><input type="checkbox"> Только ошибки</label>
      </div>
      <div data-snapshot>Загружаю события…</div>
      <button type="button" class="event-more" aria-expanded="false" hidden></button>
      <details class="maintenance">
        <summary>Обслуживание <span data-pause></span></summary>
        <p class="desc">Пауза пропустит новые задания планировщика, включая самовосстановление и обновления. Уже запущенные задачи продолжат работу.</p>
        <button type="button" class="btn" data-pause-button disabled>Приостановить задания на 30 минут</button>
      </details>
    </details>
    <details class="card router-tools" id="router-backups">
      <summary>Резервные копии настроек Keenetic</summary>
      <p class="desc">Копии Z2K хранятся на роутере. Перед восстановлением сравни состав файлов. Пароли и содержимое файлов здесь не показываются.</p>
      <select aria-label="Локальная копия" disabled></select>
      <div class="btn-row">
        <button class="btn" data-create disabled>Создать копию</button>
        <button class="btn" data-compare disabled>Сравнить</button>
        <button class="btn btn-danger" data-restore disabled>Восстановить</button>
      </div>
      <pre role="status"></pre>
    </details>
    <!-- ОТДЕЛЬНАЯ КАРТОЧКА, А НЕ ЧЕТВЁРТАЯ КНОПКА В РЯДУ ВЫШЕ.
         «Остановить» обратимо и делается каждый день; удаление необратимо и
         делается один раз. В одном ряду они получили бы одинаковый вес и
         отличались бы только подписью — так и промахиваются. -->
    <div class="card card-danger" id="uninstall-card">
      <h3>Удаление z2k</h3>
      <p class="desc">
        Снимает z2k с роутера полностью: сервис, правила обхода, настройки,
        подобранные стратегии, резервные копии и саму эту панель. Остаётся только
        ключ WARP. Отмены нет — вернуть можно только установкой заново.
      </p>
      <div class="btn-row">
        <button class="btn btn-danger" id="uninstall-btn">Удалить z2k</button>
      </div>
    </div>
  `;

  // querySelectorAll().forEach, а не querySelector().addEventListener — тем же
  // приёмом, что и обработчик [data-svc] выше. Пустая выборка просто ничего не
  // делает, а обращение к .addEventListener у null роняет весь рендер
  // страницы: дашборд собирается одной строкой innerHTML, и любой сторонний
  // рендер этой же разметки (тестовый харнесс, будущая подстраница) уронил бы
  // не кнопку, а экран целиком.
  $app.querySelectorAll("#uninstall-btn").forEach(btn => btn.addEventListener("click", async () => {
    const ok = await confirmTypedModal(
      "Удалить z2k с роутера",
      [
        "Будут удалены: служба обхода и её автозапуск, правила iptables, интерфейс WARP, " +
          "настройки, списки доменов, стратегии, резервные копии и журналы. " +
          "Останется только ключ WARP. Чужие программы не затрагиваются.",
        "Вместе с ними исчезнет и эта панель — страница перестанет отвечать " +
          "примерно на середине, и это нормальный конец, а не сбой.",
        "Интернет продолжит работать, но уже без обхода блокировок.",
      ],
      "УДАЛИТЬ",
      "Удалить z2k"
    );
    if (!ok) return;
    let resp;
    try {
      resp = await apiPost("/uninstall", { confirm: "УДАЛИТЬ" });
    } catch (e) {
      toastErr("Не удалось запустить удаление: ", e);
      return;
    }
    openJobModal("Удаление z2k", resp.job, {
      tolerateOutage: true,
      // Панель входит в удаляемое и обратно не поднимется. Без этого флага
      // опрос честно ждал бы её возвращения десять минут и всё это время
      // писал «ждём…» — про сервер, которого больше нет.
      expectGone: true,
    });
  }));

  refreshTcp16();
  $app.querySelectorAll("#tcp16-probe-btn").forEach(btn => btn.addEventListener("click", async () => {
    if (btn.disabled) return;
    btn.disabled = true;
    let resp;
    try {
      resp = await apiPost("/tcp16/probe");
    } catch (e) {
      btn.disabled = false;
      toastErr("Не удалось запустить пробу: ", e);
      return;
    }
    btn.disabled = false;
    openJobModal("Проба линии на обрыв 16 КБ", resp.job, {
      // Если ответ пробы сменил картину, она пересобирает конфиг и
      // перезапускает сервис — короткий обрыв панели тут штатный.
      tolerateOutage: true,
      onDone: (d) => {
        const outcome = jobOutcome(d);
        if (outcome === JOB_FAIL) toast("Проба не завершилась — подробности в журнале выше", "bad");
        // Проба могла перезапустить сервис; дождаться панели, потом читать.
        if (jobUnresolved(outcome)) awaitPanelBack().then(() => { refreshTcp16(); refreshStatus(); });
        else setTimeout(() => { refreshTcp16(); refreshStatus(); }, 500);
      },
    });
  }));

  $app.querySelectorAll("[data-svc]").forEach(btn => {
    btn.addEventListener("click", async () => {
      if (btn.disabled) return;
      const action = btn.dataset.svc;
      const titleByAction = { start: "Запуск сервиса", stop: "Остановка сервиса", restart: "Перезапуск сервиса" };
      const title = titleByAction[action] || ("Действие: " + action);
      // Глобальный лок включается только когда придёт id задачи, а до тех
      // пор кнопка кликабельна: второй клик по «Перезапустить» запускал
      // второй конкурентный S99zapret2 restart.
      btn.disabled = true;
      let resp;
      try {
        resp = await apiPost("/service/" + action);
      } catch (e) {
        btn.disabled = false;
        toastErr("Ошибка запуска: ", e);
        return;
      }
      // Кнопку возвращаем в исходное состояние ДО openJobModal: лок
      // запоминает текущее disabled как «правильное» и после задачи вернул
      // бы её навсегда выключенной.
      btn.disabled = false;
      // Backend теперь async — возвращает {ok, job:<id>}. Открываем
      // модалку с live-логом точно как при auto-update apply. После
      // завершения refreshStatus подтянет grid вверху.
      openJobModal(title, resp.job, {
        // Старт/стоп/рестарт бьют по тому же iptables, через который открыта
        // панель — короткий обрыв здесь штатный, а не отказ команды.
        tolerateOutage: true,
        onDone: (d) => {
          const outcome = jobOutcome(d);
          if (outcome === JOB_FAIL) {
            toast("Команда завершилась с кодом " + d.exit, "bad");
          } else {
            const m = unresolvedMsg(outcome);
            if (m) toast(m, "bad");
          }
          if (jobUnresolved(outcome)) awaitPanelBack().then(() => refreshStatus());
          else setTimeout(refreshStatus, 500);
        },
      });
    });
  });

  $app.querySelectorAll("#router-monitor").forEach(bindMonitor);
  $app.querySelectorAll("#router-backups").forEach(panel => {
    if (document.documentElement.dataset.platform === "openwrt") panel.remove();
    else bindBackups(panel);
  });
  refreshStatus();
  refreshUpdateBanner();
  _updateGlobalUILock();
}

// Карточка «Обрыв на 16 КБ»: одна строка состояния из файлов пробы, а не
// из конфига. Вердикт с давностью, при найденном блоке — сколько сетей и
// имён и доехал ли обход до конфига: расхождение флага и конфига — самая
// частая болезнь механизма, человеку его надо видеть, и красным.
export function tcp16Line(t) {
  const ago = (s) => {
    if (s == null) return "";
    if (s < 3600) return `${Math.max(1, Math.floor(s / 60))} мин назад`;
    if (s < 86400) return `${Math.floor(s / 3600)} ч назад`;
    return `${Math.floor(s / 86400)} дн назад`;
  };
  if (t.running && t.waiting_media) return { text: "В очереди · ждём завершения тестирования стратегий", kind: "" };
  if (t.running) return { text: "проба идёт…", kind: "" };
  // Оборванный прогон: флаг проба ставит в середине работы, поэтому «блок
  // есть, имён 0» без отметки завершения — это не ответ, а убитый прогон.
  // Повтор планировщик заводит сам, в течение десяти минут.
  if (t.stale) {
    return { text: "Прошлая проба оборвалась — повторится в ближайшие минуты", kind: "warn" };
  }
  if (t.measured === "1") {
    // Сколько сетей ИМЕЮТ обход, а не сколько имён в карте: имён бывало
    // больше, чем сетей, и такая строка читалась как ошибка (Марк, 25.10.2026).
    const head = `Блок есть, проверено ${ago(t.age)}: обход есть у ${t.nets_bypassed} сетей из ${t.nets_blocked}`;
    return t.in_config
      ? { text: `${head}, включён`, kind: "warn" }
      : { text: `${head}, но в конфиг не попал`, kind: "bad" };
  }
  if (t.measured === "0") return { text: `Блока нет, проверено ${ago(t.age)}`, kind: "good" };
  return { text: "Линия ещё не проверялась", kind: "" };
}

async function refreshTcp16() {
  const el = document.getElementById("tcp16-state");
  if (!el) return;
  let t;
  try {
    t = await apiGet("/tcp16");
  } catch (e) {
    el.className = "tcp16-state bad";
    el.innerHTML = `<span class="tcp16-dot"></span><span class="tcp16-text">Состояние недоступно</span>`;
    return;
  }
  const line = tcp16Line(t);
  el.className = "tcp16-state" + (line.kind ? " " + line.kind : "");
  el.innerHTML = `<span class="tcp16-dot"></span><span class="tcp16-text">${escapeHtml(line.text)}</span>`;
  const btn = document.getElementById("tcp16-probe-btn");
  if (btn) btn.disabled = !!t.running;
}

export function monitorView(data, errorsOnly) {
  const names = {
    "update-lists": "Обновление списков", "auto-update": "Обновление Z2K",
    "meta-dns-retry": "Повтор обновления DNS", "insta-refresh": "Обновление адресов",
    "warp-games-seed": "Игровые списки WARP", "cleanup-ip-hosts": "Очистка адресов",
    "tcp16-probe": "Проверка линии", "sni-refresh": "Проверка линии", ytimg: "Обновление адресов YouTube",
    media: "Тестирование стратегий", firewall: "Правила firewall", service: "Служба Z2K",
  };
  const states = new Map([
    ["start", ["запуск", "start"]], ["ok", ["успешно", "good"]],
    ["error", ["ошибка", "bad"]], ["repair", ["попытка восстановления", "warn"]],
  ]);
  const days = new Map();
  for (let index = 0; index < data.events.length; index++) {
    const [timestamp, job, result, count] = data.events[index];
    if (errorsOnly && result !== "error") continue;

    const [date, time] = timestamp.split(" ");
    const datetime = `${date}T${time}`;
    const [label, kind] = states.get(result) || [result, ""];
    const marker = result === "start" ? '<path d="m8 5 12 7-12 7z"/>' : '<circle cx="12" cy="12" r="4"/>';
    const icon = statusIcon(kind) || `<svg class="icon" viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2" stroke-linejoin="round" aria-hidden="true">${marker}</svg>`;
    const name = Object.hasOwn(names, job) ? names[job] : job;

    // CGI отдаёт сначала завершение. Склеиваем только соседние одиночные
    // записи одного задания: у повторов нельзя установить пары по времени.
    const earlier = data.events[index + 1];
    let duration = "";
    if ((result === "ok" || result === "error") && count === 1 &&
        earlier && earlier[1] === job && earlier[2] === "start" && earlier[3] === 1) {
      const seconds = (Date.parse(datetime + "Z") - Date.parse(earlier[0].replace(" ", "T") + "Z")) / 1000;
      if (seconds > 0) {
        const elapsed = seconds < 60 ? `${seconds} с` : `${Math.floor(seconds / 60)} мин ${seconds % 60} с`;
        duration = `<span class="router-event-duration">${elapsed}</span>`;
        index++;
      }
    }

    if (!days.has(date)) days.set(date, []);
    days.get(date).push(`<li class="router-event ${kind}">
      <time class="router-event-time" datetime="${escapeHtml(datetime)}">${escapeHtml(time)}</time>
      <span class="router-event-icon">${icon}</span>
      <span class="router-event-name">${escapeHtml(name)}${duration}</span>
      ${count > 1 ? `<span class="router-event-count">×${Number(count)}</span>` : ""}
      <span class="router-event-status">${escapeHtml(label)}</span>
    </li>`);
  }
  if (!days.size) return '<p class="desc">В последних 300 строках журнала нет подходящих событий.</p>';
  return Array.from(days, ([date, rows]) => `<div class="router-event-day">
    <p class="router-event-date"><time datetime="${escapeHtml(date)}">${escapeHtml(date.split("-").reverse().join("."))}</time></p>
    <ul class="router-event-list" role="list">${rows.join("")}</ul>
  </div>`).join("");
}

// /monitor отдаёт события и ресурсы в одном ответе. Панель навигации
// переживает смену страниц, поэтому у неё один таймер на все разделы.
const routerStats = { sidebar: null, visible: false, samples: [], current: null, timer: null, busy: false, posting: false, again: false };

function cpuShare(ticks, delta) {
  return delta > 0 && ticks >= 0 && ticks <= delta ? 100 * ticks / delta : null;
}

function resourceDetails(data, previous) {
  const mb = kb => kb == null ? "—" : kb >= 1048576 ? (kb / 1048576).toFixed(1) + " ГБ" : (kb / 1024).toFixed(1) + " МБ";
  const rows = data.processes.map(proc => {
    const old = previous && previous.processes.find(p => p.pid === proc.pid && p.start === proc.start);
    const cpu = old ? cpuShare(proc.ticks - old.ticks, data.total - previous.total) : null;
    const name = proc.name.startsWith("tg-mtproxy-clie") ? "TG Tunnel" : proc.name;
    return `<div class="resource-process"><span title="${escapeHtml(proc.name)} · PID ${Number(proc.pid)}">${escapeHtml(name)}</span>
      <span>${cpu == null ? "—" : cpu.toFixed(1) + "%"}</span><span>${mb(proc.rss)}</span></div>`;
  });
  return `<div class="resource-breakdown"><div>Доступно RAM <b>${mb(data.available)}</b></div>
    <div>Свободно на диске <b>${mb(data.free)}</b></div>
    <div class="resource-process"><span>Процесс</span><span>CPU</span><span>RSS</span></div>
    ${rows.join("")}</div>`;
}

function resourceGraph(samples) {
  // Одна шкала 0–100% и реальные отсчёты. При первом открытии ещё нет
  // интервала для CPU, поэтому линию до второго замера не рисуем.
  const line = (field, color) => {
    const pts = samples.map((sample, i) => {
      const x = samples.length === 1 ? 195 : 3 + i * 192 / (samples.length - 1);
      return sample[field] == null ? null : [x.toFixed(1), (45 - sample[field] * 0.42).toFixed(1)];
    }).filter(Boolean);
    if (!pts.length) return "";
    const [x,y] = pts[pts.length-1];
    const path = "M" + pts.map(p => p.join(",")).join(" L");
    return `<g class="${color}"><path d="${path} V48 H${pts[0][0]} Z" fill="currentColor" opacity=".08"/>
      <path d="${path}" stroke="currentColor" stroke-width="1.8" stroke-linejoin="round" fill="none"/>
      <circle cx="${x}" cy="${y}" r="2.6" fill="currentColor"/></g>`;
  };
  return `<svg class="resource-graph" aria-hidden="true" viewBox="0 0 198 48" preserveAspectRatio="none">
    <path d="M0 3H198 M0 24H198 M0 45H198" stroke="var(--border)" stroke-dasharray="3 3"/>
    ${line("ram","ram")}${line("cpu","cpu")}</svg>`;
}

function showResources(data) {
  const s = routerStats;
  const prev = s.current;
  const delta = prev ? data.total - prev.total : 0;
  if (delta <= 0) s.samples.length = 0;
  const cpu = prev ? cpuShare(delta - data.idle + prev.idle, delta) : null;
  const ram = cpuShare(data.ram - data.available, data.ram);
  s.samples.push({cpu, ram});
  if (s.samples.length > 30) s.samples.shift();
  s.current = data;
  if (!s.sidebar) return;
  const pct = value => value == null ? "—" : Math.round(value) + "%";
  s.sidebar.querySelector("[data-resources]").innerHTML = `
    <span class="resource-values"><span class="cpu">CPU <b>${pct(cpu)}</b></span><span class="ram">RAM <b>${pct(ram)}</b></span></span>
    ${resourceGraph(s.samples)}`;
  s.sidebar.querySelector("[data-processes]").innerHTML = resourceDetails(data, prev);
}

function drawEvents(panel) {
  const data = routerStats.current;
  if (!data || !panel?.open) return;
  const output = panel.querySelector("[data-snapshot]");
  const html = monitorView(data, panel.querySelector("input").checked);
  if (panel.lastEventHTML !== html) {
    output.innerHTML = html;
    panel.lastEventHTML = html;
    const rows = output.querySelectorAll(".router-event");
    const more = panel.querySelector(".event-more");
    const expanded = more.getAttribute("aria-expanded") === "true";
    rows.forEach((row, i) => { row.hidden = !expanded && i >= 6; });
    output.querySelectorAll(".router-event-day").forEach(day => {
      day.hidden = !day.querySelector(".router-event:not([hidden])");
    });
    more.hidden = rows.length <= 6;
    more.textContent = expanded ? "Свернуть список" : "Показать все (" + rows.length + ")";
    panel.querySelector("[data-event-count]").textContent = "Событий: " + rows.length;
  }
  const button = panel.querySelector("[data-pause-button]");
  panel.querySelector("[data-pause]").textContent = data.pause > 0 ? "· задания на паузе" : "";
  button.textContent = data.pause > 0 ? "Возобновить задания · осталось " + Math.ceil(data.pause / 60) + " мин" : "Приостановить задания на 30 минут";
  button.disabled = routerStats.posting;
}

function wantsMonitor() {
  return !document.hidden && document.body.dataset.page !== "login" &&
    (routerStats.visible || document.getElementById("router-monitor")?.open);
}

async function pollMonitor() {
  const s = routerStats;
  if (s.busy || s.posting) return;
  clearTimeout(s.timer);
  if (!wantsMonitor()) return;
  s.busy = true;
  const abort = new AbortController();
  const timeout = setTimeout(() => abort.abort(), 8000);
  try {
    const data = await apiGet("/monitor", { signal: abort.signal });
    if (!wantsMonitor()) return;
    showResources(data);
    drawEvents(document.getElementById("router-monitor"));
  } catch (e) {
    s.current = null;
    const message = e.name === "AbortError" ? "Роутер не ответил вовремя" : e.message;
    const panel = document.getElementById("router-monitor");
    if (panel?.open) {
      const output = panel.querySelector("[data-snapshot]");
      delete panel.lastEventHTML;
      output.textContent = message;
      panel.querySelector("[data-pause-button]").disabled = true;
      panel.querySelector(".event-more").hidden = true;
      panel.querySelector("[data-event-count]").textContent = "";
    }
    if (s.sidebar) {
      s.sidebar.querySelector("[data-resources]").textContent = "Нет данных";
      s.sidebar.querySelector("[data-processes]").textContent = message;
    }
  } finally {
    clearTimeout(timeout);
    s.busy = false;
    if (wantsMonitor()) s.timer = setTimeout(pollMonitor, s.again ? 0 : s.samples.length === 1 ? 2000 : 10000);
    s.again = false;
  }
}

function initResourceSidebar() {
  const footer = document.querySelector("#nav .nav-external");
  if (!footer || routerStats.sidebar) return;
  const box = document.createElement("details");
  box.className = "resource-sidebar";
  box.innerHTML = `<summary><span class="resource-title">Система
    <svg viewBox="0 0 16 16" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" aria-hidden="true"><path d="m4 6 4 4 4-4"/></svg></span>
    <span data-resources>Собираю данные…</span></summary><div data-processes></div>`;
  footer.before(box);
  routerStats.sidebar = box;
  if (typeof IntersectionObserver !== "undefined") {
    const observer = new IntersectionObserver(entries => {
      routerStats.visible = entries[entries.length - 1].isIntersecting;
      pollMonitor();
    });
    observer.observe(box);
  } else {
    routerStats.visible = true;
    pollMonitor();
  }
  document.addEventListener("visibilitychange", pollMonitor);
}

if (typeof window !== "undefined" && window.addEventListener) {
  window.addEventListener("DOMContentLoaded", initResourceSidebar, {once: true});
}

function bindMonitor(panel) {
  const button = panel.querySelector("[data-pause-button]");
  panel.addEventListener("toggle", () => {
    drawEvents(panel);
    pollMonitor();
  });
  const more = panel.querySelector(".event-more");
  panel.querySelector("input").addEventListener("change", () => {
    more.setAttribute("aria-expanded", "false");
    delete panel.lastEventHTML;
    drawEvents(panel);
  });
  more.addEventListener("click", () => {
    more.setAttribute("aria-expanded", String(more.getAttribute("aria-expanded") !== "true"));
    delete panel.lastEventHTML;
    drawEvents(panel);
  });
  button.addEventListener("click", async () => {
    if (!routerStats.current || button.disabled) return;
    routerStats.posting = true;
    button.disabled = true;
    try {
      await apiPost("/scheduler/pause", { minutes: routerStats.current.pause > 0 ? 0 : 30 });
    } catch (e) { toastErr("Не удалось изменить паузу. ", e); }
    finally {
      routerStats.posting = false;
      if (routerStats.busy) routerStats.again = true;
      else pollMonitor();
    }
  });
}

function bindBackups(panel) {
  const select = panel.querySelector("select");
  const report = panel.querySelector("pre");
  const create = panel.querySelector("[data-create]");
  const compare = panel.querySelector("[data-compare]");
  const restore = panel.querySelector("[data-restore]");
  let busy = false;
  function lock(value) {
    busy = value;
    select.disabled = compare.disabled = value || !select.value;
    create.disabled = value;
    restore.disabled = true;
  }
  async function run(action) {
    if (busy) return;
    lock(true);
    report.textContent = "Проверяю…";
    try {
      if (action === "compare") {
        const result = await apiPost("/backups/compare", { name: select.value });
        report.textContent = result.changes;
        lock(false);
        restore.disabled = false;
        return;
      }
      if (action === "create") {
        await apiPost("/backups/create");
        toast("Резервная копия проверена и сохранена");
      }
      if (action === "restore") {
        const name = select.value;
        const ok = await confirmTypedModal("Восстановить настройки?", [
          name, "Текущие настройки будут сохранены в отдельной копии. Работающая служба перезапустится. Соединение может прерваться.",
        ], "ВОССТАНОВИТЬ", "Восстановить");
        if (ok) {
          await apiPost("/backups/restore", { name, confirm: "restore" });
          toast("Настройки восстановлены");
          refreshStatus();
        }
      }
      const { files } = await apiGet("/backups");
      select.innerHTML = files.map(name => `<option>${escapeHtml(name)}</option>`).join("");
      report.textContent = files.length ? "" : "Копий пока нет.";
    } catch (e) { report.textContent = e.message; }
    lock(false);
  }
  panel.addEventListener("toggle", () => { if (panel.open) run("list"); });
  create.addEventListener("click", () => run("create"));
  compare.addEventListener("click", () => run("compare"));
  restore.addEventListener("click", () => run("restore"));
  select.addEventListener("change", () => { restore.disabled = true; report.textContent = ""; });
}
