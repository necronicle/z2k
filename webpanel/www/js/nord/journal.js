import { icon, renderIcons } from "./icons.js";
import { roll } from "./fold.js";
const $ = (s) => document.querySelector(s);
const tray = $("#activity"),
  panel = $("#log-view"),
  last = $("#last-job"),
  announce = $("#job-announce");
const actors = new WeakMap(),
  active = new Set();
let recent = null,
  opened = null;
const verdict = {
  running: ["Выполняется", "pulse"],
  ok: ["Готово", "check"],
  fail: ["Ошибка", "error"],
  busy: ["Обновление уже идёт", "info"],
  replaced: ["Выбор изменился", "info"],
  gone: ["Нет результата", "info"],
  offline: ["Нет связи", "info"],
};
const jobName = (j) =>
  j.status === "running"
    ? j.title
    : j.title
        .replace(/^(Включаю|Отключаю|Выключаю) /, "")
        .replace(/^Меняю режим видео /, "Режим видео ")
        .replace(/^Проверяю серверы имён$/, "Проверка серверов имён")
        .replace(/^Устанавливаю WARP$/, "Установка WARP")
        .replace(/^Удаляю WARP$/, "Удаление WARP")
        .replace(/^Перерегистрирую устройство$/, "Перерегистрация устройства")
        .replace(/^Применяю ключ /, "Ключ ");
