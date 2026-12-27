const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const js = fs.readFileSync("webpanel/www/js/pages/diag.js", "utf8");
const source = js.slice(js.indexOf("function mediaPanel()"), js.indexOf("export async function renderDiag"));
const tick = () => new Promise(resolve => setImmediate(resolve));
const idle = {running:false,result:"",progress:""};
const live = {running:true,result:"p-1 1797087256",progress:"preview 9 41 0 19 12",percent:28};
const unavailable = Object.assign(new Error("Панель недоступна"), {httpStatus:503, transient:true});
const forbidden = Object.assign(new Error("Запрос отклонён"), {httpStatus:403});

function panel({get, post}) {
  const nodes = {};
  const timers = new Map();
  const warnings = [];
  const errors = [];
  const document = { getElementById(id) {
    assert.ok(js.includes('id="' + id + '"'));
    const node = {value:"", disabled:js.includes('id="' + id + '" disabled'), isConnected:true, style:{setProperty() {}}, setAttribute(k,v) {this[k]=v;}, removeAttribute(k) { delete this[k]; }};
    return nodes[id] ||= node;
  }};
  vm.runInNewContext(source + "\nmediaPanel()", {
    document, showMediaWarnings(value) { warnings.push(value); }, escapeHtml:String,
    apiGet(path) { assert.equal(path,"/diag/media"); return get(); }, apiPost:post,
    setTimeout(callback,delay) {
      const handle = Symbol();
      timers.set(handle,{callback,delay});
      return handle;
    },
    clearTimeout(handle) { timers.delete(handle); },
    errMsg(e) { return e.message; },
    isRefusal(e) { return typeof e.httpStatus === "number" && !e.transient; },
    toastErr(prefix,e) { errors.push(e); },
  });
  return {
    nodes, warnings, errors, timers,
    submit() { return nodes["media-form"].onsubmit({preventDefault() {}}); },
    async advance(expectedDelay) {
      assert.equal(timers.size,1,"ровно один таймер опроса");
      const [handle,{callback,delay}] = timers.entries().next().value;
      assert.equal(delay,expectedDelay);
      timers.delete(handle);
      callback();
      await tick();
    },
    detach() { for (const node of Object.values(nodes)) node.isConnected = false; },
  };
}

function deferred() {
  let resolve, reject;
  const promise = new Promise((yes,no) => { resolve = yes; reject = no; });
  return {promise,resolve,reject};
}

async function render(data,submit) {
  const page = panel({get:async () => data,post:submit});
  const {nodes} = page;
  await tick();
  if (submit) {
    nodes["media-one"].checked = true;
    nodes["media-domain"].value = "www.Meduza.io";
    nodes["media-domain"].oninput();
    assert.match(nodes["media-hint"].textContent,/Для meduza\.io и поддоменов/);
    await page.submit();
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

  const posts = [];
  let response = idle;
  const page = panel({
    get:async () => { if (response instanceof Error) throw response; return response; },
    post:async path => { posts.push(path); },
  });
  const button = page.nodes["media-run"];
  await tick();
  await page.submit();
  response = unavailable;
  await page.advance(800);
  assert.equal(button.disabled,true);
  await page.submit();
  for (const delay of [1000,2000,4000,8000,8000]) await page.advance(delay);
  response = live;
  await page.advance(8000);
  assert.equal(button.textContent,"Остановить");
  assert.equal(button.disabled,false);
  assert.equal(page.nodes["media-progress"]["aria-valuenow"],28);
  response = new TypeError("Обрыв связи");
  await page.advance(3000);
  assert.equal(page.nodes["media-progress"]["aria-valuenow"],28);
  assert.equal(button.disabled,false);
  assert.deepEqual(Array.from(page.timers.values(),timer => timer.delay),[1000]);
  await page.submit();
  response = {...idle,result:"stopped"};
  await page.advance(800);
  assert.equal(button.textContent,"Запустить тест");
  assert.equal(page.nodes["media-status"].textContent,"Проверка остановлена");
  assert.equal(page.timers.size,0);
  assert.deepEqual(posts,["/diag/media/start","/diag/media/stop"]);
  console.log("[PASS] retry GET with capped backoff, restore progress and stop");

  for (const fail of [false,true]) {
    const stale = deferred();
    const stopping = deferred();
    const paths = [];
    const reads = [live,stale.promise,idle];
    const race = panel({
      get:async () => reads.shift(),
      post:path => { paths.push(path); return stopping.promise; },
    });
    await tick();
    await race.advance(3000);
    const submit = race.submit();
    if (!fail) stale.resolve({...live,percent:59});
    await tick();
    assert.equal(race.nodes["media-run"].disabled,true);
    assert.equal(race.nodes["media-progress"]["aria-valuenow"],28);
    assert.match(race.nodes["media-status"].textContent,/^28%/);
    assert.equal(race.timers.size,0);
    await race.submit();
    stopping.resolve();
    await submit;
    await race.advance(800);
    if (fail) stale.reject(unavailable);
    await tick();
    assert.deepEqual(paths,["/diag/media/stop"]);
    assert.equal(race.nodes["media-run"].textContent,"Запустить тест");
    assert.equal(race.nodes["media-status"].textContent,"Первая проверка пройдёт ночью");
    assert.equal(race.timers.size,0);
  }
  console.log("[PASS] discard a GET started before stop");

  let navReads = 0;
  const nav = panel({get:async () => { navReads++; throw unavailable; }});
  await tick();
  nav.detach();
  await nav.advance(1000);
  assert.equal(navReads,1);
  assert.equal(nav.timers.size,0);
  const leaving = deferred();
  const disconnected = panel({get:() => leaving.promise});
  disconnected.detach();
  leaving.resolve(live);
  await tick();
  assert.equal(disconnected.warnings.length,0);
  assert.equal(disconnected.timers.size,0);
  const leavingPost = deferred();
  const detachedPost = panel({get:async () => idle,post:() => leavingPost.promise});
  await tick();
  const submit = detachedPost.submit();
  detachedPost.detach();
  leavingPost.resolve();
  await submit;
  assert.equal(detachedPost.timers.size,0);
  console.log("[PASS] leaving the page discards scheduled work and replies");

  const reads = [forbidden,idle];
  const rejected = panel({
    get:async () => {
      const data = reads.shift();
      if (data instanceof Error) throw data;
      return data;
    },
    post:() => assert.fail("повтор чтения не должен отправлять POST"),
  });
  await tick();
  assert.equal(rejected.timers.size,0);
  assert.equal(rejected.nodes["media-run"].disabled,false);
  assert.equal(rejected.nodes["media-run"].textContent,"Повторить чтение");
  await rejected.submit();
  await tick();
  assert.equal(rejected.nodes["media-run"].textContent,"Запустить тест");
  assert.equal(rejected.nodes["media-run"].disabled,false);
  console.log("[PASS] a permanent GET refusal offers a manual GET");

  const uncertain = new TypeError("Потерян ответ на команду");
  const snapshots = [idle,live];
  let commands = 0;
  const lostResponse = panel({
    get:async () => snapshots.shift(),
    post:async () => { commands++; throw uncertain; },
  });
  await tick();
  await lostResponse.submit();
  await lostResponse.submit();
  await lostResponse.advance(800);
  assert.deepEqual(lostResponse.errors,[uncertain]);
  assert.equal(lostResponse.nodes["media-run"].textContent,"Остановить");
  assert.equal(commands,1);
  console.log("[PASS] a lost POST response is reconciled by GET");
})().catch(e => {console.error(e); process.exitCode=1;});
