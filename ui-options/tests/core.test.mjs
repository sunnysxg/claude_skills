import test, { after } from "node:test";
import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";
import { buildUiOptionsHtml, computeUiOptionsContentSha256, verifyUiOptionsHtmlMeta } from "../scripts/ui-options-core.mjs";
import { withChrome } from "../scripts/verify.mjs";

const core = fileURLToPath(new URL("../scripts/ui-options-core.mjs", import.meta.url));
const work = mkdtempSync(join(tmpdir(), "ui-options-"));
after(() => rmSync(work, { recursive: true, force: true }));
const write = (path, body) => writeFileSync(join(work, path), typeof body === "string" ? body : JSON.stringify(body));
const read = path => readFileSync(join(work, path), "utf8");
const meta = html => JSON.parse(html.match(/id="taskboard-ui-options-meta">([^<]+)/)[1]);
function run(bin, args, status = 0) {
  const result = spawnSync(bin, args, { cwd: work, encoding: "utf8", timeout: 60000 });
  assert.equal(result.status, status, [args.join(" "), result.error, result.stdout, result.stderr].join("\n"));
  return (result.stderr + result.stdout).trim();
}
const cli = (...args) => run(process.execPath, [core, ...args]);
const reject = (...args) => run(process.execPath, [core, ...args], 1);
const git = (...args) => run("git", args);
const scenes = ["v1", "v2"].map((id, index) => ({
  id, title: "布局 " + id, note: "示例", route: "/v2/backtest?tab=" + index,
  localStorage: { seed: id }, sessionStorage: { value: index },
}));
const ready = 'document.documentElement.dataset.ready = "true";';
const sample = {
  project: "example", summary: "这次只改间距，其余和线上一样", scenes, addons: [{ id: "dense", label: "紧凑" }],
  css: "body{margin:0} #target{width:120px;height:42px;background:red;transition:all 2s} [data-ui-variant=v2] #target{background:blue}",
  js: [
    "const d=document.documentElement.dataset, ok=b=>{if(!b)throw Error('shim failed '+b)};",
    "ok(origin==='null' && localStorage.seed===d.uiVariant && sessionStorage.getItem('value')===d.scene);",
    "localStorage.n=1; ok(localStorage.length===2 && localStorage.key(1)==='n' && localStorage.n==='1');",
    "delete localStorage.n;ok(localStorage.getItem('n')===null); sessionStorage.clear();ok(!sessionStorage.length);",
    "ok(__uiLocation.pathname==='/v2/backtest' && __uiLocation.search==='?tab='+d.scene);",
    "let events=0; addEventListener('popstate',()=>events++); history.replaceState({n:1},'', '?tab=summary');",
    "history.pushState({},'', '/next');history.back();ok(history.state.n===1 && events===3 && document.baseURI.endsWith('tab=summary'));",
    "document.getElementById('root').innerHTML='<form><button>Submit</button></form><a href=https://example.org>exit</a><div style=height:1200px></div><div id=target></div>';",
    "let count=0;const form=document.forms[0];form.onsubmit=e=>{ok(e.cancelable && e.submitter===form.firstChild); e.preventDefault();count++};",
    "form.requestSubmit(form.firstChild); form.firstChild.click(); ok(count===2);document.links[0].click();",
    "if(__UI_SHOT__)ok(d.uiShot==='true' && getComputedStyle(document.querySelector('#target')).transitionDuration==='0s');",
    "scrollTo(0,document.body.scrollHeight);", ready,
  ].join("\n"),
};