const hint = (button, label) => {
  button.title = label;
  button.setAttribute("aria-label", label);
};
const setTail = (node, text, force = false) => {
  if (node.textContent === text && !force) return;
  const follow = force || node.scrollHeight - node.clientHeight - node.scrollTop < 15;
  node.textContent = text;
  if (follow) node.scrollTop = node.scrollHeight;
};
function sync() {
  const shown = [...active].filter((j) => j.card.isConnected);
  tray.hidden = !shown.length;
  document.documentElement.toggleAttribute("data-activity", !!shown.length);
  last.hidden = !recent;
  if (recent) {
    const t = shown.find((j) => j.status === "running") || recent;
    last.dataset.stage = t.status;
    hint(last, "Открыть журнал · " + jobName(t));
    last.onclick = () => reveal(t);
  }
  shown.forEach((j, i) => {
    const first = i === shown.length - 1;
    j.dismiss.id = first ? "job-close" : "job-close-" + j.serial;
    j.preview.id = first ? "job-log" : "job-log-" + j.serial;
    j.card.classList.toggle("secondary", !first);
  });
}
function remove(j) {
  if (j.status === "running") return;
  clearTimeout(j.timer);
  active.delete(j);
  const el = j.card;
  const focused = el.contains(document.activeElement);
  el.remove();
  sync();
  if (focused && !panel.open && j.via === "key") last.focus({ preventScroll: true });
}
function postpone(j) {
  clearTimeout(j.timer);
  if (!["ok", "replaced"].includes(j.status) || !active.has(j)) return;
  j.timer = setTimeout(() => {
    if (
      (matchMedia("(hover: hover)").matches && j.card.matches(":hover")) ||
      j.card.matches(":has(:focus-visible)") ||
      opened === j
    ) {
      postpone(j);
      return;
    }
    remove(j);
  }, 5200);
}
function decorate(j, target) {
  const [message, symbol] = verdict[j.status];
  if (target.dataset.stage !== j.status) {
    target.dataset.stage = j.status;
    target.querySelector(".job-state").textContent = j.summary || message;
    target.querySelector(".job-symbol").innerHTML = icon(symbol);
    renderIcons(target);
  }
}
function fillPanel(j, first = false) {
  if (j !== opened) return;
  decorate(j, panel);
  panel.querySelector(".job-state").textContent = j.summary || verdict[j.status][0];
  panel.querySelector("#log-title").textContent = jobName(j);
  const warning = panel.querySelector(".job-notice");
  warning.hidden = !j.warning;
  warning.textContent = j.warning;
  setTail(panel.querySelector("pre"), j.text, first);
}
function reveal(j) {
  opened = j;
  if (!panel.hasChildNodes()) {
    panel.innerHTML =
      '<div class="log-panel-head"><div class="job-symbol"></div><div><span class="job-state"></span><h2 id="log-title"></h2></div><button id="shut-log" type="button" aria-label="Закрыть журнал" autofocus>' +
      icon("x") +
      "</button></div>" +
      '<p class="job-notice" hidden></p><pre class="log" id="full-job-log" tabindex="0" aria-label="Журнал операции"></pre>';
    renderIcons(panel);
    $("#shut-log").onclick = () => panel.close();
    panel.addEventListener("close", () => {
      if (panel.open) return;
      document.documentElement.classList.remove("in-log");
      if (opened) postpone(opened);
      opened = null;
    });
    panel.onclick = (e) => {
      if (e.target === panel) {
        const b = panel.getBoundingClientRect();
        if (e.clientX < b.left || e.clientX > b.right || e.clientY < b.top || e.clientY > b.bottom) panel.close();
      }
    };
  }
  if (!panel.open) {
    panel.showModal();
    document.documentElement.classList.add("in-log");
  }
  fillPanel(j, true);
}
function combineFeedback(j) {
  // Only consume the matching short receipt issued by this synchronous onDone.
  const stack = $("#toast-stack"),
    before = stack.lastElementChild;
  queueMicrotask(() => {
    const result = stack.lastElementChild;
    if (!result || before === result || !active.has(j) || (j.status !== "ok" && j.status !== "fail")) return;
    const short = result.textContent.trim();
    if (!short || short.length > 42 || /[\n\r]/.test(short)) return;
    const failed = j.status === "fail";
    if (!result.classList.contains("toast-" + (failed ? "bad" : "ok"))) return;
    if (failed && !/вернул как было/.test(short)) return;
    result.remove();
    const label = failed ? "Ошибка. Вернули как было" : short;
    j.summary = label;
    if (opened === j) panel.querySelector(".job-state").textContent = label;
    if (j.card.isConnected) j.card.querySelector(".job-state").textContent = label;
    announce.textContent = jobName(j) + ". " + label + ".";
  });
}
function paint(j) {
  const [message] = verdict[j.status];
  const fresh = j.card.dataset.stage !== j.status;
  decorate(j, j.card);
  j.heading.textContent = jobName(j);
  hint(j.launch, "Открыть журнал · " + jobName(j));
  if (fresh) {
    const end = j.status === "running" ? "Скрыть" : j.status === "ok" ? "Готово" : "Закрыть";
    j.dismiss.innerHTML = icon(j.status === "running" ? "down" : "x") + end;
    hint(j.dismiss, j.status === "running" ? "Свернуть журнал" : "Закрыть уведомление");
    renderIcons(j.dismiss);
    announce.textContent = jobName(j) + ". " + message + ".";
  }
  j.note.hidden = !j.warning;
  j.note.textContent = j.warning;
  setTail(j.preview, j.text);
  fillPanel(j);
}
let serial = 0;
export function watchJob(title, state, outcome, showLog = false) {
  if (actors.has(state)) {
    if (showLog) reveal(actors.get(state));
    return;
  }
  for (const j of [...active]) if (["ok", "replaced"].includes(j.status) && opened !== j) remove(j);
  const card = document.createElement("section");
  card.className = "job-pop";
  card.innerHTML =
    '<div class="pop-title"><button class="log-open" type="button" aria-haspopup="dialog"><span class="job-symbol"></span>' +
    '<span class="pop-caption"><strong></strong><span class="job-state"></span></span><span class="show-log">Журнал ' +
    icon("chevron") +
    "</span></button>" +
    '<button class="log-dismiss" type="button"></button></div><div class="mini-log"><p class="job-notice" hidden></p><pre class="log" tabindex="0" aria-label="Журнал операции"></pre></div><div class="job-line"></div>';
  const j = {
    serial: ++serial,
    title,
    card,
    warning: state.opts.warning || "",
    status: "running",
    text: state.lastLog,
    timer: 0,
    via: null,
    note: card.querySelector(".job-notice"),
    launch: card.querySelector(".log-open"),
    heading: card.querySelector("strong"),
    dismiss: card.querySelector(".log-dismiss"),
    preview: card.querySelector("pre"),
  };
  actors.set(state, j);
  active.add(j);
  recent = j;
  renderIcons(card);
  j.launch.onclick = () => reveal(j);
  j.dismiss.onclick = (e) => {
    j.via = e.detail === 0 ? "key" : "touch";
    if (j.status === "running") {
      const mini = j.preview.parentElement,
        showing = mini.offsetHeight > 0;
      card.classList.add("compact", "folded");
      if (showing) {
        mini.hidden = true;
        roll(mini);
      }
      j.launch.focus({ preventScroll: true });
    } else remove(j);
  };
  tray.appendChild(card);
  sync();
  paint(j);
  if (showLog) reveal(j);
  const onTick = (log, done, data) => {
    j.text = String(log || "");
    if (done) {
      state.attachers.delete(onTick);
      const end = outcome(data);
      j.status = Object.hasOwn(verdict, end) ? end : "gone";
      if (j.status === "fail" && j.text.includes("lock held by pid=")) j.status = "busy";
      if (state.opts.lockGroup === "warp" && data?.exit === 3) j.status = "replaced";
      j.card.classList.remove("folded");
      if (j.status !== "ok") {
        j.card.classList.remove("compact");
        const mini = j.preview.parentElement;
        if (mini.hidden) {
          mini.hidden = false;
          if (mini.getClientRects().length) roll(mini);
        }
      }
      postpone(j);
      combineFeedback(j);
    }
    paint(j);
    if (done) sync();
  };
  if (state.stopped) onTick(state.lastLog, true, state.lastData);
  else state.attachers.add(onTick);
}
