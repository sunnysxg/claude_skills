import { readFileSync } from "node:fs";
import { resolve, dirname } from "node:path";
import { sandbox } from "./sandbox_shim.mjs";
import { json, metaTag, validateIdentity } from "./meta_signature.mjs";

const read = path => readFileSync(path, "utf8");
// Function.toString preserves checkout CRLF. Normalize before JSON can escape the shim's CRs.
const scriptSource = fn => fn.toString().replaceAll("\r\n", "\n");
const safeScript = text => text.replace(/<\/script/gi, "<\\/script");
const safeStyle = text => text.replace(/<\/style/gi, "<\\/style");

function attribute(tag, name) {
  const match = tag.match(new RegExp("\\s" + name + "\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)'|([^\\s>]+))", "i"));
  return match && (match[1] ?? match[2] ?? match[3]);
}

function inline(entry, root) {
  function load(url) {
    if (/^(?:\w+:|\/\/)/.test(url)) throw Error("需要本地 CSS/JS：" + url);
    const path = decodeURIComponent(url.split(/[?#]/)[0]);
    return read(path.startsWith("/") ? resolve(root, "." + path) : resolve(dirname(entry), path));
  }
  return read(entry).replace(/<!--[\s\S]*?-->|<script\b([^>]*)>[\s\S]*?<\/script\s*>|<link\b[^>]*>/gi, (tag, attrs) => {
    if (tag.startsWith("<!--")) return tag;
    if (attrs !== undefined) {
      const src = attribute(tag.slice(0, tag.indexOf(">")), "src");
      if (!src || src.startsWith("data:")) return tag;
      // Keep native defer/async and module execution order.
      const code = Buffer.from(load(src)).toString("base64");
      return tag.replace(/\ssrc\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)/i,
        ' src="data:text/javascript;base64,' + code + '"');
    }
    if (attribute(tag, "rel")?.toLowerCase() !== "stylesheet") return tag;
    const media = attribute(tag, "media");
    return "<style" + (media ? ' media="' + media.replaceAll('"', "&quot;") + '"' : "") + ">" +
      safeStyle(load(attribute(tag, "href"))) + "</style>";
  });
}

function splitPage(html) {
  // Insert before any executable markup, including head scripts. Support omitted head/html tags.
  const leading = /^(?:\s|<!--[\s\S]*?-->|<!doctype[^>]*>)*/i.exec(html)[0];
  const rest = html.slice(leading.length);
  const start = /^<html\b[^>]*>/i.exec(rest)?.[0] || "";
  const head = /^(?:\s|<!--[\s\S]*?-->)*<head\b[^>]*>/i.exec(rest.slice(start.length))?.[0] || "";
  return [leading + (start || "<html>") + (head || "<head>"), rest.slice(start.length + head.length)];
}

export function buildUiOptionsHtml(config, dir = process.cwd()) {
  const { project, summary, archiveCommit = null, mode = "app-root", newSurfaceReason = null,
    addons = [], scenes, responses, css, js } = config;
  if (!summary?.trim() || !scenes?.length) throw Error("需要 summary 和 scenes");
  const identity = { schema: "taskboard-ui-options/v1", project, mode, newSurfaceReason, archiveCommit,
    variants: scenes.map(s => s.id ?? s.variant) };
  validateIdentity(identity);
  const pages = mode === "self-contained-pages" || (mode === "new-surface" && js == null);
  let shared;
  if (mode === "static-inline") shared = splitPage(inline(resolve(dir, config.entry), resolve(dir, config.root ?? ".")));
  else if (!pages) {
    if (!js?.trim() || typeof css !== "string") throw Error("需要构建出的 css 和 js");
    shared = splitPage('<!doctype html><html><head><style>' + safeStyle(css) +
      '</style></head><body><div id="root"></div><script type="module">' + safeScript(js) + '</script></body></html>');
  }
  const items = scenes.map(({ title, note, route = "/", localStorage, sessionStorage, html, page, responses }, index) => {
    if (!title?.trim() || new URL(route, "https://preview.invalid").origin !== "https://preview.invalid")
      throw Error("需要场景标题与站内路径");
    return { id: identity.variants[index], index, title, note, route, localStorage, sessionStorage, responses,
      page: pages ? splitPage(html ?? read(resolve(dir, page))) : undefined };
  });
  for (const addon of addons) if (!/^[\w-]+$/.test(addon.id) || !addon.label) throw Error("需要微调 id 和 label");
  const payload = { identity, summary, scenes: items, shared, addons, responses: responses ?? (mode === "static-inline" ? {} : null),
    shim: scriptSource(sandbox), readyScript: config.readyScript && safeScript(config.readyScript) };
  return '<!doctype html><html lang="zh-CN"><meta charset="utf-8">' +
    '<meta name="viewport" content="width=device-width,initial-scale=1">' +
    '<meta http-equiv="Content-Security-Policy" content="default-src \'none\'; script-src \'unsafe-inline\' data: blob:; style-src \'unsafe-inline\' data:; img-src data: blob:; font-src data: blob:; media-src data: blob:; connect-src data: blob:; frame-src about:; form-action \'none\'">' +
    '<title>界面方案对比</title>' + metaTag(identity) + '<style>' + styles + '</style>' +
    '<body><header><div><h1></h1><p id="reason" hidden></p></div><button id="size">手机宽度</button><button id="theme"></button></header>' +
    '<main></main><footer hidden></footer><template><section><article><div><h2></h2><p></p></div><button>重置</button></article>' +
    '<iframe sandbox="allow-scripts"></iframe></section></template>' +
    '<script type="application/json" id="ui-payload">' + json(payload) + '</script><script>(' + scriptSource(shell) + ')()</script></body></html>';
}

function shell() {
  const find = selector => document.querySelector(selector);
  const bundle = JSON.parse(find("#ui-payload").textContent);
  const root = document.documentElement;
  const params = new URLSearchParams(location.search);
  const system = matchMedia("(prefers-color-scheme: dark)");
  const shot = params.get("ui-shot") === "1";
  if (shot) root.dataset.uiShot = "true";
  const frames = [];
  const broadcast = message => frames.forEach(frame => frame.contentWindow.postMessage(message, "*"));
  let selected;
  function apply(value) {
    if (value === "dark" || value === "light") selected = value;
    const theme = selected || (system.matches ? "dark" : "light");
    root.dataset.theme = theme;
    find("#theme").textContent = theme === "dark" ? "浅色" : "深色";
    broadcast(theme);
  }
  apply(params.get("theme"));
  system.addEventListener("change", () => apply());
  find("#theme").onclick = () => apply(root.dataset.theme === "dark" ? "light" : "dark");
  find("#size").onclick = e => {
    e.target.textContent = root.classList.toggle("phone") ? "铺满栏宽" : "手机宽度";
  };
  addEventListener("message", ({ source, data }) => {
    const theme = data?.type === "set-theme" ? data.theme : data;
    if (source === parent && (theme === "dark" || theme === "light")) apply(theme);
  });
  find("h1").textContent = bundle.summary;
  if (bundle.identity.newSurfaceReason) {
    find("#reason").hidden = false;
    find("#reason").textContent = "全新界面底稿预览（仓库尚无现成页面）：" + bundle.identity.newSurfaceReason;
  }
  let addons = "";
  for (const option of bundle.addons) {
    const label = document.createElement("label");
    const input = document.createElement("input");
    input.type = "checkbox";
    input.value = option.id;
    input.onchange = () => {
      addons = [...document.querySelectorAll("footer :checked")].map(el => el.value).join(" ");
      broadcast({ type: "ui-addons", value: addons });
    };
    label.append(input, option.label);
    find("footer").hidden = false;
    find("footer").append(label);
  }
  for (const { page, responses, ...scene } of bundle.scenes) {
    const section = find("template").content.firstElementChild.cloneNode(true);
    const frame = section.querySelector("iframe");
    frame.title = section.querySelector("h2").textContent = scene.title;
    section.querySelector("p").textContent = scene.note || "";
    const [before, after] = page || bundle.shared;
    const reset = () => {
      const args = [scene, responses ?? bundle.responses, root.dataset.theme, addons, shot];
      const literal = JSON.stringify(args).replaceAll("<", "\\u003c");
      const end = "<" + "/script>";
      frame.srcdoc = before + '<meta name="viewport" content="width=device-width,initial-scale=1"><script>(' +
        bundle.shim + ")(..." + literal + ")" + end + after +
        (bundle.readyScript ? '<script type="module">' + bundle.readyScript + end : "");
    };
    frame.onload = () => {
      frame.contentWindow.postMessage(root.dataset.theme, "*");
      frame.contentWindow.postMessage({ type: "ui-addons", value: addons }, "*");
    };
    section.querySelector("button").onclick = reset;
    reset();
    frames.push(frame);
    find("main").append(section);
  }
}

const styles = [
  "*{box-sizing:border-box} html{--bg:#f3f5f8;--paper:white;--ink:#152238;--muted:#55647a;--line:#d6dde7;--accent:#1b6860}",
  "html[data-theme=dark]{color-scheme:dark;--bg:#13191e;--paper:#1d252e;--ink:#f4f7fa;--muted:#b5c1d1;--line:#394757;--accent:#83dbcb}",
  "body{margin:0;background:var(--bg);color:var(--ink);font:14px/1.5 system-ui,sans-serif}",
  "header,article,footer{display:flex;gap:10px;align-items:center;padding:14px 18px;flex-wrap:wrap}",
  "header div,article div{flex:1 1 200px;overflow-wrap:anywhere}h1,h2,p{margin:0}h1{font-size:18px}h2{font-size:16px;color:var(--accent)}p{color:var(--muted)}",
  "#reason{margin-top:6px;color:#713900;background:#ffe5ae;padding:6px 12px;border-radius:6px;font-weight:bold}",
  "button{font:inherit;cursor:pointer;color:inherit;border:1px solid var(--line);border-radius:8px;padding:6px 12px;background:var(--paper)}button:hover{border-color:var(--accent)}",
  "main{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,450px),1fr));gap:14px;padding:0 14px}",
  "section{display:flex;flex-direction:column;background:var(--paper);min-width:0;overflow:hidden;border:1px solid var(--line);border-radius:12px}",
  "article{flex:1;border-bottom:1px solid var(--line)}iframe{display:block;border:none;width:100%;height:max(540px,calc(100vh - 220px));margin:auto}",
  ".phone iframe{width:390px} .phone section{overflow:auto}footer[hidden]{display:none}label{cursor:pointer}input{accent-color:var(--accent);margin-right:6px}",
  "@media(max-width:600px){main{padding:0}section{border:0;border-radius:0}header,article{padding:10px}header div{flex-basis:100%}}",
  "html[data-ui-shot] iframe{position:fixed;inset:0;width:100vw;height:100vh;z-index:1;background:var(--paper)}",
].join("\n");
