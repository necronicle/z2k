import { apiGet, apiPost, errHtml, errMsg, toastErr } from "../core/api.js";
import { $app } from "../core/dom.js";
import { _newLoad, _stale, refreshStatus } from "../core/loadorder.js";
import { toast } from "../core/toast.js";
import { JOB_FAIL, _updateGlobalUILock, confirmModal, jobOutcome, jobUnresolved, openJobModal, setLockAware, unresolvedMsg } from "../job.js";
import { AUTOHOSTLIST_WARNING, TOGGLES_RESTART_SERVICE, resyncToggle } from "./policy.js";

const TOGGLE_DEFS = [
  { key: "category_youtube", name: "YouTube", category: true,
    desc: "YouTube и Googlevideo, включая QUIC." },
  { key: "category_rkn", name: "RKN", category: true,
    desc: "Сайты из списков РКН и автоподбор новых доменов." },
  { key: "category_discord_voice", name: "Discord Voice / STUN", category: true,
    desc: "Голос Discord и STUN, в том числе в звонках других приложений." },
  // Отдельной карточкой под категориями: это не сервис, который можно выбрать, а
  // приём внутри YouTube, и без категории YouTube ему не к чему применяться.
  { key: "gv_preflight", name: "Видео YouTube", video: true,
    desc: "Preflight делает пробное подключение перед обычной стратегией Googlevideo. Если ролики зависают, попробуйте один из режимов WS. В них авторотация для видео по TCP не применяется. Выключите переключатель, чтобы оставить только обычную стратегию.",
    extra: `<div class="t-desc yt-off-note" hidden>Для этого режима включите YouTube.</div>
            <select id="youtube-ws-mode" aria-label="Режим видео YouTube" class="t-sub-select" disabled>
              <option value="preflight">Preflight (по умолчанию)</option>
              <option value="ws-disorder">WS Disorder</option>
              <option value="ws-disorder2">WS Disorder 2</option>
              <option value="ws-fake">WS Fake</option>
            </select>` },
  { key: "yt_quic_off", name: "YouTube без QUIC", video: true,
    desc: "Включите, если видео YouTube подолгу висит на старте. Роутер сразу отказывает YouTube в QUIC, и браузер или приложение без ожидания переходит на обычное соединение, где работает обход видео.",
    extra: '<div class="t-desc yt-off-note" hidden>Недоступно: обход YouTube выключен.</div>' },
  { key: "quic_off", name: "Весь QUIC через TCP",
    desc: "Роутер сразу отказывает в QUIC всем сайтам, и браузеры с приложениями без ожидания переходят на обычное соединение. Для тех, у кого провайдер режет QUIC везде. Сайты из исключений не затрагиваются." },
  // game_warp переехал в собственный раздел «WARP» (renderWarp) вместе с
  // управлением списками адресов — здесь его больше нет.
  { key: "customd", name: "Скрипты custom.d",
    desc: "Дополнительные daemons из init.d/custom.d (50-stun4all, 50-discord-media)." },
  // ТЕКСТ БЫЛ НЕ ПРОСТО НЕЯСНЫМ, А НЕВЕРНЫМ. Здесь стояло «инжекция
  // ФИКСИРОВАННОГО TTL» — ровно наоборот: смысл опции в том, что значение
  // динамическое. И назначением был назван обход обнаружения раздачи, хотя
  // раздача — единственная причина опцию ВЫКЛЮЧИТЬ. Люди сравнивали с README и
  // говорили, что там понятнее; там и было правильно.
  { key: "dynamic_ttl", name: "Динамический TTL",
    desc: "Пакеты-обманки, которыми z2k пробивает блокировку, по умолчанию уходят с одним и тем же счётчиком переходов. У настоящих пакетов с вашего роутера он другой — и по этому расхождению обманку несложно отличить от обычного трафика. Опция подгоняет счётчик под настоящий, и обманка перестаёт выделяться. Выключайте в одном случае: если на роутере включён TTL-fix Keenetic для раздачи мобильного интернета. Там счётчик всё равно переписывает прошивка, наша правка до провода не доживает и только тратит процессор." },
  { key: "autohostlist", name: "Автохостлист",
    desc: "Обычно обходятся только домены из списков. С этой опцией движок сам замечает, что домен не открывается, и добавляет его — найденное попадает в основной список и подхватывается штатно. Плюс: сайты вне списков начинают работать без ручных добавлений. Минус: движок судит по поведению соединения и иногда ошибается, в список может попасть домен, который просто лежал сам по себе. Это смена принципа отбора трафика целиком, поэтому по умолчанию выключено." },
  { key: "media_nightly", name: "Ночные замеры YouTube и Instagram",
    desc: "Роутер проверяет загрузку ночью. После двух ночей ухудшения роутер сравнит стратегии. Если найдёт лучшую, закрепит её. Иначе покажет предупреждение. Ручной запуск доступен в разделе «Стратегии → Тестирование»." },
  // Час не зашит в текст: он настраивается ниже, и описание, называющее
  // «02:00» у человека, выбравшего 05:00, врало бы прямо над селектором.
  { key: "auto_update", name: "Автообновление",
    desc: "Ночью роутер сам проверяет обновления и устанавливает их. Выключите, если хотите обновляться только вручную — кнопка «Обновить» продолжит работать, и панель по-прежнему покажет, что доступна новая версия.",
    extra: `
      <div class="t-sub" id="au-hour-row" hidden>
        <label class="t-sub-label" for="au-hour">Время</label>
        <select class="t-sub-select" id="au-hour" disabled></select>
        <span class="t-sub-note" id="au-hour-note"></span>
      </div>` },
];

