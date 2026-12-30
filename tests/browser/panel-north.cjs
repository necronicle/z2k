// Run with the same Playwright installation as whitelist.mjs.
// Only local files and read-only fixtures. No request goes to an actual router.
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");
const { chromium, webkit } = require("playwright");

const www = path.resolve(process.env.Z2K_PANEL_WWW || path.join(__dirname, "../../webpanel/www"));
const address = "http://router-test.example.invalid";
const useWebKit = process.env.Z2K_BROWSER === "webkit";
const engines = useWebKit
  ? webkit.launch({ executablePath: process.env.WEBKIT_EXECUTABLE_PATH })
  : chromium.launch({ channel: "chrome" });

async function scenario(browser, width, openwrt) {
  const phone = width <= 920;
  const videoOn = width !== 390;
  const page = await browser.newPage({ viewport: { width, height: 820 }, isMobile: phone, hasTouch: phone });
  page.setDefaultTimeout(8000);
  const issues = [];
  const requests = [];
  let signedIn = false,
    available = false,
    finished = false,
    resolveCatalog;
  const catalog = new Promise((resolve) => {
    resolveCatalog = resolve;
  });
  page.on("pageerror", (error) => issues.push(error.message));
  await page.route("**/*", async (route) => {
    const req = route.request();
    const url = new URL(req.url());
    if (url.origin !== address || req.method() !== "GET") {
      issues.push(req.method() + " " + req.url());
      return route.abort();
    }
    if (!url.pathname.startsWith("/cgi-bin/api/")) {
      const file = path.join(www, url.pathname === "/" ? "index.html" : url.pathname);
      if (file === path.join(www, "index.html") && openwrt) {
        const body = fs
          .readFileSync(file, "utf8")
          .replace('<html lang="ru">', '<html lang="ru" data-platform="openwrt">');
        return route.fulfill({ contentType: "text/html", body });
      }
      return route.fulfill({ path: file });
    }
    const api = url.pathname.slice("/cgi-bin/api".length);
    requests.push(api);
    if (!signedIn) return route.fulfill({ status: 401, json: { needauth: true } });
    if (api === "/status" && !available) return route.fulfill({ status: 503, body: "" });
    if (api === "/strategy/catalog") return route.fulfill({ contentType: "text/plain", body: await catalog });
    const data = {
      "/status": {
        installed: true,
        service: "active",
        toggles: { category_youtube: "1", gv_preflight: videoOn ? "1" : "0", youtube_ws_mode: "ws" },
        tunnel: { running: true },
      },
      "/policy/status": { policies: [] },
      "/auth/session-ttl": { ttl: 3600 },
      "/tcp16": { measured: "0" },
      "/diag/media": { running: true, result: "", progress: "video 25 39 3 49 39", percent: 45 },
      "/strategy/pick": { result: "" },
      "/update/status": { installed: "p-1.7", available: "p-1.7", behind: 0 },
      "/state": {
        entries: [
          { key: "yt_tcp", host: "example.org|4", mode: "auto", strategy: 1 },
          { key: "udp_misc", host: "old.example|4", mode: "frozen", strategy: 2 },
          { key: "discord_udp", host: "nohost", mode: "auto", strategy: 1 },
        ],
      },
      "/pools": { pools: { yt_tcp: 2, gv_tcp: 39, discord_udp: 1 } },
      "/job": {
        status: finished ? "done" : "running",
        done: finished,
        exit: finished ? 0 : null,
        log: "Загрузка <файлов>",
      },
    };
    if (!data[api]) issues.push("unexpected API " + api);
    return route.fulfill({ json: { ok: true, ...data[api] } });
  });
  const at = (q) => page.locator(q);
  const text = (q) => at(q).innerText();
  const noOverflow = async () =>
    assert.equal(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
  try {
    await page.goto(address + "/#/dashboard");
    await at("#login-go").waitFor();
    await page.evaluate(() => document.fonts.ready.then(() => true));
    await page.waitForFunction(() => {
      const box = document.querySelector(".login-box").getBoundingClientRect();
      return Math.abs(box.left + box.width / 2 - innerWidth / 2) < 1;
    });
    assert.equal(await at("#nav").isVisible(), false);
    assert.equal(await at(".dock").isVisible(), false);
    await noOverflow();
    signedIn = true;
    await page.reload();
    await at("#status-retry").waitFor();
    assert.equal(await text("#service-label"), "Нет связи");
    assert.equal(await at(".hero").getAttribute("data-running"), "unknown");
    assert.equal(await at(".service-controls button:visible").count(), 3);
    assert.ok(
      await at(".service-controls button").evaluateAll((buttons) =>
        buttons.every((button) => button.scrollWidth <= button.clientWidth + 1)
      )
    );
    await noOverflow();
    requests.length = 0;
    available = true;
    await at("#status-retry").click();
    await at(".profile").first().waitFor();
    assert.equal(requests.filter((x) => x === "/status").length, 1);
    assert.deepEqual(await at(".metrics b").allTextContents(), ["1", "0"]);
    assert.equal(await at('.profile[data-pool-ref="gv_tcp"]').getAttribute("href"), "#/state");
    assert.equal(await text("#service-label"), "работает");
    assert.equal(await at("#nord-version span").textContent(), "p-1.7");
    assert.equal(await at(".device-host").textContent(), new URL(address).hostname);
    assert.equal(await at('.signal-row[data-service="terminal"]').count(), openwrt ? 0 : 1);
    assert.equal(await at(".signal-row.status-rt").count(), 0);
    if (phone) {
      await at("#more-open").click();
      assert.deepEqual(
        await at("#pages .site-links a").evaluateAll((links) => links.map((a) => a.href)),
        await at("#mast .site-links a").evaluateAll((links) => links.map((a) => a.href))
      );
      await at("#more-close").click();
    }
    await at('.profile[data-pool-ref="yt_tcp"]').click();
    await at('[data-library="yt_tcp"][aria-expanded="true"]').waitFor();
    resolveCatalog(
      "yt_tcp\t--lua-desync=first:strategy=1\nyt_tcp\t--lua-desync=second:strategy=1\nyt_tcp\t--lua-desync=third:strategy=2\n"
    );
    await at("#library-body li").nth(1).waitFor();
    assert.equal(await at("#library-body li").count(), 2);
    await at("#library-body summary").first().click();
    await at("#library-body details[open]:not([data-reveal]) pre").waitFor();
    assert.match(await text("#library-body details[open] pre"), /first:strategy=1\n--lua-desync=second:strategy=1/);
    await noOverflow();
    // Меняется только вкладка. Проверяем и повторное нажатие, и короткую
    // страницу, на которой браузер мог сам сбросить прокрутку.
    const tabTop = () => at(".strat-tabs").evaluate((tabs) => tabs.getBoundingClientRect().top);
    await page.evaluate(() => window.scrollTo(0, 100));
    const top = await tabTop();
    assert.equal(await page.evaluate(() => scrollY), 100);
    for (const route of ["testing", "pick", "state", "state"]) {
      const tab = at('.strat-tab[href="#/' + route + '"]');
      if (phone) await tab.tap();
      else await tab.click();
      await page.waitForFunction(
        (name) => document.body.dataset.page === name && !document.documentElement.classList.contains("nord-transition"),
        route
      );
      if (route === "testing") {
        await page.waitForFunction(() => document.querySelector("#media-status")?.textContent.includes("№25"));
        assert.match(await text("#media-status"), /длинная загрузка/);
        assert.match(await text("#media-hint"), /32 МиБ/);
      }
      assert.equal(await page.evaluate(() => scrollY), 100, "Прокрутка на вкладке " + route);
      assert.ok(Math.abs((await tabTop()) - top) <= 1, "Сместилось меню на вкладке " + route);
    }

    await page.evaluate(() => sessionStorage.setItem("z2k_apply_job", JSON.stringify({ id: "1", target: "p-1.8" })));
    await at((phone ? ".dock" : "#nav") + ' [data-route="dashboard"]').click();
    await at("#upd-resume").waitFor();
    assert.equal(await page.evaluate(() => scrollY), 0, "Новый раздел открывается с начала");
    await at("#upd-resume").click();
    await at("#log-view[open]").waitFor();
    await page.waitForFunction(() => document.querySelector("#full-job-log")?.textContent.includes("<файлов>"));
    await at("#shut-log").click();
    await at("#upd-resume").click();
    await at("#log-view[open]").waitFor();
    assert.equal(await at("#activity .job-pop").count(), 1);
    finished = true;
    await at('#log-view[data-stage="ok"]').waitFor();
    await at("#shut-log").click();
    assert.equal(await page.evaluate(() => sessionStorage.getItem("z2k_apply_job")), null);
    await page.evaluate(() => (location.hash = "#/toggles"));
    await page.waitForFunction(() => document.querySelector("#youtube-ws-mode")?.value === "ws");
    assert.deepEqual(await at("#youtube-ws-mode option").evaluateAll((items) => items.map((o) => o.value)), ["ws", "preflight"]);
    assert.equal(await at('[data-key="gv_preflight"] input').isChecked(), videoOn);
    assert.equal(await at("#youtube-ws-mode").isEnabled(), videoOn);
    assert.deepEqual(issues, []);
    console.log("PASS", useWebKit ? "WebKit" : "Chrome", width, openwrt ? "OpenWrt" : "Keenetic");
  } catch (error) {
    console.error("Issues", issues, "GET", requests.join(" "));
    throw error;
  } finally {
    resolveCatalog("");
    await page.close();
  }
}

(async () => {
  const browser = await engines;
  try {
    await scenario(browser, 1440, false);
    await scenario(browser, 390, true);
    await scenario(browser, 320, false);
  } finally {
    await browser.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
