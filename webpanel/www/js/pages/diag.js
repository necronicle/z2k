import { strategiesShell } from "./strategies.js";
import { apiGet, apiGetText, apiPost, apiPostText, errHtml, errMsg, isRefusal, setUnauthorizedHandler, toastErr } from "../core/api.js";
import { showLoginScreen } from "../core/auth.js";
import { copyToClipboard } from "../core/clipboard.js";
import { $app, escapeHtml, skeletonLines } from "../core/dom.js";
import { _newLoad, _stale, showMediaWarnings } from "../core/loadorder.js";
import { JOB_FAIL, awaitPanelBack, jobOutcome, jobUnresolved, openJobModal, unresolvedMsg } from "../job.js";
import { toast } from "../core/toast.js";

// ЭКРАН ВХОДА.
//
// Показывается не «когда мы решили», а когда бекенд прислал needauth: только
// он знает, включён ли пароль и жива ли сессия. Страница про это не гадает.
//
// Экран заменяет собой всё, а не всплывает поверх: под ним нет ничего, что
// человек мог бы сделать без входа, и полупрозрачная модалка над пустым
// интерфейсом только создавала бы вид, будто данные уже загружены.
// Признак «форма уже на экране» — ПРОВЕРКА DOM, а не переменная.
//
// С булевой переменной форма исчезала навсегда: она ставилась один раз, а
// роутер страницы при любой смене адреса безусловно затирает $app. После
// первого же перехода по меню человек оставался с пустыми скелетонами и без
// единого поля для пароля — то самое состояние, из которого нет выхода.
// DOM врать не может: нет поля — рисуем заново.
// Регистрация рядом с самим экраном, а не в общем запуске: при выносе входа
// в отдельный файл связка обязана уехать вместе с ним, иначе транспорт
// молча останется с пустым обработчиком и форма перестанет появляться.
setUnauthorizedHandler((msg) => showLoginScreen(msg));

// ПРОВЕРКА ДОМЕНА — аналог пункта [Y] терминального меню.
//
// Отчёт приходит текстом от z2k-detect. Разбираем его на поля и рисуем
// стадиями, а не вываливаем как есть: человеку нужно увидеть, ГДЕ оборвалось,
// а не читать четыре строки подряд. Полный текст остаётся под спойлером —
// его пересылают в чат, и он должен быть дословным.
//
// Формат вывода наш собственный и закреплён тестом; если он поедет, разбор
// отдаст пустые стадии, а текст покажется целиком — деградация мягкая.
function parseProbeReport(text) {
  const out = { stages: [], ips: "", code: "", reason: "", verdict: "", advice: "", latency: "" };
  for (const line of String(text || "").split("\n")) {
    let m;
    if ((m = line.match(/^Probe:\s+(.*?)\s+\((\d+)ms\)/))) {
      out.latency = m[2];
      for (const part of m[1].trim().split(/\s+/)) {
        const kv = part.split("=");
        if (kv.length === 2) out.stages.push({ name: kv[0], state: kv[1] });
      }
    } else if ((m = line.match(/^IPs:\s+(.*)$/)))     out.ips = m[1].trim();
    else if ((m = line.match(/^Code:\s+(.*)$/)))      out.code = m[1].trim();
    else if ((m = line.match(/^Reason:\s+(.*)$/)))    out.reason = m[1].trim();
    else if ((m = line.match(/^Verdict:\s+(.*)$/)))   out.verdict = m[1].trim();
    else if (out.verdict && /^\s+→/.test(line))       out.advice += (out.advice ? " " : "") + line.trim().replace(/^→\s*/, "");
  }
  return out;
}

// «HOT» и «IGNORE» — внутренние ярлыки классификатора. Человеку они не
// говорят ничего, а цвет плашки передаёт ровно то же самое. В полном отчёте
// ниже они остаются дословно: его пересылают в чат, и там ярлык нужен.
function verdictText(v) {
  const t = String(v).replace(/^(HOT|IGNORE|WARM|COLD)\s*—\s*/, "").trim();
  return t ? t.charAt(0).toUpperCase() + t.slice(1) : v;
}