// Разброс запуска: z2k-auto-update.sh сдвигает старт на 0..60 минут
// (z2k_host_jitter 3600) — одинаково для конкретного роутера, но по флоту
// врассыпную, иначе тысяча роутеров придёт к GitHub в одну секунду.
const AU_JITTER_MIN = 60;

const PANEL_SESSION_TTLS = new Set(["7200", "43200", "86400", "604800"]);

async function loadPanelSessionTtl() {
  const sel = document.getElementById("panel-session-ttl");
  const note = document.getElementById("panel-session-ttl-note");
  if (!sel) return;
  try {
    const data = await apiGet("/auth/session-ttl");
    if (!sel.isConnected) return;
    const value = String(data && data.seconds);
    sel.value = PANEL_SESSION_TTLS.has(value) ? value : "86400";
    sel.dataset.saved = sel.value;
    sel.disabled = false;
    if (note) note.textContent = "Настройка будет действовать после следующего входа. Текущая сессия сохранит прежний срок.";
    if (!sel.dataset.wired) {
      sel.dataset.wired = "1";
      sel.addEventListener("change", () => savePanelSessionTtl(sel, note));
    }
  } catch (error) {
    if (!sel.isConnected) return;
    sel.disabled = true;
    if (note) note.textContent = "Не удалось прочитать настройку срока сессии.";
    toastErr("Не удалось прочитать срок сессии: ", error);
  }
}

async function savePanelSessionTtl(sel, note) {
  const value = sel.value;
  const previous = sel.dataset.saved || "86400";
  if (!PANEL_SESSION_TTLS.has(value) || value === previous) return;
  sel.disabled = true;
  try {
    await apiPost("/auth/session-ttl", { seconds: value });
    sel.dataset.saved = value;
    if (note) note.textContent = "Срок сохранён и начнёт действовать после следующего входа; текущая сессия завершится по прежнему сроку.";
    toast("Срок сессии изменён");
  } catch (error) {
    sel.value = previous;
    if (note) note.textContent = "Не удалось сохранить срок; оставлено прежнее значение.";
    toastErr("Не удалось сохранить срок сессии: ", error);
  } finally {
    if (sel.isConnected) sel.disabled = false;
  }
}

function auWindowText(hour) {
  const h = Number(hour);
  if (!Number.isInteger(h) || h < 0 || h > 23) return "";
  const end = (h * 60 + AU_JITTER_MIN) % (24 * 60);
  const pad = n => String(n).padStart(2, "0");
  return `обновится между ${pad(h)}:00 и ${pad(Math.floor(end / 60))}:${pad(end % 60)} — разброс, чтобы все роутеры не пришли за обновлением одновременно`;
}

// Выбор времени имеет смысл только при включённом автообновлении, поэтому
// строка следует за тумблером. Живёт отдельной функцией, а не внутри
// обработчика: то же самое делает загрузка состояния и откат неудавшегося
// переключения в toggleClick — иначе строка осталась бы от прошлого ответа.
function auHourSync(box) {
  const row = document.getElementById("au-hour-row");
  if (!row || !box) return;
  row.hidden = !box.checked;
}

