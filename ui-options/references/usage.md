# 接入离线对比页

各项目保留自己的构建命令和真入口。公共层只负责封装、沙箱、核验、截图和还原。以下在业务仓运行，`<core>` 指本技能的 `scripts/ui-options-core.mjs`。配置中的文件相对 JSON 所在目录，输出相对当前目录。

## 打包和核验

```sh
node <core> build config.json --out compare.html --shot ".editor-models"
node <core> build config.json --static --out compare.html --shot "#player"
node <core> build config.json --pages --out compare.html --shot "article"
node <core> build config.json --new-surface "首次增加收藏面板" --out compare.html --shot "#favorites"
```

没有桌面 Chrome 的构建机在 build 加 `--bundle-only --out pending.html`。只带走待检单文件，在看板机运行
`node <core> verify pending.html --out compare.html --shot "#player"`。省略 `--out` 时通过后原地更新。
待检包没有核验记录和摘要，不能交付。跨机只带允许离开项目的样例和代码，不能带真实私有数据。

只打包需要 Node 20+。核验另需本机 Chrome（可用 `CHROME_BIN` 指定）和 **playwright-core 1.x 正式版，最低 1.64.0**。
旧版在拦截 Service Worker 注册时会读取沙箱禁止访问的 `navigator.serviceWorker`，导致正常页面也报错。

- 默认从当前项目、技能目录的 Node 模块搜索路径、Node 和 Codex 运行时、`~/.cache/ui-options/node_modules` 中
  依次选取首个可用的兼容包。旧版或损坏的包会跳过。核验过程不联网安装依赖。
- 若都没有，可在项目中安装，或在 PowerShell / Bash 运行
  `npm install --prefix "$HOME/.cache/ui-options" --ignore-scripts playwright-core@1.66.1`，供多个项目共用。
- 设置 `PLAYWRIGHT_MODULE_PATH` 后只用指定的包目录或入口文件（`index.js`、`index.mjs`）。
  路径错误或版本不符时直接报错，清除此变量即可恢复自动查找。

回归在技能仓运行 `node --test ui-options/tests/core.test.mjs`。

## 公共字段与入口

```json
{
  "project": "demo",
  "summary": "这次只改选中标记，其余和线上一样。使用虚构记录。",
  "archiveCommit": null,
  "scenes": [
    {"id":"v1", "title":"浅底", "note":"更醒目，占色多", "route":"/editor?tab=main", "localStorage":{"demo":"yes"}},
    {"id":"v2", "title":"底线", "note":"更轻，容易漏看", "route":"/editor?tab=main", "sessionStorage":{"draft":"1"}}
  ],
  "addons": [{"id":"compact", "label":"缩小间距"}]
}
```

给这份配置补上以下一种输入。场景的 `id` 也可写作 `variant`。可提取的存档要填完整 40 位提交号，CLI 也可用 `--archive-commit`。

- **app-root** 默认。加入项目构建的 `css` 和 `js` 字符串。JS 作为模块挂载到 `#root`，只打包一次。
  项目脚本可直接 `import { buildUiOptionsHtml, verifyUiOptionsHtml } from "<core>"`，
  `const html = buildUiOptionsHtml({ ...config, css, js })`，再 `await verifyUiOptionsHtml(html, { out, shot })`。
- **static-inline** 用 `--static`，加 `"entry":"index.html"`。本地 stylesheet 和脚本随入口内联，根相对路径以 `root` 为准（默认配置目录）。
  `"responses":{"/items.json":[1,2],"/ping":{"text":"ok","contentType":"text/plain"},"/clip.wav":{"silent":true}}` 按路径含查询串精确匹配 fetch 和 XHR。场景的 responses 可替换公共表。图片、字体、CSS 引用和模块依赖需项目预先内联。
- **self-contained-pages** 用 `--pages`，每栏加 `"page":"v1.html"` 或 `html` 字符串。输入由项目自己构建的自包含整页。
- **new-surface** 仅仓库还没有对应页面时使用，传非空原因，输入为应用构建结果或各栏整页。取不到已有页面不能改走此模式。

项目入口读 `document.documentElement.dataset` 的 `scene`（从 0 开始）、`uiVariant`、`theme` 和 `uiAddons`（空格分隔，CSS 用 `[data-ui-addons~="compact"]`）。
主题变化还会收到来自 parent 的字符串消息。路由适配器读 `window.__uiLocation` 和 `history.state`，监听 `popstate`，原生 location 仍是 about:srcdoc。
图表按 `window.__UI_SHOT__` 关闭脚本动画。应用就绪并滚到真实落点后设置 `document.documentElement.dataset.ready = "true"`，
失败写 `dataset.error`。静态页可在配置里提供模块脚本 `readyScript` 等待业务信号再置位。核验超时默认 10000 毫秒，可传 `--timeout`。

核验在离线、不透明源的桌面和手机视口中分别打开深浅两色。截图选择器每栏须唯一且有可见面积，裁图保留当前滚动位置，
例如 `compare-1-390x844-dark.png`。有一项失败就不写新结果。Safari 15 检查是脚本和样式静态筛查。
打包时外壳和沙箱函数源码统一用 LF，同一份输入在 LF 和 CRLF 检出中生成相同的待检文件。
`verifyUiOptionsHtmlMeta(html)` 返回布尔值，`computeUiOptionsContentSha256(html)` 按 v1 合同归一 CRLF、替换元信息块后计算摘要。
摘要可发现内容漂移，不能证明作者身份。只提取来自可信仓库的存档。

## 从存档实施

```sh
node <core> promote --from compare.html --pick v2 src
node <core> promote --from refs/ui-options/example --pick v2 src
node <core> check-clean src web/components
```

前两行任选一种。存档引用须在本仓可读，建议每份存档只放本次改动。在干净实施树将共同起点之后的存档差异应用到工作区，
不切分支、不提交。可传目录限定范围。并列文件如 `Panel.v2.tsx` 会覆盖 `Panel.tsx` 并移除同组其他变体。
推荐 `v1`、`v2` 或 `variant-名称`，支持 tsx、ts、jsx、js、css。若当前分支也改了相关文件，先解决冲突。
用条件分支试验的源码需要人工收敛。守卫报错时已提取的文件留在工作区，按列出的文件和行号清理，重跑 `check-clean` 和项目测试后交付。