function renderProbeReport(text) {
  const r = parseProbeReport(text);
  // Вердикт красим по смыслу: HOT — блокируют, это ожидаемо и не «ошибка
  // панели»; всё остальное значит, что до DPI дело не дошло.
  const hot = /^HOT/.test(r.verdict);
  const chips = r.stages.map(st => {
    const cls = st.state === "ok" ? "good" : (st.state === "skip" ? "muted" : "bad");
    return `<span class="probe-stage ${cls}">${escapeHtml(st.name)}<b>${escapeHtml(st.state)}</b></span>`;
  }).join("");
  return `
    <div class="probe-report">
      <div class="probe-stages">${chips}${r.latency ? `<span class="probe-lat">${escapeHtml(r.latency)} мс</span>` : ""}</div>
      ${r.ips ? `<div class="probe-line"><span>Адреса</span><code>${escapeHtml(r.ips)}</code></div>` : ""}
      ${r.reason ? `<div class="probe-line"><span>Причина</span><code>${escapeHtml(r.reason)}</code></div>` : ""}
      ${r.verdict ? `<div class="probe-verdict ${hot ? "hot" : "calm"}">${escapeHtml(verdictText(r.verdict))}</div>` : ""}
      ${r.advice ? `<p class="desc">${escapeHtml(r.advice)}</p>` : ""}
      <details class="probe-raw">
        <summary>Полный отчёт</summary>
        <pre class="log">${escapeHtml(text)}</pre>
      </details>
    </div>`;
}

