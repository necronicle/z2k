const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const js = fs.readFileSync("webpanel/www/js/pages/diag.js", "utf8");
const source = js.slice(js.indexOf("function mediaPanel()"), js.indexOf("export async function renderDiag"));
async function render(data,submit) {
  const nodes = {};
  const document = { getElementById(id) {
    assert.ok(js.includes('id="' + id + '"'));
    return nodes[id] = {value:"", isConnected:true, style:{setProperty() {}}, setAttribute(k,v) {this[k]=v;}, removeAttribute(k) { delete this[k]; }};
  }};
  vm.runInNewContext(source + "\nmediaPanel()", {
    document, showMediaWarnings() {}, escapeHtml:String, apiGet: async () => data, apiPost:submit, setTimeout() {}, clearTimeout() {},
    errMsg(e) { throw e; },
  });
  await new Promise(resolve => setImmediate(resolve));
  if (submit) {
    nodes["media-one"].checked = true;
    nodes["media-domain"].value = "www.Meduza.io";
    nodes["media-domain"].oninput();
    assert.match(nodes["media-hint"].textContent,/Для meduza\.io и поддоменов/);
    await nodes["media-form"].onsubmit({preventDefault() {}});
  }
  return [nodes["media-progress"], nodes["media-status"].textContent, nodes["media-output"].textContent, nodes["media-groups"].innerHTML];
}
(async () => {
  let post;
  await render({running:false,result:"",progress:""},(path,data)=>{post=[path,data.domain];});
  assert.deepEqual(post,["/diag/media/domain","www.meduza.io"]);
  const report = "site confirmed youtube.com|4 12 192.0.2.3 50 30 6094910 741 129 previous 1";
  const table = await render({running:false,result:report+"\nsite applied 12 frozen",progress:""});
  assert.match(table[3],/30 из 50/);
  assert.match(table[3],/№12/);
  assert.match(table[3],/закреплена/);
  const replaced = await render({running:false,result:report.replace("confirmed","improved")+"\nsite applied 12 frozen\npreview retained 3",progress:""});
  assert.match(replaced[3],/30 из 50/);
  assert.match(replaced[3],/№3/);
  assert.match(replaced[3],/стратегия осталась закреплённой/);
  assert.match(replaced[2],/№1 → №12/);
  const rollback = await render({running:false,result:report+"\nsite check-failed",progress:""});
  assert.doesNotMatch(rollback[3],/№12/);
  const failed = await render({running:false,result:"preview-v6 skip-ipv6\nsite unconfirmed - 0 - 3 0 0 0 0 1.2/unconfirmed+timeout=3 previous 8",progress:""});
  assert.match(failed[2],/пропущено · нет IPv6/);
  assert.match(failed[2],/TLS 1.2 · нет подтверждения .*таймаут × 3/);
  const live = {running:true, result:"p-1 1797087256", progress:"preview 9 41 0 19 12"};
  assert.match((await render({...live,progress:"waiting-tcp16"}))[1], /В очереди.*16 КБ/);
  const [bar, title] = await render({...live,percent:28,remaining:121});
  assert.equal(bar["aria-valuenow"],28);
  assert.match(title,/^28%/);
  assert.match(title,/12 из 41 · стратегия №9/);
  const [finalists, stage] = await render({...live,percent:39,progress:"preview 3 41 2 49 41"});
  assert.equal(finalists["aria-valuenow"],39);
  assert.match(stage,/повтор 2 из 2/);
  const [done, status, details] = await render({running:false,progress:"",result:"video healthy 24\nend 1797090006 0"});
  assert.equal(done["aria-valuenow"],100);
  assert.ok(!done.hidden);
  assert.ok((await render({running:false,progress:"",result:"end 1797090006 1"}))[0].hidden);
  assert.equal(status,"Проверка завершена");
  assert.match(details,/сохранена стратегия №24/);
  console.log("[PASS] group progress, finalist rounds and nightly summary");
})().catch(e => {console.error(e); process.exitCode=1;});