// Часы, а не часы с минутами: разброс в час делает минутную точность
// обещанием, которого механизм не даёт.
function wireAuHour(hour, box) {
  const sel = document.getElementById("au-hour");
  const note = document.getElementById("au-hour-note");
  if (!sel) return;
  // children, а не options: список заполняется один раз, а повторный
  // /status приходит на ту же страницу — 24 варианта не должны удваиваться.
  if (!sel.children.length) {
    for (let h = 0; h < 24; h++) {
      const v = String(h).padStart(2, "0");
      const o = document.createElement("option");
      o.value = v;
      o.textContent = `${v}:00`;
      sel.appendChild(o);
    }
  }
  const cur = /^([01][0-9]|2[0-3])$/.test(String(hour || "")) ? String(hour) : "02";
  sel.value = cur;
  // Сохранённое значение держим на самом элементе: с него откатывается
  // выбор, если запись в конфиг не прошла.
  sel.dataset.saved = cur;
  setLockAware(sel, false);
  if (note) note.textContent = auWindowText(cur);
  if (!sel.dataset.wired) {
    sel.dataset.wired = "1";
    sel.addEventListener("change", () => saveAuHour(sel, note));
  }
  auHourSync(box);
}

async function saveAuHour(sel, note) {
  const val = sel.value;
  const prev = sel.dataset.saved || "02";
  if (val === prev) return;
  sel.disabled = true;
  try {
    await apiPost("/update/schedule", { hour: val });
  } catch (e) {
    // Показанный час обязан совпадать с тем, что лежит в конфиге: иначе
    // человек уходит со страницы уверенным, что выбрал время, а ночью
    // сработает старое.
    sel.value = prev;
    if (note) note.textContent = auWindowText(prev);
    toastErr("Не удалось сохранить время: ", e);
    return;
  } finally {
    sel.disabled = false;
  }
  sel.dataset.saved = val;
  if (note) note.textContent = auWindowText(val);
  toast(`Автообновление в ${val}:00`);
}

const TOGGLE_API_NAME = {
  category_youtube: "category-youtube",
  category_rkn: "category-rkn",
  category_discord_voice: "category-discord-voice",
  gv_preflight: "gv-preflight",
  yt_quic_off: "yt-quic-off",
  quic_off: "quic-off",
  customd: "customd",
  dynamic_ttl: "dynamic-ttl",
  media_nightly: "media-nightly",
  auto_update: "auto-update",
  autohostlist: "autohostlist",
};

// Без категории YouTube профилей YouTube нет, и включённый тумблер обещал бы
// то, чего не происходит. Само значение при этом хранится и вернётся вместе с ней.
function syncVideoControls(youtubeOn) {
  for (const key of ["gv_preflight", "yt_quic_off"]) {
    const row = $app.querySelector(`[data-key="${key}"]`);
    if (!row) continue;
    setLockAware(row.querySelector("input"), !youtubeOn);
    const note = row.querySelector(".yt-off-note");
    if (note) note.hidden = youtubeOn;
  }
  const mode = $app.querySelector("#youtube-ws-mode");
  const ws = $app.querySelector('[data-key="gv_preflight"] input');
  if (mode && ws) setLockAware(mode, !youtubeOn || !ws.checked);
}

function toggleRows(defs) {
  return defs.map(t => `
        <div class="toggle-row" data-key="${t.key}">
          <div class="t-text">
            <div class="t-name">${t.name}</div>
            <div class="t-desc">${t.desc}</div>
            ${t.extra || ""}
          </div>
          <label class="switch">
            <input type="checkbox" aria-label="${t.name}" disabled>
            <span class="slider"></span>
          </label>
        </div>
`).join("");
}