test("app-root: two-stage CLI, digest contract and actual viewport clips", async () => {
  write("app.json", sample);
  cli("build", "app.json", "--bundle-only", "--out", "pending.html");
  const pending = read("pending.html");
  assert.equal(verifyUiOptionsHtmlMeta(pending), false);
  assert.ok(!("contentSha256" in meta(pending)) && !("sandboxVerified" in meta(pending)));
  cli("verify", "pending.html", "--out", "compare.html", "--shot", "#target");
  const html = read("compare.html"), info = meta(html);
  assert.equal(info.mode, "app-root");
  assert.deepEqual(info.variants, ["v1", "v2"]);
  assert.equal(info.sandboxVerified.csp, "sandbox allow-scripts");
  assert.equal(verifyUiOptionsHtmlMeta(html), true);
  assert.equal(verifyUiOptionsHtmlMeta(html.replaceAll("\n", "\r\n")), true);
  assert.equal(verifyUiOptionsHtmlMeta(html.replace("red", "rex")), false);
  assert.equal(verifyUiOptionsHtmlMeta(html.replace('"example"', '"examp1e"')), false);
  assert.equal(verifyUiOptionsHtmlMeta(html.replace('"verifiedAt":"2', '"verifiedAt":"3')), false);
  assert.equal(verifyUiOptionsHtmlMeta(html + html), false);
  const bytes = html.replace(/\r\n/g, "\n").replace(/<script type="application\/json" id="taskboard-ui-options-meta">[\s\S]*?<\/script>/, "<!--TASKBOARD_UI_OPTIONS_META-->");
  assert.equal(info.contentSha256, createHash("sha256").update(bytes).digest("hex"));
  assert.equal(computeUiOptionsContentSha256(html), info.contentSha256);
  await withChrome(async browser => {
    const page = await browser.newPage();
    for (const i of [1, 2]) for (const size of ["1280x800", "390x844"]) for (const theme of ["light", "dark"]) {
      const png = readFileSync(join(work, "compare-" + i + "-" + size + "-" + theme + ".png"));
      assert.deepEqual([png.readUInt32BE(16), png.readUInt32BE(20)], [120, 42]);
      const pixel = await page.evaluate(async base64 => {
        const img = new Image();
        img.src = "data:image/png;base64," + base64;
        await img.decode();
        const ctx = document.createElement("canvas").getContext("2d");
        ctx.drawImage(img, 0, 0);
        return [...ctx.getImageData(1, 1, 1, 1).data];
      }, png.toString("base64"));
      assert.deepEqual(pixel, i === 1 ? [255, 0, 0, 255] : [0, 0, 255, 255]);
    }
  });
});

test("real board parent messages, URL/system themes, addons, independent reset and width", async () => {
  const html = buildUiOptionsHtml(sample);
  await withChrome(async browser => {
    const page = await browser.newPage({ offline: true, colorScheme: "dark" });
    page.setDefaultTimeout(4000);
    const errors = [];
    page.on("pageerror", e => errors.push(e.message));
    page.on("console", e => { if (e.type() === "error") errors.push(e.text()); });
    await page.route("https://preview.invalid/**", route => route.fulfill({
      headers: { "Content-Security-Policy": "sandbox allow-scripts" }, contentType: "text/html; charset=utf-8", body: html,
    }));
    await page.setContent('<iframe sandbox="allow-scripts" width="1250" src="https://preview.invalid/?theme=light"></iframe>');
    const outer = page.frames()[1];
    const all = async selector => {
      assert.equal(outer.childFrames().length, 2);
      for (const frame of outer.childFrames()) await frame.locator(selector).waitFor({ state: "attached" });
    };
    await all("html[data-ready=true][data-theme=light]");
    for (const message of [{ type: "set-theme", theme: "dark" }, "light"]) {
      await page.evaluate(msg => frames[0].postMessage(msg, "*"), message);
      await all("html[data-theme=" + (message.theme || message) + "]");
    }
    await outer.locator("#theme").click();
    await all("html[data-theme=dark]");
    await outer.locator("input").check();
    await all("html[data-ui-addons=dense]");
    await outer.locator("#size").click();
    assert.equal(await outer.childFrames()[0].evaluate(() => innerWidth), 390);
    await outer.locator("#size").click();
    assert.ok(await outer.childFrames()[0].evaluate(() => innerWidth) > 390);
    for (const f of outer.childFrames()) await f.evaluate(() => { localStorage.seed = "edited"; });
    await outer.locator("section button").first().click();
    await outer.childFrames()[0].waitForFunction(() => localStorage.seed === "v1");
    assert.equal(await outer.childFrames()[1].evaluate(() => localStorage.seed), "edited");
    await all("html[data-ui-addons=dense][data-theme=dark]");
    await page.goto("https://preview.invalid/");
    await page.emulateMedia({ colorScheme: "dark" });
    await page.waitForFunction(() => matchMedia("(prefers-color-scheme: dark)").matches);
    await page.locator("html[data-theme=dark]").waitFor();
    assert.equal(await page.locator("html").getAttribute("data-theme"), "dark");
    await page.emulateMedia({ colorScheme: "light" });
    await page.locator("html[data-theme=light]").waitFor();
    assert.deepEqual(errors, []);
  });
});

