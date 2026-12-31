import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { createRequire } from "node:module";
import { homedir } from "node:os";
import { dirname, join, resolve, delimiter } from "node:path";
import { pathToFileURL } from "node:url";
import { matrix, readBundle, verifiedHtml } from "./meta_signature.mjs";

async function loadChromium() {
  const env = process.env;
  const require = createRequire(import.meta.url);
  const caller = createRequire(resolve("ui-options.cjs"));
  const paths = [...caller.resolve.paths("playwright-core"), ...require.resolve.paths("playwright-core"),
    join(dirname(process.execPath), "node_modules"), join(dirname(process.execPath), "../lib/node_modules"),
    ...(env.NODE_PATH || "").split(delimiter), env.APPDATA && join(env.APPDATA, "npm/node_modules"),
    join(homedir(), ".cache/codex-runtimes/codex-primary-runtime/dependencies/node/node_modules"),
    join(homedir(), ".cache/ui-options/node_modules")];
  const override = env.PLAYWRIGHT_MODULE_PATH;
  const candidates = override ? [resolve(override)]
    : paths.filter(Boolean).map(path => resolve(path, "playwright-core"));
  const failures = [];
  for (const path of new Set(candidates)) {
    if (!existsSync(path)) {
      if (override) failures.push("PLAYWRIGHT_MODULE_PATH 不存在：" + path);
      continue;
    }
    try {
      const entry = require.resolve(path);
      const { name, version } = JSON.parse(readFileSync(join(dirname(entry), "package.json"), "utf8"));
      // Before 1.64, serviceWorkers: "block" reads navigator.serviceWorker in opaque origins.
      const release = /^1\.(\d+)\.\d+$/.exec(version);
      if (name !== "playwright-core" || !release || Number(release[1]) < 64)
        throw Error(name + "@" + version + " 不符合离线沙箱要求");
      const { default: playwright } = await import(pathToFileURL(entry).href);
      const chromium = playwright?.chromium;
      if (typeof chromium?.launch !== "function") throw Error("缺少 chromium.launch");
      return chromium;
    } catch (error) {
      failures.push((override ? "PLAYWRIGHT_MODULE_PATH " : "") + path + "：" + error.message);
    }
  }
  throw Error(["未找到可用的 playwright-core，离线沙箱需要 1.64.0 及以上的 1.x 正式版。", ...failures,
    override ? "请修正 PLAYWRIGHT_MODULE_PATH（兼容包目录或入口文件），或取消设置以自动查找。"
      : '请设置 PLAYWRIGHT_MODULE_PATH 指向兼容包目录或入口文件，或运行 npm install --prefix "$HOME/.cache/ui-options" --ignore-scripts playwright-core@1.66.1'].join("\n"));
}

export async function withChrome(run) {
  const chromium = await loadChromium();
  const env = process.env;
  const candidates = process.platform === "win32"
    ? [env.ProgramFiles, env["ProgramFiles(x86)"], env.LOCALAPPDATA].filter(Boolean)
      .map(dir => join(dir, "Google/Chrome/Application/chrome.exe"))
    : ["/usr/bin/google-chrome", "/usr/bin/google-chrome-stable", "/opt/google/chrome/chrome"];
  const executablePath = env.CHROME_BIN || candidates.find(existsSync);
  if (!executablePath) throw Error("找不到本机 Chrome，请设置 CHROME_BIN");
  const browser = await chromium.launch({ executablePath, headless: true, args: ["--disable-updater-scheduler"] });
  try { return await run(browser); }
  finally { await browser.close(); }
}

