#!/bin/sh
# Отдельная песочница для общей границы CGI → браузер и паузы планировщика.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
tmp=$(mktemp -d) || exit 1
trap 'rm -rf "$tmp"' EXIT
export Z2K_SCHED_LOG="$tmp/log" Z2K_SCHED_PAUSE="$tmp/pause" ZAPRET2_DIR="$tmp"
export HTTP_HOST=192.168.1.1 HTTP_X_Z2K_PANEL=1
cgi() {
    printf '%s' "$3" | REQUEST_METHOD="$1" PATH_INFO="$2" CONTENT_LENGTH="${#3}" \
        "${Z2K_TEST_SH:-sh}" "$ROOT/webpanel/cgi/api.sh"
}
fail() { echo "[FAIL] $1"; exit 1; }
cgi POST /scheduler/pause minutes=1 | grep -q '^Status: 400' || fail "неизвестный интервал принят"
[ ! -e "$Z2K_SCHED_PAUSE" ] || fail "ошибка изменила паузу"
cgi POST /scheduler/pause minutes=30 | grep -q '^Status: 200' || fail "пауза не включилась"
[ -s "$Z2K_SCHED_PAUSE" ] || fail "нет срока паузы"
echo '[PASS] ограниченная пауза'
cat > "$Z2K_SCHED_LOG" <<'LOG'
[2026-12-13 03:00:00] fire ytimg: SECRET
[2026-12-13 03:00:05] done ytimg (exit 0)
[2026-12-14 04:00:00] fire update-lists: SECRET
[2026-12-14 04:00:01] done update-lists (exit 1)
[2026-12-14 04:00:10] done update-lists (exit 1)
[2026-12-14 04:00:10] done SECRET (exit 0)
2026-12-14 04:02:00 nfq-selfheal: SECRET -> start_fw (re-apply)
LOG
cgi GET /monitor '' | tr -d '\r' | sed '1,/^$/d' > "$tmp/data"
if grep -q SECRET "$tmp/data"; then fail "утечка журнала"; fi
grep -q '"update-lists","error",2' "$tmp/data" || fail "потерян повтор ошибки"
echo '[PASS] лента без содержимого команд'
cgi POST /scheduler/pause minutes=0 | grep -q '^Status: 200' || fail "пауза не снята"
[ ! -e "$Z2K_SCHED_PAUSE" ] || fail "остался файл паузы"
echo '[PASS] возобновление'
if command -v node >/dev/null 2>&1; then
    node --input-type=module - "$ROOT/webpanel/www/js/pages/dashboard.js" "$tmp/data" <<'JS' || fail "отображение монитора"
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { runInNewContext } from "node:vm";

// Модули панели рассчитаны на браузер. В Node 18 без type:module
// загружаем их так же, как в остальных проверках через vm.
const dashboardFile = process.argv[2];
const read = file => readFileSync(file, "utf8").replace(/^import .*;\n/gm, "").replace(/^export /gm, "");
const dom = read(resolve(dirname(dashboardFile), "../core/dom.js"));
const { escapeHtml, statusIcon } = runInNewContext(dom + "\n({escapeHtml,statusIcon})", {document:{getElementById:()=>null}});
const src = read(dashboardFile);
const env = { escapeHtml, statusIcon, AbortController, document: { hidden:false, body:{dataset:{}}, getElementById:()=>null },
  clearTimeout:()=>{}, setTimeout:()=>0 };
const { monitorView, cpuShare, resourceDetails, resourceGraph, routerStats, pollMonitor } = runInNewContext(
  src + "\n({monitorView,cpuShare,resourceDetails,resourceGraph,routerStats,pollMonitor})",env);
const data = JSON.parse(readFileSync(process.argv[3], "utf8"));
assert(data.pause > 0 && data.pause <= 1800 && data.total > 0 && data.ram > 0);
assert.strictEqual(data.events[0][1], "firewall");