function wireDomainProbe() {
  const input = document.getElementById("probe-domain");
  const btn = document.getElementById("probe-run");
  const box = document.getElementById("probe-result");
  if (!input || !btn || !box) return;

  const run = async () => {
    const domain = input.value.trim().replace(/^https?:\/\//i, "").replace(/\/.*$/, "");
    if (!domain) { input.focus(); return; }
    btn.disabled = true;
    const label = btn.textContent;
    btn.textContent = "Проверяю…";
    box.innerHTML = `<div class="probe-report"><span class="skel-text">${skeletonLines(3)}</span></div>`;
    try {
      const d = await apiPost("/diag/probe", { domain: domain });
      box.innerHTML = renderProbeReport(d.report || "");
    } catch (e) {
      // Причину показываем как есть: её пишет бекенд человеческим текстом
      // (недопустимые символы, модуль не установлен, не уложились в 20 с).
      box.innerHTML = `<div class="probe-report"><div class="probe-verdict hot">${errHtml(e)}</div></div>`;
    }
    btn.disabled = false;
    btn.textContent = label;
  };

  btn.addEventListener("click", run);
  input.addEventListener("keydown", (e) => { if (e.key === "Enter") { e.preventDefault(); run(); } });
}

export function renderTesting() {
  $app.innerHTML = strategiesShell("testing", `
    <div id="media-warnings" class="card" role="status" hidden></div>
    <form id="media-form" class="card">
      <h3>Что проверить?</h3>
      <div class="media-options">
        <label><input type="radio" name="media-mode" id="media-all" checked> YouTube и Instagram</label>
        <label><input type="radio" name="media-mode" id="media-one"> Один домен</label>
      </div>
      <div id="media-field" hidden>
        <input type="text" id="media-domain" aria-label="Домен" placeholder="meduza.io" maxlength="253" autocapitalize="none" spellcheck="false">
      </div>
      <p class="desc" id="media-hint"></p>
      <button type="submit" class="btn btn-primary" id="media-run" disabled>Запустить тест</button>
    </form>
    <div class="card" id="media-report">
      <div class="row-between">
        <h3 id="media-status" role="status">Получаем результаты…</h3>
        <span id="media-time"></span>
      </div>
      <div id="media-progress" hidden role="progressbar" aria-label="Общий ход тестирования"><i></i></div>
      <div id="media-groups"></div>
      <details id="media-details">
        <summary>Подробные результаты</summary>
        <pre class="log" id="media-output"></pre>
      </details>
    </div>`);
  mediaPanel();
}

function mediaPanel() {
  const groups = document.getElementById("media-groups");
  const time = document.getElementById("media-time");
  const details = document.getElementById("media-details");
  const output = document.getElementById("media-output");
  const button = document.getElementById("media-run");
  const status = document.getElementById("media-status");
  const bar = document.getElementById("media-progress");
  const one = document.getElementById("media-one");
  const all = document.getElementById("media-all");
  const field = document.getElementById("media-field");
  const domain = document.getElementById("media-domain");
  const hint = document.getElementById("media-hint");
  function explain() {
    field.hidden = !one.checked;
    domain.required = one.checked;
    const base = domain.value.trim().toLowerCase().replace(/[.]$/, "").split(".").slice(-2).join(".");
    hint.textContent = one.checked
      ? "Укажите домен из списков обработки. Проверяем только его главную страницу по HTTPS. Для " + (base || "домена") + " и поддоменов действует общий выбор. Замок перейдёт только к лучшей стратегии. В ночное расписание адрес не добавится."
      : "Тестер закрепит стратегии для сайтов, превью, видео и CDN. Снять замок можно в «Авторотации». Для видео по TCP каждый финалист загружает до 32 МиБ частями по 8 МиБ. Тест заменит стратегию под замком только при подтверждённом улучшении.";
  }
  one.onchange = all.onchange = domain.oninput = explain;
  explain();
  const names = {site:"YouTube", preview:"Превью", video:"Видео", instagram:"Instagram и i.instagram.com", api:"Мобильный API"};
  function title(id) {
    const kind = id.replace(/(-v6)?(-quic)?$/, "");
    return (names[kind] || kind.replace(/^domain:[^:]+:/, "")) + (id.includes("-v6") ? " IPv6" : " IPv4") + (id.endsWith("-quic") ? " HTTP/3" : " TCP");
  }
  const labels = {
    excluded:"домен в исключениях", unlisted:"домен вне списков обработки. Добавьте его в раздел «Доп. домены»",
    "pinned-ok":"проверена, замок сохранён", "pinned-retry":"загрузка ухудшилась, повтор следующей ночью",
    "pinned-alert":"ухудшение две ночи подряд, замок сохранён", "pinned-unknown":"нет данных для оценки, замок сохранён",
    deferred:"отложено до следующей ночи", healthy:"работает, сохранена стратегия", paused:"пауза из-за нагрузки", resumed:"проверено ранее, стратегия", limited:"ответ мобильного API не подтверждён", "pending-resource":"ожидает контрольный ресурс", "no-confirmed-pair":"нет подтверждённой пары",
    "skip-ipv6":"пропущено · нет IPv6-адреса", "connect":"не установлено TCP-соединение", bind:"занят локальный порт",
    "no-address":"нет подходящего адреса", "no-mobile-address":"нет адреса i.instagram.com",
    unavailable:"нет данных", unconfirmed:"движок не подтвердил стратегию",
    retained:"стратегия осталась закреплённой", incomplete:"замеры не завершены", frozen:"закреплено, тест пропущен", custom:"свой профиль",
    disabled:"отключено", applied:"применена стратегия", measured:"только измерение",
    changed:"настройки изменились", "key-conflict":"разные ключи ротатора",
    "check-failed":"контрольная загрузка не прошла", "manual-or-unavailable":"ручной адрес или нет кандидатов",
    "restore-skipped":"откат пропущен, проверьте настройки", "restore-ip-failed":"ошибка возврата IP",
  };
  function groupRows(records) {
    if (!records.size) return "";
    const head = '<div class="media-row media-head"><span>Адрес</span><span>Стратегия</span><span>Успешные замеры</span><span>Время</span><span>Скорость</span></div>';
    const body = Array.from(records, ([id, rec]) => {
      const [host, family, protocol] = title(id).split(" ").slice(-3);
      const label = {site:"youtube.com",preview:"i.ytimg.com",video:"googlevideo.com",instagram:"instagram.com"}[id.replace(/(-v6)?(-quic)?$/, "")] || host;
      const detail = escapeHtml(family + " · " + protocol);
      const first = `<div><b>${escapeHtml(label)}</b><small>${detail}</small></div>`;
      const state = rec.state;
      const measured = rec.measure;
      const strategy = ["applied","retained","frozen","resumed","healthy"].includes(state) || state.startsWith("pinned-") ? "№" + escapeHtml(rec.key) : "—";
      const desc = ["confirmed","improved"].includes(state) ? "ожидает подтверждения" : labels[state] || state;
      const selection = `<div><b>${strategy}</b><small>${escapeHtml(state === "applied" ? (rec.pinned ? "закреплена" : "применена") : desc)}</small></div>`;
      if (!measured || state !== "applied") {
        return `<div class="media-row">${first}<div class="media-note">${strategy === "—" ? "" : strategy + " · "}${escapeHtml(desc)}</div></div>`;
      }
      const [tries, passed, ms, rate] = measured.map(Number);
      return `<div class="media-row">${first}${selection}
        <div class="media-ratio"><progress aria-label="Успешные замеры" max="${tries}" value="${passed}"></progress>${passed} из ${tries}</div>
        <div>${ms} мс</div><div>${rate} КиБ/с</div></div>`;
    });
    return head + body.join("");
  }
  let running = false;
  let timer;
  let statusVersion = 0;
  let retryDelay = 1000;
  let retryStatus = false;

  function scheduleRefresh(delay) {
    if (output.isConnected) timer = setTimeout(refresh, delay);
  }

  async function refresh() {
    if (!output.isConnected) return;
    const version = statusVersion;
    try {
      const data = await apiGet("/diag/media");
      if (!output.isConnected || version !== statusVersion) return;
      showMediaWarnings(data.mediaWarnings);
      running = data.running;
      button.disabled = false;
      one.disabled = all.disabled = domain.disabled = running;
      button.textContent = running ? "Остановить" : "Запустить тест";
      const lines = [];
      const records = new Map();
      time.textContent = "";
      let percent = running ? data.percent : null;
      let summary = data.result ? "Проверка прервана" : "Первая проверка пройдёт ночью";
      if (running) {
        const [target, strategy, total, round, , done] = data.progress.trim().split(" ");
        summary = target === "waiting-tcp16" ? "В очереди · ждём завершения проверки 16 КБ" : "Подготовка проверки…";
        if (target && +total > 0) {
          if (round === "3") {
            summary = title(target) + " · длинная загрузка · стратегия №" + strategy;
          } else if (+round > 0) {
            summary = title(target) + " · проверяем финалистов · повтор " + round + " из 2";
          } else if (+done > 0) {
            summary = title(target) + " · проверено " + done + " из " + total + " · стратегия №" + strategy;
          } else {
            summary = title(target) + " · " + (round === "apply" ? "контроль после применения" : "проверяем соединение");
          }
        }
      }
      for (const line of data.result.split("\n")) {
        if (!line) continue;
        const [name, state, key, winner, ip, tries, passed, bytes, ms, rate,, old] = line.split(" ");
        if (/^[pr]-/.test(name) || name === "end") {
          time.textContent = (name === "end" ? "Завершено " : "Начало ") + new Date(Number(state)*1000).toLocaleString("ru-RU", {day:"numeric",month:"short",hour:"2-digit",minute:"2-digit"});
          if (name === "end" && !running) {
            summary = key === "1" ? "Часть проверок отложена" : "Проверка завершена";
            if (key === "0") percent = 100;
          }
          lines.push((name === "end" ? (key === "1" ? "Часть проверок отложена" : "Завершено") : name) + " · " + new Date(Number(state)*1000).toLocaleString());
        } else if (name === "stopped") {
          if (!running) summary = "Проверка остановлена";
          lines.push("Остановлено");
        }
        else {
          if (!/^api(-|$)/.test(name)) {
            const record = records.get(name) || {};
            record.state = state;
            record.key = key;
            record.pinned = state === "applied" && winner === "frozen";
            if (["confirmed","improved"].includes(state)) record.measure = [tries, passed, ms, rate];
            records.set(name, record);
          }
          const service = title(name);
          if (line.includes(" previous ") && line.split(" ")[10]?.includes("=")) {
            const causes = {connect:"нет соединения",bind:"порт занят",timeout:"таймаут",transport:"сбой передачи",unconfirmed:"нет подтверждения",content:"неожиданный ответ",read:"ошибка чтения",mobile:"мобильный хост",setup:"подготовка",version:"версия протокола"};
            const reasons = line.split(" ")[10].split(",").map(code => "TLS " + code.replace(/[a-z]+/g,k=>causes[k] || k).replaceAll("/", " · ").replace("+"," + ").replace("="," × "));
            lines.push(service + " · " + reasons.join(", "));
          }
          if (["confirmed","improved"].includes(state)) {
            lines.push(service + " · №" + (old === "0" || old === "-" ? "нет записи" : old) + " → №" + winner + " · " + ip,
              (/^(site|preview|video)(-v6)?$/.test(name) || /^domain:(yt|gv)_tcp:/.test(name) ? "TLS 1.2 и 1.3" : "TLS 1.3") + " · до " + ms + " мс · " + rate + " КиБ/с · успешных замеров " + passed + "/" + tries + " · " + Math.round(bytes/1024) + " КиБ");
          } else lines.push(service + " · " + (state === "applied" && winner === "frozen" ? "закреплена стратегия" : labels[state] || state) + (state.startsWith("pinned-") || state === "healthy" || state === "applied" || state === "resumed" || state === "retained" || state === "frozen" ? " №" + key : ""));
        }
      }
      bar.hidden = !running && percent == null;
      if (percent == null) bar.removeAttribute("aria-valuenow");
      else {
        bar.setAttribute("aria-valuenow", percent);
        bar.style.setProperty("--pct", percent + "%");
        if (running) {
          summary = percent + "% · " + summary;
          if (data.remaining > 0) time.textContent = "Осталось " + (data.remaining < 60 ? "меньше минуты" : "≈ " + Math.ceil(data.remaining/60) + " мин");
        }
      }
      groups.innerHTML = groupRows(records);
      details.hidden = !lines.length;
      status.textContent = summary;
      output.textContent = lines.join("\n") || "Проверка ещё не запускалась.";
      retryDelay = 1000;
      retryStatus = false;
      if (running) scheduleRefresh(3000);
    } catch (e) {
      if (!output.isConnected || version !== statusVersion) return;
      status.textContent = errMsg(e);
      if (!isRefusal(e)) {
        scheduleRefresh(retryDelay);
        retryDelay = Math.min(8000, retryDelay * 2);
      } else if (button.disabled) {
        retryStatus = true;
        button.textContent = "Повторить чтение";
        button.disabled = false;
      }
    }
  }
  document.getElementById("media-form").onsubmit = async event => {
    event.preventDefault();
    if (!output.isConnected || button.disabled) return;
    if (retryStatus) {
      button.disabled = true;
      await refresh();
      return;
    }
    const host = domain.value.trim().toLowerCase();
    if (!running && one.checked && !host) {
      domain.focus();
      return;
    }
    button.disabled = true;
    // Снимок до команды больше не может менять состояние кнопки и опроса.
    statusVersion++;
    clearTimeout(timer);
    retryDelay = 1000;
    try {
      const action = running ? "stop" : one.checked ? "domain" : "start";
      await apiPost("/diag/media/" + action, action === "domain" ? {domain:host} : {});
    } catch (e) {
      if (output.isConnected) toastErr("Тестирование. ", e);
    }
    scheduleRefresh(800);
  };
  refresh();
}

export async function renderDiag() {
  $app.innerHTML = `
    <h1 class="page-title">Диагностика</h1>

    <!-- Проверка домена стоит ПЕРВОЙ, до общей сводки, и это не про красоту.
         Сюда приходят с вопросом «почему не открывается вот этот сайт», а не
         «покажите снимок системы». Сводка — для пересылки в чат, проверка —
         для ответа здесь и сейчас. -->
    <div class="card">
      <h3>Проверка домена</h3>
      <p class="desc">
        Одна проба конкретного адреса мимо обхода: видно, на какой стадии всё
        обрывается — имя не резолвится, соединение не устанавливается, TLS
        рвут, — и блокирует ли его DPI. Ничего не меняет и никуда не
        записывает.
      </p>
      <div class="probe-row">
        <input type="text" id="probe-domain" placeholder="например, rutracker.org"
               autocomplete="off" autocapitalize="none" spellcheck="false">
        <button class="btn btn-primary" id="probe-run">Проверить</button>
      </div>
      <div id="probe-result"></div>
    </div>

    <!-- Проверка DNS идёт следом за проверкой домена: оба отвечают на «почему
         не открывается», только эта — про слой имён. Сводка ниже, она для
         пересылки в чат, а не для чтения здесь. -->
    <div class="card">
      <div class="row-between">
        <div>
          <h3>Проверка DNS</h3>
          <p class="desc">
            Проверяем три пути к каждому серверу: <b>обычный DNS</b> (порт 53,
            без шифрования), <b>DoH</b> (внутри HTTPS) и <b>DoT</b> (внутри TLS,
            порт 853). Быстрый
            ответ ещё не значит правдивый: перехваченный запрос возвращается
            быстрее всех, потому что отвечает не тот, кого спросили. Ничего не
            меняет, занимает около минуты.
          </p>
        </div>
        <button class="btn btn-primary" id="dns-run">Проверить</button>
      </div>
      <div id="dns-result"></div>
      <div class="dns-own">
        <label for="dns-own-text">Свои серверы</label>
        <textarea id="dns-own-text" spellcheck="false" autocapitalize="none"
                  placeholder="1.1.1.2&#10;https://dns.example.org/dns-query&#10;dot:dns.example.org"></textarea>
        <p class="desc" style="margin:6px 0 10px">
          По одному в строке: адрес для обычного DNS, ссылка для DoH или dot:имя для DoT.
          Проверяются вместе с остальными.
        </p>
        <button class="btn" id="dns-own-save">Сохранить</button>
      </div>
    </div>

    <div class="card">
      <h3>Сводка z2k-diag</h3>
      <p class="desc">
        Снимок всего, что мы обычно спрашиваем при траблшутинге: что именно не
        так, версия, архитектура, сервис, iptables, состояние диска и памяти,
        модули прошивки, резолв, туннель, выбранные стратегии и ошибки из всех
        логов. Когда что-то не работает — пришли это в чат проекта.
        <b>«Скачать файл»</b> даёт полный отчёт с логами: его отправляют
        вложением, потому что в одно сообщение он не помещается.
      </p>
      <div class="btn-row" style="margin-bottom:10px">
        <button class="btn" id="diag-refresh">Обновить</button>
        <button class="btn" id="diag-copy">Копировать</button>
        <button class="btn btn-primary" id="diag-download">Скачать файл</button>
      </div>
      <pre class="log" id="diag-output"><span class="skel-text">${skeletonLines(10)}</span></pre>
    </div>
  `;
  document.getElementById("dns-run").addEventListener("click", dnsRun);
  document.getElementById("dns-own-save").addEventListener("click", dnsOwnSave);
  loadDnsLast();

  document.getElementById("diag-refresh").addEventListener("click", loadDiag);
  document.getElementById("diag-copy").addEventListener("click", () => {
    // Пока на месте скелет, копировать нечего: кнопка отдавала пустую строку и
    // рапортовала «Скопировано». Человек вставлял пустоту в чат поддержки и был
    // уверен, что отправил отчёт.
    const out = document.getElementById("diag-output");
    if (out.querySelector(".skel-text") || !out.textContent.trim()) return;
    copyToClipboard(out.textContent);
  });
  document.getElementById("diag-download").addEventListener("click", diagDownload);
  wireDomainProbe();
  loadDiag();
}

// Fetched rather than linked: a plain <a href> is a navigation and cannot
// carry X-Z2K-Panel, so on a browser too old for Sec-Fetch-Site the download
// would come back 403. Same blob trick as warpExport.
async function diagDownload(ev) {
  const btn = ev.currentTarget;
  const label = btn.textContent;
  btn.disabled = true;
  btn.textContent = "Готовим…";
  try {
    const text = await apiGetText("/diag/download");
    const stamp = new Date().toISOString().slice(0, 16).replace(/[-:]/g, "").replace("T", "-");
    const blob = new Blob([text], { type: "text/plain;charset=utf-8" });
    const url = URL.createObjectURL(blob);
    const a = document.createElement("a");
    a.href = url;
    a.download = `z2k-diag-${stamp}.txt`;
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 1000);
  } catch (e) {
    toastErr("Не удалось скачать отчёт: ", e);
  } finally {
    btn.disabled = false;
    btn.textContent = label;
  }
}