function checkCss(css) {
  if (!/color-mix\s*\(/i.test(css)) return;
  for (const block of css.replace(/\/\*[\s\S]*?\*\//g, "").split(/[{}]/)) {
    const fallback = new Set();
    for (const decl of block.split(";")) {
      const colon = decl.indexOf(":");
      if (colon < 0) continue;
      const key = decl.slice(0, colon).trim().toLowerCase();
      const value = decl.slice(colon + 1).trim();
      if (/color-mix\s*\(/i.test(value)) {
        if (!fallback.has(key)) throw Error("Safari 15: " + key + " 使用 color-mix() 缺少回退");
      } else if (value) fallback.add(key);
    }
  }
}

function checkScript(js) {
  if (/\(\?<[=!]/.test(js)) throw Error("Safari 15: 脚本含后行断言");
  if (/\bDecompressionStream\b/.test(js)) throw Error("Safari 15: DecompressionStream");
}

function checkMarkup(html) {
  for (const [, attrs, body] of html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script\s*>/gi)) {
    if (/type=["']application\/json/i.test(attrs)) continue;
    const src = attrs.match(/\ssrc=["']?data:[^,]*,([^"'\s>]+)/i);
    checkScript(src ? /;base64,/i.test(attrs) ? Buffer.from(src[1], "base64").toString() : decodeURIComponent(src[1]) : body);
  }
  for (const [, css] of html.matchAll(/<style\b[^>]*>([\s\S]*?)<\/style\s*>/gi)) checkCss(css);
}

async function inspectDocument(frame) {
  const { text, styles, scripts, error } = await frame.evaluate(() => ({
    text: document.body.innerText,
    styles: [...document.querySelectorAll("style,[style]")].map(el => el.tagName === "STYLE" ? el.textContent : el.getAttribute("style")),
    scripts: [...document.scripts].filter(el => el.type !== "application/json").map(el => el.textContent)
      .concat([...document.querySelectorAll("*")].flatMap(el => [...el.attributes].filter(a => /^on/i.test(a.name)).map(a => a.value))),
    error: document.documentElement.getAttribute("data-error"),
  }));
  if (error !== null) throw Error("data-error: " + error);
  const placeholder = text.match(/下方接|此处省略|以下省略|[（(\[]\s*略\s*[）)\]]/);
  if (placeholder) throw Error("缩略占位词：" + placeholder[0]);
  styles.forEach(checkCss);
  scripts.forEach(checkScript);
}

async function inspect(browser, html, identity, { theme, size, shot, timeout, freeze }, images) {
  const [width, height] = size.split("x").map(Number);
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: theme, offline: true, serviceWorkers: "block" });
  const errors = [];
  let label = "外壳";
  const checkErrors = () => { if (errors.length) throw Error(errors.join("\n")); };
  try {
    const page = await context.newPage();
    page.setDefaultTimeout(timeout);
    page.on("pageerror", e => errors.push("pageerror: " + e.message));
    page.on("console", msg => { if (msg.type() === "error") errors.push("console.error: " + msg.text()); });
    const url = "https://preview.invalid/options.html?theme=" + theme + (freeze ? "&ui-shot=1" : "");
    let opened = false;
    await context.route("**/*", route => {
      const request = route.request();
      if (!opened && request.url() === url && request.isNavigationRequest()) {
        opened = true;
        return route.fulfill({ body: html, contentType: "text/html; charset=utf-8",
          headers: { "Content-Security-Policy": matrix.csp } });
      }
      errors.push("未覆盖的请求：" + request.url());
      return route.abort();
    });
    await context.routeWebSocket("**/*", socket => {
      errors.push("WebSocket: " + socket.url());
      return socket.close();
    });
    const main = await page.goto(url);
    if (main?.headers()["content-security-policy"] !== matrix.csp) throw Error("缺少沙箱 CSP");
    checkErrors();
    const frames = await page.locator("iframe").elementHandles();
    if (frames.length !== identity.variants.length || await page.evaluate(() => window.origin !== "null"))
      throw Error("栏数或沙箱源不符");
    await inspectDocument(page);
    if (identity.newSurfaceReason && !await page.getByText(
      "全新界面底稿预览（仓库尚无现成页面）：" + identity.newSurfaceReason, { exact: true }).isVisible())
      throw Error("缺少全新界面原因横幅");
    for (const [i, element] of frames.entries()) {
      label = "第 " + (i + 1) + " 栏 " + identity.variants[i];
      const frame = await element.contentFrame();
      if (!frame || await element.getAttribute("sandbox") !== "allow-scripts") throw Error("缺少沙箱");
      if (freeze) await element.evaluate((el, index) => { el.style.zIndex = String(index + 2); }, i);
      // Chrome throttles invisible cross-origin frames. Scroll the host only, never the app.
      else await element.evaluate(el => el.scrollIntoView({ block: "center" }));
      await frame.waitForFunction(() => {
        const data = document.documentElement.dataset;
        return data.ready === "true" || "error" in data;
      }, null, { timeout, polling: 50 });
      await frame.waitForFunction(() => document.fonts.status === "loaded", null, { timeout, polling: 50 });
      await page.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => done()))));
      checkErrors();
      await inspectDocument(frame);
      const state = await frame.evaluate(() => ({ ...document.documentElement.dataset, origin: window.origin, size: innerWidth + "x" + innerHeight }));
      if (state.origin !== "null" || state.theme !== theme || state.uiVariant !== identity.variants[i]
        || state.ready !== "true" || (freeze && (state.size !== size || state.uiShot !== "true"))) {
        throw Error("沙箱、主题、变体、就绪或视口不符");
      }
      if (!shot) continue;
      const target = frame.locator(shot);
      const count = await target.count();
      if (count !== 1) throw Error("截图目标应唯一，实际 " + count + " 个：" + shot);
      const box = await target.boundingBox();
      if (!box?.width || !box.height) throw Error("截图目标尺寸为零：" + shot);
      if (!freeze) continue;
      // Do not use locator.screenshot(): it scrolls the application and hides bad initial positions.
      const x = Math.max(0, Math.floor(box.x)), y = Math.max(0, Math.floor(box.y));
      const w = Math.min(width, Math.ceil(box.x + box.width)) - x;
      const h = Math.min(height, Math.ceil(box.y + box.height)) - y;
      if (w <= 0 || h <= 0) throw Error("截图目标不在实际视口：" + shot);
      const png = await page.screenshot({ clip: { x, y, width: w, height: h } });
      images.set("-" + (i + 1) + "-" + size + "-" + theme + ".png", png);
    }
    await page.waitForTimeout(80);
    for (const frame of page.mainFrame().childFrames()) {
      if (await frame.locator("html[data-error]").count()) throw Error("延迟 data-error");
    }
    checkErrors();
  } catch (error) {
    throw Error([size, theme, freeze ? "截图" : "交互", label, errors.join("\n") || error.message].join(" · "));
  } finally { await context.close(); }
}

export async function verifyUiOptionsHtml(html, { out, shot, timeout = 10000 } = {}) {
  if (out && !/\.html$/i.test(out)) throw Error("--out 需要 .html 文件");
  if (!Number.isFinite(timeout) || timeout <= 0) throw Error("超时必须大于零");
  const { identity, payload } = readBundle(html, true);
  checkMarkup(html);
  checkScript(payload.shim);
  if (payload.readyScript) checkScript(payload.readyScript);
  for (const pair of [payload.shared, ...payload.scenes.map(s => s.page)]) if (pair) checkMarkup(pair.join(""));
  const images = new Map();
  await withChrome(async browser => {
    for (const size of matrix.viewports) for (const theme of matrix.themes) {
      for (const freeze of [false, true]) await inspect(browser, html, identity, { theme, size, shot, timeout, freeze }, images);
    }
  });
  const verified = verifiedHtml(html, identity);
  if (out) {
    mkdirSync(dirname(out), { recursive: true });
    for (const [suffix, png] of images) writeFileSync(out.slice(0, -5) + suffix, png);
    writeFileSync(out, verified);
  }
  return verified;
}