const rowsIn = html => html.match(/<li\b[\s\S]*?<\/li>/g) || [];
const all = monitorView(data, false);
assert.deepEqual(Array.from(all.matchAll(/<time datetime="(2026-12-\d{2})">/g), match => match[1]),
  ["2026-12-14", "2026-12-13"], "две группы в порядке от новой даты к старой");
const rows = rowsIn(all);
assert.equal(rows.length, 4, "пара стала одной строкой, повтор ошибки не склеен с запуском");
assert.match(rows[0], /Правила firewall[\s\S]*попытка восстановления/);
assert.match(rows[1], /04:00:10[\s\S]*Обновление списков[\s\S]*×2[\s\S]*ошибка/);
assert.match(rows[2], /Обновление списков[\s\S]*запуск/);
assert.match(rows[3], /03:00:05[\s\S]*Обновление адресов YouTube[\s\S]*5 с[\s\S]*успешно/);
const icons = rows.flatMap(row => row.match(/<svg\b[\s\S]*?<\/svg>/g) || []);
assert.equal(icons.length, rows.length, "у каждого статуса есть значок");
assert.equal(new Set(icons).size, rows.length, "значки статусов различимы");

const errors = monitorView(data, true);
assert.deepEqual(rowsIn(errors), [rows[1]]);
assert(!errors.includes('datetime="2026-12-13"'), "фильтр скрывает пустые даты");
assert.match(monitorView({ events: [data.events[0]] }, true), /нет подходящих событий/);

const finish = ["2026-12-15 10:00:05", "ytimg", "error", 1];
const start = ["2026-12-15 10:00:00", "ytimg", "start", 1];
assert.match(rowsIn(monitorView({ events: [finish, start] }, true))[0], /5 с[\s\S]*ошибка/);
for (const ambiguous of [
  [finish[0], "ytimg", "start", 1],
  [start[0], "ytimg", "start", 2],
  [start[0], "update-lists", "start", 1],
]) {
  assert.equal(rowsIn(monitorView({ events: [finish, ambiguous] }, false)).length, 2);
}

const first = { ...data, processes: [{ pid: 1, start: 2, ticks: 2, name: "nfqws2", rss: 2048 }] };
const next = { ...first, total: first.total + 100, idle: first.idle + 60,
  processes: [{ ...first.processes[0], ticks: 12 }] };
const delta = next.total - first.total;
assert.equal(cpuShare(delta - next.idle + first.idle, delta), 40);
assert.match(resourceDetails(next, first), /nfqws2[\s\S]*10\.0%[\s\S]*2\.0 МБ/);
next.processes[0].start++;
assert.match(resourceDetails(next, first), /nfqws2[\s\S]*—[\s\S]*2\.0 МБ/);
assert.doesNotMatch(resourceGraph([{ cpu: null, ram: 55 }]), /<g class="cpu">/);
assert.match(resourceGraph([{ cpu: null, ram: 55 }, { cpu: 40, ram: 54 }]), /<g class="ram">[\s\S]*<g class="cpu">/);
let calls = 0;
env.apiGet = async path => { assert.equal(path, "/monitor"); calls++; return data; };
await pollMonitor();
assert.equal(calls,0,"скрытое меню не опрашивает роутер");
routerStats.visible = true;
await Promise.all([pollMonitor(),pollMonitor()]);
assert.equal(calls,1,"события и меню делят один запрос");
env.document.hidden = true;
await pollMonitor();
assert.equal(calls,1,"скрытая вкладка не опрашивает роутер");
env.document.hidden = false;
env.document.body.dataset.page = "login";
await pollMonitor();
assert.equal(calls,1,"нет опроса при входе");
JS
    echo '[PASS] группы событий, длительность, повторы и фильтр ошибок'
    echo '[PASS] загрузка CPU, переиспользованный PID и второй замер графика'
else
    echo '[SKIP] нет node для проверки дашборда'
fi