export async function renderToggles() {
  const openWrt = document.documentElement.dataset.platform === "openwrt";
  $app.innerHTML = `
    <h1 class="page-title">Режимы</h1>
    <div class="probe-row" style="margin-bottom:14px">
      <input type="search" id="toggles-search" placeholder="Поиск по настройкам"
             autocomplete="off" autocapitalize="none" spellcheck="false">
    </div>
    <div class="card card-compact">
      <div id="toggles-error" hidden></div>
      <h3>Категории обхода</h3>
      <p class="desc">Изменение кратковременно перезапускает работающий обход.</p>
      ${toggleRows(TOGGLE_DEFS.filter(t => t.category))}
    </div>
    <div class="card card-compact">
      ${toggleRows(TOGGLE_DEFS.filter(t => t.video))}
    </div>
    <div class="card">
      <h3>Другие настройки</h3>
      ${toggleRows(TOGGLE_DEFS.filter(t => !t.category && !t.video))}
    </div>
    <div class="card" id="panel-session-ttl-card">
      <h3>Срок входа в веб-панель</h3>
      <label class="field" for="panel-session-ttl">
        <span class="field-label">Запрашивать пароль снова через</span>
        <select class="t-sub-select" id="panel-session-ttl" disabled>
          <option value="7200">2 часа</option>
          <option value="43200">12 часов</option>
          <option value="86400">24 часа</option>
          <option value="604800">7 дней</option>
        </select>
      </label>
      <p class="desc" id="panel-session-ttl-note" role="status" aria-live="polite">Загружаю настройку…</p>
    </div>
    <div class="card">
      <h3>Telegram туннель <span class="tg-state-badge" id="tg-state-badge" hidden></span></h3>
      <p class="desc">Прозрачный mux-прокси к Telegram DC через выделенный VPS-relay.</p>
      <div class="btn-row">
        <button class="btn btn-primary" id="tg-enable">Включить</button>
        <button class="btn btn-danger" id="tg-disable">Отключить</button>
      </div>
    </div>
    <div class="card" id="policy-card">
      <h3>Политика доступа Keenetic</h3>
      <label class="field">
        <span class="field-label">Имя политики</span>
        <input id="policy-name" type="text" placeholder="nfqws"
               inputmode="text" autocomplete="off" autocapitalize="off"
               spellcheck="false" autocorrect="off" maxlength="32">
      </label>
      <div class="policy-status" id="policy-status">
        <span class="policy-status-dot"></span>
        <span class="policy-status-text">Проверка…</span>
      </div>
      <div class="field-label" style="margin-top:14px">Применяется к устройствам</div>
      <div class="segmented" id="policy-mode" role="radiogroup" aria-label="Применяется к устройствам">
        <button type="button" class="seg-btn" data-exclude="0" role="radio" aria-checked="true">Только в политике</button>
        <button type="button" class="seg-btn" data-exclude="1" role="radio" aria-checked="false">Все, кроме политики</button>
      </div>
      <div class="btn-row" style="margin-top:14px;justify-content:space-between;align-items:center">
        <details class="policy-help disclosure">
          <summary>Как создать политику</summary>
          <div class="disclosure-body">
            <div class="how-to">
              <ol class="steps">
                <li>
                  <span class="step-num">1</span>
                  <div class="step-body">
                    <div class="step-title">Откройте раздел приоритетов</div>
                    <div class="step-desc">В админке Keenetic: <b>Интернет → Приоритеты подключений</b>.</div>
                  </div>
                </li>
                <li>
                  <span class="step-num">2</span>
                  <div class="step-body">
                    <div class="step-title">Создайте политику</div>
                    <div class="step-desc">Вкладка <b>«Конфигурация политик»</b> → кнопка <b>«+ Добавить политику»</b>.</div>
                  </div>
                </li>
                <li>
                  <span class="step-num">3</span>
                  <div class="step-body">
                    <div class="step-title">Задайте имя</div>
                    <div class="step-desc">Имя должно <b>точно совпадать</b> с тем, что введено выше — по умолчанию <code>nfqws</code>. Регистр учитывается.</div>
                  </div>
                </li>
                <li>
                  <span class="step-num">4</span>
                  <div class="step-body">
                    <div class="step-title">Выберите подключение</div>
                    <div class="step-desc">В колонке «Подключение» оставьте галки на тех интерфейсах, которыми пользуются эти устройства (обычно ваше текущее подключение к интернету).</div>
                  </div>
                </li>
                <li>
                  <span class="step-num">5</span>
                  <div class="step-body">
                    <div class="step-title">Привяжите устройства</div>
                    <div class="step-desc">Вкладка <b>«Привязка устройств к профилям»</b> → включите <b>«Показать все объекты»</b> → перетащите нужные устройства на созданную политику.</div>
                  </div>
                </li>
                <li>
                  <span class="step-num">6</span>
                  <div class="step-body">
                    <div class="step-title">Примените у нас</div>
                    <div class="step-desc">Вернитесь сюда и нажмите <b>«Сохранить и применить»</b>. Статус выше должен загореться зелёным.</div>
                  </div>
                </li>
              </ol>
              <div class="how-to-note">
                <b>Нет раздела «Приоритеты подключений»?</b><br>
                Установите компонент: <b>Управление → Общие настройки → Изменить набор компонентов</b>, найдите «Приоритеты подключений (PBR)» и установите. После перезагрузки роутера раздел появится в меню «Интернет».
              </div>
            </div>
          </div>
        </details>
        <button class="btn btn-primary" id="policy-save-btn">Сохранить и применить</button>
      </div>
    </div>
  `;

  // Load current state and wire up switches. Шаблон рендерит все свитчи
  // disabled, включаются они только здесь — поэтому упавший /status обязан
  // сказать об этом и дать повтор: иначе страница выглядит нормальной, но
  // не кликается ни один тумблер, и понять это можно только методом тыка.
  const errBox = $app.querySelector("#toggles-error");
  // Джоб завершается через 10-20 секунд, юзер за это время успевает уйти на
  // другую страницу. renderToggles() без проверки молча подменял бы $app
  // содержимым «Режимов», оставив адрес и подсветку меню от чужой страницы.
  // Она же отвечает на вопрос «мы ещё здесь?» для ответов, пришедших после
  // ухода: _stale ловит только более свежую загрузку, но не смену маршрута.
  const onTogglesPage = () => !!document.getElementById("tg-state-badge");

  async function loadTogglesState() {
    const seq = _newLoad("toggles");
    let s;
    try {
      s = await apiGet("/status");
    } catch (e) {
      if (_stale("toggles", seq) || !onTogglesPage()) return;
      if (!errBox) return;
      // Сообщение обещает, что переключатели заблокированы — значит и кнопки
      // туннеля тоже: под ними реальные запуск и останов, а панель сейчас не
      // знает даже, что включено. Свитчи глушим тем же проходом — после
      // удачной загрузки они уже разлочены, и повторный провал оставил бы их
      // живыми под текстом «заблокированы».
      TOGGLE_DEFS.forEach(t => {
        const row = $app.querySelector(`[data-key="${t.key}"]`);
        if (row) setLockAware(row.querySelector("input"), true);
      });
      setLockAware($app.querySelector("#tg-enable"), true);
      setLockAware($app.querySelector("#tg-disable"), true);
      // Селектор времени — тот же класс: не зная состояния, панель не знает
      // и текущего часа, а запись вслепую затёрла бы выбранный.
      setLockAware($app.querySelector("#au-hour"), true);
      setLockAware($app.querySelector("#youtube-ws-mode"), true);
      errBox.hidden = false;
      errBox.innerHTML = `
        <p class="desc" style="color:var(--bad)">Не удалось прочитать состояние: ${errHtml(e)}.
           Переключатели заблокированы — панель не знает, что сейчас включено.</p>
        <div class="btn-row" style="margin-bottom:10px">
          <button class="btn btn-primary" id="toggles-retry">Повторить</button>
        </div>`;
      const retry = $app.querySelector("#toggles-retry");
      if (retry) retry.addEventListener("click", () => {
        retry.disabled = true;
        retry.textContent = "Читаю…";
        loadTogglesState();
      });
      return;
    }
    if (_stale("toggles", seq)) return;
    // /status мог вернуться уже после ухода со страницы: $app очищен, ни
    // одного из этих элементов больше нет, и обращение к badge.hidden роняло
    // весь остаток renderToggles — вместе с привязкой кнопок туннеля,
    // секцией политики и глобальным локом.
    const badge = $app.querySelector("#tg-state-badge");
    if (!badge) return;
    if (errBox) { errBox.hidden = true; errBox.innerHTML = ""; }
    // Чекбокс автообновления ловим здесь же: строка с временем ходит за ним,
    // и искать его вторым, другим селектором — способ однажды поехать врозь.
    let auBox = null;
    TOGGLE_DEFS.forEach(t => {
      const row = $app.querySelector(`[data-key="${t.key}"]`);
      if (!row) return;
      const box = row.querySelector("input");
      if (t.key === "auto_update") auBox = box;
      box.checked = s.toggles[t.key] === "1";
      setLockAware(box, false);
      // Повторная загрузка не должна вешать второй обработчик: два POST'а
      // на один клик — два конкурентных рестарта сервиса.
      if (!box.dataset.wired) {
        box.dataset.wired = "1";
        box.addEventListener("change", () => {
          // Строку времени показываем сразу по клику, не дожидаясь конца
          // джоба: ответ придёт через десяток секунд, а тумблер уже стоит
          // в новом положении — расхождение выглядело бы как залипание.
          if (t.key === "auto_update") auHourSync(box);
          toggleClick(t.key, box);
        });
      }
    });
    wireAuHour(s.toggles && s.toggles.au_hour, auBox);
    const wsMode = $app.querySelector("#youtube-ws-mode");
    if (wsMode) {
      wsMode.value = s.toggles.youtube_ws_mode || "preflight";
      wsMode.onchange = async () => {
        const value = wsMode.value;
        if (value === s.toggles.youtube_ws_mode) return;
        setLockAware(wsMode, true);
        try {
          const result = await apiPost("/youtube/ws-mode", { value });
          openJobModal("Меняю режим видео YouTube", result.job, {
            tolerateOutage: true,
            onDone: (data) => {
              const outcome = jobOutcome(data);
              if (outcome === JOB_FAIL) toast("Не удалось применить режим видео YouTube", "bad");
              else if (jobUnresolved(outcome)) toast(unresolvedMsg(outcome), "bad");
              if (wsMode.isConnected) loadTogglesState();
            },
          });
        } catch (e) {
          wsMode.value = s.toggles.youtube_ws_mode || "preflight";
          toastErr("Не удалось сохранить режим видео YouTube. ", e);
          if (wsMode.isConnected) loadTogglesState();
        }
      };
    }
    syncVideoControls(s.toggles.category_youtube === "1");
    // TG-tunnel state pill + button enable/disable matching reality.
    const tgRunning = s.tunnel && s.tunnel.running === true;
    badge.hidden = false;
    badge.textContent = tgRunning ? "Включён" : "Остановлен";
    badge.className = "tg-state-badge " + (tgRunning ? "tg-state-on" : "tg-state-off");
    const enableBtn = $app.querySelector("#tg-enable");
    const disableBtn = $app.querySelector("#tg-disable");
    setLockAware(enableBtn, tgRunning);
    setLockAware(disableBtn, !tgRunning);
    if (enableBtn) enableBtn.title = tgRunning ? "Туннель уже запущен" : "";
    if (disableBtn) disableBtn.title = tgRunning ? "" : "Туннель уже остановлен";
  }
  if (openWrt) {
    $app.querySelector("#panel-session-ttl-card").remove();
    $app.querySelector("#policy-card").remove();
    $app.querySelector('[data-key="customd"]')?.remove();
  }
  await loadTogglesState();
  // Пока читался /status, юзер мог уйти — вешать обработчики уже некуда, а
  // querySelector вернёт null и уронит остаток функции.
  if (!onTogglesPage()) return;
  if (!openWrt) loadPanelSessionTtl();

  async function tgAction(action, title) {
    const btns = [$app.querySelector("#tg-enable"), $app.querySelector("#tg-disable")];
    const wasDisabled = btns.map(b => b && b.disabled);
    const restoreBtns = () => btns.forEach((b, i) => { if (b) b.disabled = wasDisabled[i]; });
    // Глобальный лок включится только с приходом id задачи; до тех пор обе
    // кнопки кликабельны, и второй клик поднимал второй tunnel_enable.
    btns.forEach(b => { if (b) b.disabled = true; });
    let resp;
    try {
      resp = await apiPost("/tunnel/" + action);
    } catch (e) {
      restoreBtns();
      toastErr("Ошибка: ", e);
      return;
    }
    const expectRunning = (action === "enable");
    // Wait until tunnel state actually matches what we asked for — init
    // script может тратить 1-2 сек на cleanup iptables / conntrack
    // после stop, и /status в это время ещё видит daemon alive. Без
    // polling renderToggles из onDone подхватывает stale=true state,
    // и badge показывает «ВКЛЮЧЁН» через секунду после клика
    // «Отключить» — юзер думает что не сработало.
    async function pollTgState() {
      const deadline = Date.now() + 10000;
      while (Date.now() < deadline) {
        try {
          const s = await apiGet("/status");
          if (s.tunnel && s.tunnel.running === expectRunning) return true;
        } catch (e) {
          // network blip — продолжим
        }
        await new Promise(r => { setTimeout(r, 500); });
      }
      return false;
    }

    // Backend returns either {ok:true,job:<id>} (async, new) or
    // {ok:true} (sync, old). Если есть job — открываем модалку с
    // live-логом; иначе toast + re-render toggles страницы.
    if (resp && resp.job) {
      // Исходное состояние возвращаем ДО openJobModal: лок запоминает
      // текущее disabled как «правильное» и вернул бы кнопку выключенной.
      restoreBtns();
      openJobModal(title, resp.job, {
        onDone: async () => {
          await pollTgState();
          if (onTogglesPage()) loadTogglesState();
        },
      });
    } else {
      toast(title + " — готово");
      await pollTgState();
      if (onTogglesPage()) loadTogglesState();
      else restoreBtns();
    }
  }
  $app.querySelector("#tg-enable").addEventListener("click", () => tgAction("enable", "Запуск Telegram туннеля"));
  $app.querySelector("#tg-disable").addEventListener("click", () => tgAction("disable", "Остановка Telegram туннеля"));

  const searchInput = $app.querySelector("#toggles-search");
  if (searchInput) {
    searchInput.addEventListener("input", () => {
      const q = searchInput.value.trim().toLowerCase();
      $app.querySelectorAll(".toggle-row[data-key]").forEach(row => {
        const text = (row.textContent || "").toLowerCase();
        row.hidden = q.length > 0 && !text.includes(q);
      });
    });
  }

  if (openWrt) return;
  // ----- Policy access section -----
  const nameInput = $app.querySelector("#policy-name");
  const statusEl  = $app.querySelector("#policy-status");
  const segGroup  = $app.querySelector("#policy-mode");
  const saveBtn   = $app.querySelector("#policy-save-btn");
  // ПРАВИЛО ЗДЕСЬ ОБЯЗАНО СОВПАДАТЬ С СЕРВЕРНЫМ, И РАНЬШЕ НЕ СОВПАДАЛО.
  //
  // Стояло /^[A-Za-z0-9_-]{0,32}$/ — то есть латиница и всё. На сервере это
  // давно исправлено: политики Keenetic люди называют по-русски и с пробелами
  // («Незарегистрированные клиенты», «Через ВПН»), и обработчик их принимает.
  // А форма отбивала такое имя ДО отправки, поэтому серверная правка выглядела
  // сделанной, но пользователю по-прежнему было нельзя.
  //
  // Запрещаем ровно то же, что и сервер, и ровно по тем же причинам:
  //   " $ ` \ ;  — ломают `. config`, куда имя попадает через set_flag;
  //   '            — set_flag экранирует апостроф как '\'', а обратно это не
  //                  разворачивается: имя портится навсегда при первой же
  //                  перегенерации конфига;
  //   |            — policy_status отдаёт «name=%s|exclude=%s», и на чтении
  //                  назад имя срезалось бы по разделителю;
  //   перевод строки — по той же причине, что и всё выше.
  const NAME_BAD_RE = /["$`\\;'|\n\r]/;
  // Длина в СИМВОЛАХ, а не в кодовых единицах: '…'.length считает UTF-16, и
  // на суррогатных парах цифра разошлась бы с серверной, где считаются
  // символы UTF-8. Пустая строка валидна: сервер по ней выключает фильтр.
  const nameLen = (v) => Array.from(v).length;
  const nameOk  = (v) => !NAME_BAD_RE.test(v) && nameLen(v) <= 32;
  const NAME_HINT = "Имя политики: до 32 символов, нельзя \" $ ` \\ ; \u0027 |";

  function setPolicyStatus(state, text) {
    // state: good | warn | muted | error
    statusEl.dataset.state = state;
    statusEl.querySelector(".policy-status-text").textContent = text;
  }
  function setPolicyMode(exclude) {
    segGroup.querySelectorAll(".seg-btn").forEach(b => {
      const on = b.dataset.exclude === String(exclude);
      b.classList.toggle("seg-on", on);
      b.setAttribute("aria-checked", String(on));
    });
  }
  async function loadPolicyStatus() {
    const seq = _newLoad("policy");
    try {
      const d = await apiGet("/policy/status");
      if (_stale("policy", seq)) return;
      nameInput.value = d.name || "";
      setPolicyMode(d.exclude === "1" ? 1 : 0);
      if (!d.name) {
        setPolicyStatus("muted", "Поле пусто — фильтр выключен");
      } else if (d.exists === 1 || d.exists === true) {
        setPolicyStatus("good", `Политика «${d.name}» найдена в Keenetic`);
      } else {
        setPolicyStatus("warn", `Политика «${d.name}» не найдена — фильтр игнорируется, обрабатывается весь трафик`);
      }
    } catch (e) {
      if (_stale("policy", seq)) return;
      setPolicyStatus("error", "Ошибка: " + errMsg(e));
    }
  }
  loadPolicyStatus();

  // Validate + (опционально) повторный status check на blur
  nameInput.addEventListener("blur", () => {
    const v = nameInput.value.trim();
    if (!nameOk(v)) {
      setPolicyStatus("error", NAME_HINT);
      return;
    }
    if (!v) {
      setPolicyStatus("muted", "Поле пусто — нажмите «Сохранить и применить», чтобы выключить фильтр");
    }
  });

  segGroup.addEventListener("click", (e) => {
    const btn = e.target.closest(".seg-btn");
    if (!btn) return;
    setPolicyMode(parseInt(btn.dataset.exclude, 10));
  });

  saveBtn.addEventListener("click", async () => {
    if (saveBtn.disabled) return;
    const v = nameInput.value.trim();
    if (!nameOk(v)) {
      toast(NAME_HINT, "bad");
      nameInput.focus();
      return;
    }
    const exclude = segGroup.querySelector(".seg-btn.seg-on")?.dataset.exclude || "0";
    // Кнопка не входит в глобальный лок, а под ней рестарт сервиса: без
    // этого второй клик в окне ожидания ответа запускал вторую задачу.
    saveBtn.disabled = true;
    let resp;
    try {
      resp = await apiPost("/policy/save", { name: v, exclude });
    } catch (e) {
      saveBtn.disabled = false;
      toastErr("Ошибка: ", e);
      return;
    }
    if (resp && resp.job) {
      openJobModal("Применение политики доступа", resp.job, {
        onDone: () => { saveBtn.disabled = false; setTimeout(loadPolicyStatus, 500); }
      });
    } else {
      saveBtn.disabled = false;
      toast("Применено");
      loadPolicyStatus();
    }
  });

  // Если уже бежит job (юзер пришёл с другой вкладки) — сразу заблочить
  // только что отрендеренные switches/buttons. Без этого глобал-лок
  // применился бы к старым DOM-элементам которых на этой странице нет.
  _updateGlobalUILock();
}

async function toggleClick(key, box) {
  const sw = box.closest(".switch");
  const wanted = box.checked ? "1" : "0";
  if (key === "autohostlist" && wanted === "1") {
    // Тумблер блокируем на время вопроса. Подложка модалки перехватывает
    // мышь, но не клавиатуру: без этого Tab уводил фокус из модалки обратно
    // на чекбокс, пробел давал второй change, и запрос уходил на бэкенд мимо
    // подтверждения — в итоге в конфиге было включено, а галочка снята.
    box.disabled = true;
    const go = await confirmModal("Включить автохостлист?", AUTOHOSTLIST_WARNING,
                                  "Включать", "Не включать");
    // Пока висел вопрос, страницу могла перерисовать чужая фоновая задача
    // (например завершившийся туннель зовёт renderToggles): тогда наш box
    // уже отцеплен от документа, и запись в него ничего не покажет. Ответ
    // при этом остаётся в силе — состояние подтянет следующий /status.
    if (typeof document.body.contains === "function" && !document.body.contains(box)) return;
    box.disabled = false;
    if (!go) {
      // Событие change уже переставило чекбокс — возвращаем его сами.
      box.checked = false;
      return;
    }
  }
  sw.classList.add("loading");
  box.disabled = true; // блок UI до завершения, не даём кликать ещё
  const restarts = TOGGLES_RESTART_SERVICE[key] === 1;
  const verb = wanted === "1" ? "Включаю" : "Отключаю";
  const niceName = {
    category_youtube: "YouTube",
    category_rkn: "RKN",
    category_discord_voice: "Discord Voice / STUN",
    gv_preflight: "Видео YouTube",
    yt_quic_off: "YouTube без QUIC",
    quic_off: "весь QUIC через TCP",
    customd: "custom.d",
    dynamic_ttl: "Динамический TTL",
    media_nightly: "ночные замеры",
    auto_update: "Автообновление",
    autohostlist: "Автохостлист",
  }[key] || key;

  let resp;
  try {
    resp = await apiPost("/toggle/" + TOGGLE_API_NAME[key], { value: wanted });
  } catch (e) {
    box.checked = !box.checked; // revert
    box.disabled = false;
    sw.classList.remove("loading");
    toastErr("Ошибка: ", e);
    return;
  }
  // Backend async — открываем модалку с live-логом. Состояние switch'а
  // (loading + disabled) держится до onDone — если юзер закрыл модалку
  // раньше, badge в углу позволит снова открыть, а UI блокировка не
  // даст думать что переключение уже применилось.
  openJobModal(verb + " " + niceName, resp.job, {
    // Рестарт nfqws2 перетряхивает iptables на канале, по которому открыта
    // сама панель: обрыв на десятки секунд здесь норма, и обрывать опрос
    // через пять секунд значит объявить провалом штатный ход операции.
    tolerateOutage: restarts,
    onDone: (d) => {
      sw.classList.remove("loading");
      box.disabled = false;
      const outcome = jobOutcome(d);
      if (outcome === JOB_FAIL) {
        // Toggle failed — revert checkbox чтобы UI отражал реальное
        // состояние (старое значение сохранилось в config).
        box.checked = !box.checked;
        toast("Не получилось — вернул как было", "bad");
      } else if (jobUnresolved(outcome)) {
        // Итог неизвестен: в конфиге ничего не откатывалось, поэтому не
        // трогаем чекбокс и не обещаем, что вернули как было.
        const m = unresolvedMsg(outcome);
        if (m) toast(m, "bad");
        resyncToggle(key, box);
      } else {
        toast(wanted === "1" ? "Включено" : "Выключено");
      }
      // Чекбокс мог вернуться в прежнее положение (провал или resync) —
      // строка с временем обязана поехать за ним.
      if (key === "auto_update") auHourSync(box);
      if (key === "category_youtube" || key === "gv_preflight") {
        const yt = $app.querySelector('[data-key="category_youtube"] input');
        if (yt) syncVideoControls(yt.checked);
      }
      if (restarts && !jobUnresolved(outcome)) setTimeout(refreshStatus, 500);
    },
  });
}
