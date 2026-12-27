const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const source = ["core/loadorder", "pages/warp"].map(name =>
  fs.readFileSync("webpanel/www/js/" + name + ".js", "utf8")
    .replace(/^import .*$/gm, "").replace(/^export /gm, "")).join("\n");

const tick = () => new Promise(resolve => setImmediate(resolve));
function deferred() {
  let resolve, reject;
  const promise = new Promise((yes, no) => { resolve = yes; reject = no; });
  return { promise, resolve, reject };
}
function harness() {
  const jobs = new Map(), posts = [], gets = [], notices = [], timers = new Map(), events = {};
  const box = { checked: true };
  const nodes = {};
  let shown = true;
  const document = {
    hidden: false, documentElement: { dataset: {} },
    getElementById(id) {
      if (!shown) return null;
      return nodes[id] ||= { querySelectorAll() { return []; } };
    },
    addEventListener(event, fn) { events[event] = fn; },
  };
  const clock = (fn, delay, interval) => {
    const id = Symbol();
    timers.set(id, {fn, delay, interval});
    return id;
  };
  const ctx = vm.createContext({
    document, AbortController, $app: { querySelector: () => box }, _icons: {},
    escapeHtml: String, errHtml: String, statusIcon: () => "", setLockAware(el, disabled) { if (el) el.disabled = disabled; },
    setTimeout: (fn, ms) => clock(fn,ms,false), setInterval: (fn, ms) => clock(fn,ms,true),
    clearTimeout: id => timers.delete(id), clearInterval: id => timers.delete(id),
    foreignJobsActive: () => false, JOB_FAIL:"failed",
    jobOutcome: d => d.exit === 0 ? "ok" : "failed", jobUnresolved: () => false,
    trackJob: (title, id, {onDone}) => jobs.set(id, onDone),
    toast: text => notices.push(text), toastErr: (_, e) => notices.push(e.message),
    apiPost(path, params) {
      const req = {...deferred(),path,params};
      posts.push(req);
      return req.promise;
    },
    apiGet(path, opts) {
      assert.equal(path, "/warp/status");
      const req = {...deferred(), opts};
      gets.push(req);
      return req.promise;
    },
  });
  vm.runInContext(source, ctx);
  function advancePoll() {
    const poll = [...timers.entries()].filter(([,v]) => v.delay === 3000);
    assert.ok(poll.length <= 1, "два таймера статуса");
    for (const [id,v] of poll) {
      if (!v.interval) timers.delete(id);
      v.fn();
    }
  }
  const status = mode => ({installed:true, enabled:"1", transport_mode:mode, ready:true, addr:"test-addr"});
  return {ctx,jobs,posts,gets,notices,nodes,box,timers,advancePoll,status,events,document,
    leave() { shown = false; ctx.leaveWarp?.(); }};
}

async function reordered() {
  for (const late of ["success", "error", "no-job"]) {
    const h = harness();
    const first = h.ctx.warpTransportPick("wg"), second = h.ctx.warpTransportPick("h2");
    assert.equal(h.posts.length,2);
    h.posts[1].resolve({job:"new"});
    await second;
    if (late === "error") h.posts[0].reject(new Error("old error"));
    else h.posts[0].resolve(late === "success" ? {job:"old"} : {ok:true});
    await first;
    h.jobs.get("old")?.({exit:3});
    h.jobs.get("new")({exit:0});
    assert.deepEqual(h.notices, ["Транспорт переключён: MASQUE"], late);
    assert.equal(h.posts[0].params.client,h.posts[1].params.client);
    assert.ok(h.posts[0].params.seq < h.posts[1].params.seq);
    assert.equal(h.gets.length,1);
    h.gets[0].resolve(h.status("h2"));
    await tick();
    assert.equal(h.ctx.warpActing(),false);
  }
  console.log("[PASS] обратный порядок POST, старая ошибка и ответ без job");
}

async function toggleThenMode() {
  const h=harness();
  const toggle = h.ctx.warpToggle(h.box);
  const mode = h.ctx.warpTransportPick("h2");
  h.posts[1].resolve({ok:true});
  await mode;
  h.gets[0].resolve({...h.status("h2"),enabled:"0"});
  await tick();
  assert.equal(h.box.checked,false);
  h.posts[0].resolve({job:"enable"});
  await toggle;
  assert.equal(h.ctx.warpActing(),false);
  assert.equal(h.box.disabled,false);
  h.jobs.get("enable")({exit:0});
  assert.equal(h.gets.length,2);
  h.gets[1].resolve(h.status("h2"));
  await tick();
  assert.equal(h.box.checked,true);
  assert.equal(h.notices.length,1);
  assert.match(h.notices[0],/MASQUE/);
  console.log("[PASS] поздний enable сверяет статус после выбора транспорта без job");
}

async function polling() {
  const h=harness();
  const pick=h.ctx.warpTransportPick("wg");
  h.posts[0].resolve({job:"first"});
  await pick;
  h.advancePoll();
  h.advancePoll();
  assert.equal(h.gets.length,1,"медленный GET перекрылся с новым");
  h.gets[0].resolve(h.status("wg"));
  await tick();
  assert.match(h.nodes["warp-status-grid"].innerHTML,/test-addr/);
  h.advancePoll();
  assert.equal(h.gets.length,2);
  h.jobs.get("first")({exit:0});
  assert.equal(h.gets.length,2,"финальная проверка должна дождаться текущей");
  h.gets[1].resolve({...h.status("auto"),enabled:"0"});
  await tick();
  assert.equal(h.box.checked,true,"старый ответ откатил тумблер");
  assert.equal(h.gets.length,3);
  h.gets[2].resolve(h.status("wg"));
  await tick();
  assert.equal(h.timers.size,0);
  console.log("[PASS] медленный GET, один финальный запрос и защита от старого статуса");
}

async function navigation() {
  const h=harness();
  const pick=h.ctx.warpTransportPick("wg");
  h.posts[0].resolve({job:"first"});
  await pick;
  h.advancePoll();
  h.gets[0].reject(new Error("503"));
  await tick();
  h.document.hidden=true;
  h.events.visibilitychange();
  h.advancePoll();
  assert.equal(h.gets.length,1);
  h.document.hidden=false;
  h.events.visibilitychange();
  assert.equal(h.gets.length,2);
  h.leave();
  h.gets[1].resolve(h.status("wg"));
  await tick();
  h.advancePoll();
  assert.equal(h.gets.length,2);
  assert.equal(h.timers.size,0);
  console.log("[PASS] временный отказ статуса, скрытая вкладка и уход со страницы");
}
(async () => {
  let failed=0;
  for (const test of [reordered,toggleThenMode,polling,navigation]) {
    try {await test();} catch (e) {console.error("[FAIL]",test.name,e);failed++;}
  }
  if (failed) process.exitCode=1;
})();