async function loadDiag() {
  const el = document.getElementById("diag-output");
  if (!el) return;
  const seq = _newLoad("diag");
  el.innerHTML = `<span class="skel-text">${skeletonLines(10)}</span>`;
  try {
    const d = await apiGet("/diag");
    if (_stale("diag", seq)) return;
    el.textContent = d.diag || "(пусто)";
  } catch (e) {
    if (_stale("diag", seq)) return;
    el.textContent = "Ошибка: " + errMsg(e);
  }
}


// ---- проверка DNS -----------------------------------------------------------
//
// Раскладка «сначала вывод»: крупная строка о том, что происходит, под ней три
// группы — работают / подменяют / молчат. Человек приходит сюда с вопросом
// «что мне делать», а не «покажи таблицу»; цифры доступны, но не первыми.

// ГРУППИРУЕМ ПО ПУТИ, А НЕ ПО СЕРВЕРУ.
//
// Сначала группы были «доходят целыми / ответы подменяются», то есть про
// сервер, а состояние в строке — про путь. Quad9 с подменённым обычным ответом
// и целым DoH попадал в «доходят целыми», и заголовок спорил с собственным
// содержимым: «доходят целыми» напротив «ответ подменён».
//
// Спорить нечему, когда группа и строка говорят об одном. Путь — это и есть
// то, что проверяется и что человек меняет: обычный DNS отравлен, шифрованный
// цел, и вывод «включите DoH» читается прямо из структуры, а не из сносок.

