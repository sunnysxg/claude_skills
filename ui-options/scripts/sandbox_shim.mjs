// Serialized into srcdoc before the project's first script. No dependencies on the Node scope.
export function sandbox(scene, responses, theme, addons, shot) {
  const root = document.documentElement;
  const data = root.dataset;
  const fail = error => { data.error = String(error); };
  addEventListener("error", e => fail(e.message || "子资源加载失败"), true);
  addEventListener("unhandledrejection", e => fail(e.reason));
  addEventListener("securitypolicyviolation", e => fail("CSP: " + e.blockedURI));
  function applyTheme(value) {
    if (value !== "light" && value !== "dark") return;
    data.theme = value;
    root.style.colorScheme = value;
  }
  applyTheme(theme);
  Object.assign(data, { uiVariant: scene.id, scene: scene.index, uiAddons: addons });
  addEventListener("message", ({ source, data: message }) => {
    if (source !== parent) return;
    if (message?.type === "ui-addons") data.uiAddons = message.value;
    else applyTheme(message?.type === "set-theme" ? message.theme : message);
  });
  window.__UI_SHOT__ = shot || data.uiShot === "true";
  if (window.__UI_SHOT__) {
    data.uiShot = "true";
    const style = document.createElement("style");
    style.textContent = "html[data-ui-shot],html[data-ui-shot] *,html[data-ui-shot] *::before,html[data-ui-shot] *::after{animation:none!important;transition:none!important;scroll-behavior:auto!important}";
    document.head.append(style);
  }

  function memoryStorage() {
    const map = new Map();
    const methods = {
      get length() { return map.size; },
      key: n => [...map.keys()][n >>> 0] ?? null,
      getItem: k => map.get(String(k)) ?? null,
      setItem(k, v) { map.set(String(k), String(v)); },
      removeItem(k) { map.delete(String(k)); },
      clear() { map.clear(); },
    };
    return new Proxy(Object.create(Storage.prototype), {
      get: (target, key) => Object.prototype.hasOwnProperty.call(methods, key) ? methods[key]
        : map.has(key) ? map.get(key) : Reflect.get(target, key),
      set(_, key, value) { methods.setItem(key, value); return true; },
      deleteProperty(_, key) { methods.removeItem(key); return true; },
      has: (_, key) => key in methods || map.has(key),
      ownKeys: () => [...map.keys()],
      getOwnPropertyDescriptor: (_, key) => map.has(key)
        ? { configurable: true, enumerable: true, writable: true, value: map.get(key) } : undefined,
    });
  }
  for (const name of ["localStorage", "sessionStorage"]) {
    try { void window[name].length; }
    catch (error) {
      if (error.name !== "SecurityError") throw error;
      Object.defineProperty(window, name, { configurable: true, value: memoryStorage() });
    }
    for (const [key, value] of Object.entries(scene[name] || {})) window[name].setItem(key, value);
  }

  // Location is unforgeable in srcdoc. Expose an explicit URL for routers and keep relative links in sync.
  const origin = "https://preview.invalid";
  const url = window.__uiLocation = new URL(scene.route || "/", origin);
  const base = document.createElement("base");
  document.head.prepend(base);
  const stack = [{ href: url.href, state: null }];
  let index = 0;
  Object.defineProperties(history, {
    state: { get: () => stack[index].state },
    length: { get: () => stack.length },
  });
  function sync(notify) {
    base.href = url.href = stack[index].href;
    data.uiRoute = url.pathname + url.search + url.hash;
    if (notify) dispatchEvent(new PopStateEvent("popstate", { state: history.state }));
  }
  sync(false);
  for (const key of ["pushState", "replaceState"]) {
    history[key] = (state, _, path) => {
      const next = path == null ? url : new URL(path, url);
      if (next.origin !== origin) return;
      const changed = next.href !== url.href;
      if (key === "pushState") {
        index++;
        stack.length = index;
      }
      stack[index] = { href: next.href, state };
      sync(changed);
    };
  }
  history.go = delta => {
    const next = index + Number(delta);
    if (stack[next] && next !== index) { index = next; sync(true); }
  };
  history.back = () => history.go(-1);
  history.forward = () => history.go(1);
  HTMLFormElement.prototype.requestSubmit = function (submitter) {
    if (!this.noValidate && !submitter?.formNoValidate && !this.reportValidity()) return;
    const init = { cancelable: true, bubbles: true, submitter: submitter ?? null };
    const event = typeof SubmitEvent === "function" ? new SubmitEvent("submit", init) : new Event("submit", init);
    if (!("submitter" in event)) Object.defineProperty(event, "submitter", { value: init.submitter });
    this.dispatchEvent(event);
  };
  document.addEventListener("click", e => {
    if (e.defaultPrevented || !(e.target instanceof Element)) return;
    const link = e.target.closest("a[href]");
    if (link) {
      e.preventDefault();
      const next = new URL(link.getAttribute("href"), url);
      if (next.origin === origin) history.pushState(null, "", next);
    }
    const button = e.target.closest("button,input");
    if (button?.form && (button.type === "submit" || button.type === "image")) {
      e.preventDefault();
      button.form.requestSubmit(button);
    }
  });
  document.addEventListener("auxclick", e => { if (e.target.closest?.("a[href]")) e.preventDefault(); });

  if (!responses) return;
  const nativeFetch = window.fetch.bind(window);
  function lookup(input) {
    const target = new URL(input instanceof Request ? input.url : input, url);
    if (/^(data|blob):$/.test(target.protocol)) return target;
    const key = target.origin === origin ? target.pathname + target.search : target.href;
    if (!Object.prototype.hasOwnProperty.call(responses, key)) {
      fail("未覆盖的离线请求 " + key);
      throw Error(data.error);
    }
    const entry = responses[key];
    if (entry?.silent === true) {
      // 10 ms of mono 8-bit PCM, 8 kHz.
      const bytes = Uint8Array.from(atob("UklGRnQAAABXQVZFZm10IBAAAAABAAEAQB8AAEAfAAABAAgAZGF0YVAAAAA="), c => c.charCodeAt(0));
      const wav = new Uint8Array(124).fill(128);
      wav.set(bytes);
      return new Blob([wav], { type: "audio/wav" });
    }
    const raw = typeof entry?.text === "string" && entry.contentType;
    return new Blob([raw ? entry.text : JSON.stringify(entry)], { type: raw || "application/json" });
  }
  window.fetch = async (input, init) => {
    const result = lookup(input);
    return result instanceof URL ? nativeFetch(result, init) : new Response(result);
  };
  // Use native XHR for responseType, progress, events and abort. Only a local blob ever reaches send().
  const open = XMLHttpRequest.prototype.open;
  XMLHttpRequest.prototype.open = function (method, path, async = true) {
    const response = lookup(path);
    if (response instanceof URL) return open.call(this, method, response.href, async);
    const href = URL.createObjectURL(response);
    this.addEventListener("loadend", () => URL.revokeObjectURL(href), { once: true });
    return open.call(this, "GET", href, async);
  };
}