test("static-inline: local deferred JS, CSS, real fetch/XHR JSON and WAV", () => {
  write("index.html", '<!doctype html><link href="./a.css?v=1" rel="stylesheet"><script defer src="a.js"></script><main id="target">Music</main>');
  write("a.css", "#target{width:127px;height:28px;color:red;color:color-mix(in srgb,red,blue)}");
  write("a.js", [
    "(async()=>{const el=document.getElementById('target');",
    "const items=await (await fetch('/items.json')).json();",
    "const wav=await (await fetch('/silent')).arrayBuffer();",
    "const x=new XMLHttpRequest();x.open('GET','/items.json');x.responseType='json';",
    "x.onload=()=>{if(x.status===200 && items[0]===x.response[0] && wav.byteLength===124 && el.offsetWidth===127){",
    ready, "}else throw Error('static')};x.send()})();",
  ].join("\n"));
  write("static.json", { project: "music", summary: "布局", entry: "index.html", scenes, responses: { "/items.json": [3], "/silent": { silent: true } } });
  cli("--static", "static.json", "--out", "static.html", "--shot", "#target");
  assert.equal(meta(read("static.html")).mode, "static-inline");
  assert.ok(verifyUiOptionsHtmlMeta(read("static.html")));
});

test("self-contained-pages and new-surface: first head script sees storage, reason mandatory", () => {
  const html = '<!doctype html><html lang="zh"><head><script>if(!localStorage.seed) throw Error("early");' + ready + '</script></head><body><main>Page</main></body></html>';
  write("page.html", html);
  write("pages.json", { project: "proj", summary: "排版", scenes: [{ ...scenes[0], page: "page.html" }, { ...scenes[1], html }] });
  cli("--pages", "pages.json", "--out", "pages.html", "--shot", "main");
  assert.equal(meta(read("pages.html")).mode, "self-contained-pages");
  assert.match(reject("pages.json", "--new-surface", " ", "--out", "empty.html"), /newSurfaceReason/);
  assert.ok(!existsSync(join(work, "empty.html")));
  cli("pages.json", "--new-surface", "新增入口", "--out", "new.html", "--shot", "main");
  assert.equal(meta(read("new.html")).newSurfaceReason, "新增入口");
  assert.equal(meta(read("new.html")).mode, "new-surface");
  assert.ok(verifyUiOptionsHtmlMeta(read("new.html")));
});

