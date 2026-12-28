#!/bin/sh
# Exercise the existing status API and render its response via the dashboard.
set -e
root=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d) || exit 1
trap 'rm -rf "$t"' EXIT
export ZAPRET2_DIR="$t" RT_RUN="$t" CONFIG_FILE="$t/config"
mkdir -p "$t/bin"
echo ENABLED=1 > "$t/config"
capture_rt_dashboard() {
    REQUEST_METHOD=GET HTTP_HOST=192.168.1.1 HTTP_X_Z2K_PANEL=1 PATH_INFO=/status \
      sh "$root/webpanel/cgi/api.sh" </dev/null | tr -d '\r' | sed '1,/^$/d' > "$t/$1.json"
}
capture_rt_dashboard absent
touch "$t/bin/z2k-rt-proxy"
chmod +x "$t/bin/z2k-rt-proxy"
echo $$ > "$t/z2k-rt.child"
capture_rt_dashboard checking
for mode in proxy direct fallback down error traffic legacy; do
    echo "$$ $mode 4 5 $(date +%s)" > "$t/z2k-rt.status"
    capture_rt_dashboard "$mode"
done
echo "$$ fallback 0 5 $(date +%s)" > "$t/z2k-rt.status"
echo Z2K_CATEGORY_RKN=0 >> "$t/config"
capture_rt_dashboard disabledRkn
echo "$$ proxy 3 5 1" > "$t/z2k-rt.status"
capture_rt_dashboard stale
echo "$$ proxy 5 2 $(date +%s)" > "$t/z2k-rt.status"
capture_rt_dashboard invalid
echo "$$ proxy 1 1 $(date +%s)" > "$t/z2k-rt.status"
echo 12345 > "$t/z2k-rt.child"
capture_rt_dashboard old
echo ENABLED=0 > "$t/config"
capture_rt_dashboard stopped
if ! command -v node >/dev/null 2>&1; then printf '[SKIP] нет node\n\nPASSED: 0\nFAILED: 0\n'; exit 0; fi
node - "$t" "$root/webpanel/www/js/core/loadorder.js" <<'JS'
const fs = require("fs"), vm = require("vm");
const [dir, js] = process.argv.slice(2);
const grid = {};
const ctx = {document:{getElementById: () => grid}, $app:{querySelector:()=>null}, statusIcon:()=>"", escapeHtml:v=>v};
vm.runInNewContext(fs.readFileSync(js, "utf8").replace(/^import .+$/gm, "").replace(/^export /gm, ""),ctx);
let pass=0;
for(const [name, pattern] of Object.entries({
  absent:null, checking:/провер/i, proxy:/прокси.*4\/5/i, direct:/напрям.*4\/5/i, fallback:/стратег.*4\/5/i,
  disabledRkn:/без подмены dns.*0\/5/i,
  down:/провер/i, error:/ошиб/i, traffic:/мост/i, stale:/нет данных/i,
  invalid:/нет данных/i, old:/нет данных/i, stopped:/отключ/i, legacy:/обновить/i
})) {
  const s=JSON.parse(fs.readFileSync(dir+"/"+name+".json","utf8"));
  ctx.renderStatusGrid(s);
  const row=grid.innerHTML.split("RuTracker")[1];
  if(!s.ok || (pattern ? !row || !pattern.test(row) || row.includes("<button") || !grid.innerHTML.includes("status-rt") : !!row)) {
    throw new Error("RuTracker "+name+" returned "+JSON.stringify(s.rutracker)+" → "+row);
  }
  console.log("[PASS] RuTracker "+name); pass++;
}
console.log("\nPASSED: "+pass+"\nFAILED: 0");
JS