const DNS_STATE = {
  works: { cls: "good", label: "признаков подмены нет" },
  spoof: { cls: "bad", label: "ответ подменён" },
  // «Умный» DNS отдаёт свои прокси вместо адресов сайтов.
  proxy: { cls: "bad", label: "свой прокси вместо сайта" },
  // Порт 53 завёрнут (роутером или кем-то на пути): отвечает не этот сервер,
  // и оценивать его ответ бессмысленно — иначе вся таблица ходила бы вслед за
  // DNS самого роутера.
  hijack: { cls: "warn", label: "перехвачено на пути" },
  mismatch: { cls: "warn", label: "ответы расходятся" },
  unknown: { cls: "warn", label: "недостаточно данных" },
  unverified: { cls: "warn", label: "TLS не проверен" },
  limited: { cls: "warn", label: "TLS проверен, только контрольный запрос" },
  silent: { cls: "warn", label: "нет ответа или ошибка транспорта" },
};

function dnsPathGroup(title, sub, list, openIt) {
  if (!list.length) return "";
  const bad = list.filter(x => x.state === "spoof" || x.state === "proxy").length;
  const mute = list.filter(x => x.state === "silent").length;
  const ok = list.filter(x => x.state === "works").length;
  const uncertain = list.filter(x => ["mismatch", "unknown", "unverified", "limited"].includes(x.state)).length;
  const hijacked = list.filter(x => x.state === "hijack").length;

  // Состояние группы — по её содержимому: если целых нет вовсе, путь мёртв.
  const cls = bad ? "bad" : (uncertain || hijacked || mute || !ok) ? "warn" : "good";
  const tally = [
    ok ? `${ok} без признаков подмены` : "",
    bad ? `${bad} подменено` : "",
    mute ? `${mute} без ответа` : "",
    uncertain ? `${uncertain} требуют уточнения` : "",
    hijacked ? `${hijacked} перехвачено` : "",
  ].filter(Boolean).join(" · ");

  const rows = list.map(x => {
    const st = DNS_STATE[x.state] || DNS_STATE.silent;
    const ms = x.ms != null ? ` <span class="dns-metric">${x.ms} мс</span>` : "";
    const tag = x.current ? ` <span class="dns-cur">используется сейчас</span>` : "";
    // Отдельная пометка об ответе без A для видео.
    // Снаружи это выглядит как «интернет есть, а видео не открывается», и по
    // состоянию пути такое не видно — путь-то в порядке.
    const yt = x.yt === "empty" ? ` <span class="dns-yt">нет адреса для youtube.com</span>` : "";
    return `<li>
      <span>${escapeHtml(x.name)}${tag}${yt}</span>
      <span class="dns-state dns-${st.cls}">${st.label}${ms}</span>
    </li>`;
  }).join("");

  return `
    <details class="dns-group"${openIt ? " open" : ""}>
      <summary>
        <span class="dns-path">${escapeHtml(title)}</span>
        <span class="dns-count">${escapeHtml(sub)}</span>
        <span class="dns-tally dns-${cls}">${escapeHtml(tally)}</span>
      </summary>
      <ul>${rows}</ul>
    </details>`;
}