const broken = [
  ["pageerror", 'throw Error("broken");', /broken/],
  ["application access to serviceWorker", "void navigator.serviceWorker", /pageerror: .*serviceWorker/],
  ["console", 'console.error("alarm");', /alarm/],
  ["error attribute", "document.documentElement.dataset.error='bad'", /data-error/],
  ["timeout", "delete document.documentElement.dataset.ready", /Timeout/],
  ["unmapped fetch", 'fetch("/missing").catch(()=>{})', /未覆盖/],
  ["unmapped XHR", 'try{new XMLHttpRequest().open("GET","/missing")}catch{}', /未覆盖/],
  ["external image", 'new Image().src="https://example.org/remote.png"', /Content Security Policy|CSP|Loading the image|Refused/i],
  ["missing", "document.querySelector('button').remove()", /实际 0/],
  ["duplicate", "document.body.append(document.createElement('button'))", /实际 2/],
  ["zero size", "document.querySelector('button').style.display='none'", /尺寸为零/],
  ["placeholder", 'document.body.append("下方接派发栏")', /下方接/],
  ["only last viewport/theme/column", 'if(__UI_SHOT__ && innerWidth===390 && innerHeight===844 && document.documentElement.dataset.theme==="dark" && document.documentElement.dataset.scene==="1") document.body.append("（略）")', /390x844.*dark.*第 2 栏.*（略）/],
  ["lookbehind", "void /(?<=a)b/", /后行断言/],
  ["negative lookbehind", "void /(?<!x)y/", /后行断言/],
  ["decompression", "void DecompressionStream", /DecompressionStream/],
  ["color mix", "", /color-mix/, "button{color:color-mix(in srgb,red,blue)}"],
];
for (const [label, code, expected, css = ""] of broken) test("verify rejects " + label, () => {
  write("bad.html", buildUiOptionsHtml({ ...sample, css, responses: {},
    js: "document.body.append(document.createElement('button'));" + ready + code }));
  const error = reject("verify", "bad.html", "--shot", "button", "--out", "failure.html", "--timeout", "1500");
  assert.match(error, expected);
  assert.ok(!existsSync(join(work, "failure.html")));
  assert.ok(!existsSync(join(work, "failure-1-1280x800-light.png")));
});

test("isolated Git archive: apply changed files, promote approved source and preserve main", () => {
  git("init", "-q");
  git("config", "user.name", "UI Test");
  git("config", "user.email", "fixture@example.invalid");
  git("config", "core.autocrlf", "false");
  mkdirSync(join(work, "src"));
  write("src/Panel.tsx", "original\n");
  write("src/common.ts", "base\n");
  git("add", "src");
  git("commit", "-qm", "base");
  const base = git("rev-parse", "HEAD");
  write("src/Panel.v1.tsx", "first\n");
  write("src/Panel.v2.tsx", "second\n");
  write("src/common.ts", "shared\n");
  git("add", "src");
  git("commit", "-qm", "archive");
  const archiveCommit = git("rev-parse", "HEAD");
  write("archive.json", { ...sample, archiveCommit });
  cli("archive.json", "--out", "archive.html");
  assert.equal(meta(read("archive.html")).archiveCommit, archiveCommit);
  git("switch", "--detach", "-q", base);
  write("src/main.ts", "newer\n");
  git("add", "src");
  git("commit", "-qm", "independent change");
  assert.match(reject("promote", "--from", "archive.html", "--pick", "v3"), /找不到/);
  write("src/Panel.tsx", "uncommitted\n");
  assert.match(reject("promote", "--from", archiveCommit, "--pick", "v2"), /未提交/);
  assert.equal(read("src/Panel.tsx"), "uncommitted\n");
  git("restore", "src/Panel.tsx");
  write("src/Panel.v2.tsx", "private");
  assert.match(reject("promote", "--from", "archive.html", "--pick", "v2"), /冲突/);
  assert.equal(read("src/Panel.v2.tsx"), "private");
  rmSync(join(work, "src/Panel.v2.tsx"));
  cli("promote", "--from", "archive.html", "--pick", "v2");
  assert.equal(read("src/Panel.tsx"), "second\n");
  assert.equal(read("src/common.ts"), "shared\n");
  assert.equal(read("src/main.ts"), "newer\n");
  assert.ok(!existsSync(join(work, "src/Panel.v1.tsx")));
  assert.ok(!existsSync(join(work, "src/Panel.v2.tsx")));
  cli("check-clean", "src");
  git("restore", "src");
  write("src/Panel.tsx", "newer panel\n");
  git("add", "src");
  git("commit", "-qm", "competing change");
  assert.match(reject("promote", "--from", archiveCommit, "--pick", "v2"), /已修改/);
  assert.equal(read("src/Panel.tsx"), "newer panel\n");
  git("switch", "--detach", "-q", archiveCommit);
  write("src/switch.ts", "const x = 1;\nelement.dataset.uiVariant;\n");
  git("add", "src");
  git("commit", "-qm", "residue");
  assert.match(reject("promote", "--from", "HEAD", "--pick", "v1", "src"), /switch.ts:2/);
  assert.equal(read("src/Panel.tsx"), "first\n");
  write("src/Panel.v1.tsx", "temp\n");
  write("src/Panel.variant-green.css", "html[data-ui-variant] {}\n");
  write("src/foo.js", "dataset.scene\nuiVariant(0)\n");
  const hits = reject("check-clean", "src");
  for (const expected of ["Panel.v1.tsx:1", "Panel.variant-green.css:1", "data-ui-variant", "switch.ts:2", "foo.js:1", "foo.js:2"])
    assert.ok(hits.includes(expected), hits);
  for (const file of ["Panel.v1.tsx", "Panel.variant-green.css", "foo.js", "switch.ts"]) rmSync(join(work, "src", file));
  cli("check-clean", "src");
});

test("verify rejects a second navigation from the shell", () => {
  const extra = '<script>location.href="https://preview.invalid/extra"</script>';
  write("navigation.html", buildUiOptionsHtml(sample).replace("</body>", extra + "</body>"));
  assert.match(reject("verify", "navigation.html"), /未覆盖的请求：https:\/\/preview\.invalid\/extra/);
  assert.equal(verifyUiOptionsHtmlMeta(read("navigation.html")), false);
});

test("LF and CRLF sources produce identical HTML, including the JSON-encoded shim", async () => {
  async function bundle(dir, eol) {
    mkdirSync(join(work, dir));
    for (const name of ["compare_shell.mjs", "sandbox_shim.mjs", "meta_signature.mjs"]) {
      const source = readFileSync(new URL("../scripts/" + name, import.meta.url), "utf8");
      write(join(dir, name), source.replace(/\r?\n/g, eol));
    }
    const mod = await import(pathToFileURL(join(work, dir, "compare_shell.mjs")).href);
    return mod.buildUiOptionsHtml(sample);
  }
  assert.equal(await bundle("crlf", "\r\n"), await bundle("lf", "\n"));
});

test("Playwright discovery skips old packages but honors explicit directory and file overrides", () => {
  const cwd = join(work, "caller");
  const old = join(cwd, "node_modules/playwright-core");
  const current = join(work, "node_modules/playwright-core");
  // Stop at launch to test resolution independently of other installed copies and Chrome.
  for (const [dir, version] of [[old, "1.62.1"], [current, "1.64.0"]]) {
    mkdirSync(dir, { recursive: true });
    writeFileSync(join(dir, "package.json"), JSON.stringify({ name: "playwright-core", version }));
    writeFileSync(join(dir, "index.js"), 'exports.chromium = { launch() { throw Error("selected ' + version + '") } };');
  }
  write("dependency.html", buildUiOptionsHtml(sample));
  function verify(path) {
    const env = { ...process.env, PLAYWRIGHT_MODULE_PATH: path, CHROME_BIN: process.execPath };
    const result = spawnSync(process.execPath, [core, "verify", "../dependency.html"], { cwd, env, encoding: "utf8" });
    assert.equal(result.status, 1, result.error?.message);
    return result.stderr;
  }
  assert.match(verify(""), /selected 1\.64\.0/);
  assert.match(verify(join(current, "index.js")), /selected 1\.64\.0/);
  assert.match(verify(old), /1\.64\.0.*PLAYWRIGHT_MODULE_PATH.*1\.62\.1/s);
  assert.match(verify(join(cwd, "missing")), /PLAYWRIGHT_MODULE_PATH 不存在.*missing/);
});