function renderDnsResult(d) {
  const host = document.getElementById("dns-result");
  if (!host) return;
  if (!d) {
    host.innerHTML = `<p class="desc" style="margin-top:12px">Проверка ещё не запускалась.</p>`;
    return;
  }
  const srv = d.servers || [];
  // У обычного DNS время появилось: его печатает dig, если он установлен
  // (пакет bind-dig, ставится отдельно). Нет dig — приходит null, и строка
  // выглядит как раньше, без числа. Своими руками UDP-запрос с роутера не
  // послать, а время nslookup врёт на порядок: он делает обратный запрос на
  // каждый адрес ответа.
  const plain = srv.filter(s => s.udp !== "none").map(s => ({ name: s.name, state: s.udp, ms: s.udp_ms, current: s.current, yt: s.yt }));
  const doh = srv.filter(s => s.doh !== "none").map(s => ({ name: s.name, state: s.doh, ms: s.doh_ms, current: s.current, yt: s.yt }));
  // У DoT время ЕСТЬ: счётчик опросов с шагом 10 мс меряет полный обмен —
  // TCP, TLS и сам запрос. Раньше здесь стоял null, потому что я счёл
  // измерение невозможным; невозможен был только посекундный опрос.
  const dot = srv.filter(s => s.dot !== "none").map(s => ({ name: s.name, state: s.dot, ms: s.dot_ms, current: s.current, yt: s.yt }));

  // Сводного блока здесь БОЛЬШЕ НЕТ, и это снятие, а не пропажа.
  //
  // Он повторял то, что и так стоит в заголовках групп: сколько путей целы,
  // сколько подменено. Свой резолвер помечен прямо в строке, ютуб — ярлыком у
  // имени. Единственный факт, которого больше нигде не было, — адрес заглушки;
  // он переехал в подпись группы обычного DNS, где и объясняет её состояние.
  const who = "на пути к серверам (место не установлено)";
  const stubTail = d.stub ? ` · заглушка ${escapeHtml(d.stub)}` : "";
  const stubNote = (d.intercept ? `обнаружен перехват порта 53 ${who}` : "порт 53, без шифрования") + stubTail;
  host.innerHTML = `
    ${dnsPathGroup("Обычный DNS", stubNote, plain, false)}
    ${dnsPathGroup("Шифрованный DoH", "запрос внутри HTTPS", doh, false)}
    ${dnsPathGroup("Шифрованный DoT", "TLS, порт 853; проверяется только контрольный запрос", dot, false)}`;
}

async function loadDnsLast() {
  const seq = _newLoad("dnsCheck");
  let d;
  try {
    d = await apiGet("/dns/check");
  } catch (e) {
    return;
  }
  if (_stale("dnsCheck", seq)) return;
  const ta = document.getElementById("dns-own-text");
  if (ta && typeof d.own === "string") ta.value = d.own;
  renderDnsResult(d.result);
}

async function dnsRun() {
  const btn = document.getElementById("dns-run");
  btn.disabled = true;
  let resp;
  try {
    resp = await apiPost("/dns/check", {});
  } catch (e) {
    btn.disabled = false;
    toastErr("Не удалось запустить проверку: ", e);
    return;
  }
  openJobModal("Проверяю серверы имён", resp.job, {
    onDone: (d) => {
      btn.disabled = false;
      const outcome = jobOutcome(d);
      if (outcome === JOB_FAIL) toast("Проверка не прошла — причина в логе выше", "bad");
      else if (jobUnresolved(outcome)) {
        const m = unresolvedMsg(outcome);
        if (m) toast(m, "bad");
        awaitPanelBack().then(() => loadDnsLast());
        return;
      }
      loadDnsLast();
    },
  });
}

async function dnsOwnSave() {
  const btn = document.getElementById("dns-own-save");
  const ta = document.getElementById("dns-own-text");
  btn.disabled = true;
  try {
    const r = await apiPostText("/dns/own", ta.value);
    toast("Сохранено");
    if (r && r.saved) {
      const dropped = /dropped=(\d+)/.exec(r.saved);
      if (dropped && dropped[1] !== "0") toast(`Строк отброшено: ${dropped[1]} — не адрес, не ссылка и не dot:имя`, "bad");
    }
  } catch (e) {
    toastErr("Не сохранилось: ", e);
  } finally {
    btn.disabled = false;
  }
}
