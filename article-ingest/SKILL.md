---
name: article-ingest
description: >
  把文章（微信公众号、含图片正文的小红书笔记等）归档进用户的 Obsidian 主库，生成正文与索引卡。用户发来文章
  链接要入库、存档、剪藏、说「帮我存一下这篇」时使用。
---

# article-ingest — 文章入库

正常入库直接调用 `scripts/article_ingest.py ingest`（文字流程只用 Python 标准库）：统一查重、取源、清理、
成稿、校验并写库；小红书图片先用固定本地 OCR（专用图片文字识别模型）识字，再分批对照原图、
修复与整理 Markdown，通过质量检查才合稿写库。
正常路径无需 agent 串联步骤；失败才处理异常。每一步以脚本输出的 JSON 为准。

**前提**：本 skill 依赖 Lightsail 上的 Obsidian 受限入口（gate，库在 sera，经 Tailscale）。
没有这条链路的机器不适用——`doctor` 会报出来，别绕过 gate 直接写库。

## 1. 选平台分支，拿到调用前缀与接线参数

先识别操作系统，只读对应分支：

- Windows：[references/windows.md](references/windows.md)
- Linux：[references/linux.md](references/linux.md)

分支里给出 `{PY}`（Python 调用前缀）和 `{WIRING}`（`--fetch … --gate …`）。下文命令里的
`{SCRIPT}` = 本 skill 目录下的 `scripts/article_ingest.py`。首次在一台机器上用、或上一次报链路
错误时，先跑 `{PY} {SCRIPT} doctor {WIRING}`，`ok: true` 再继续。

`doctor` 同时检查连通与备份：gate 的 probe（只读探针）中 `ok/status` 仅表示库可连接，
还必须有布尔值 `backup_ok: true` 才通过。失败时总体为 `ok: false / status: degraded`，退出码 1；
`checks.gate` 区分 `backup_unhealthy`（备份不健康）、`backup_unknown`（旧探针缺字段或字段非布尔，
无法确认）与 `unreachable` 等连接故障，原始状态与原因保留在 `gate_probe`。
备份不健康按 vault-ops 检查；状态未知先核对 gate 客户端/服务端合同，不从文字原因猜通过，
不删旗标、不绕过 gate。诊断通过也不代替写入时 gate 的即时检查。

## 2. 入库：`{PY} {SCRIPT} ingest <URL> {WIRING}`

`written` / `exists` 直接汇报，无需逐篇人工检查。自动核验的范围见下文，不能证明排版或转写零误差。
失败时根据诊断修复，重复出现的问题优先修脚本。

`ingest` 和默认的 `fetch` 先查分享链接，取源后发现新的文章链接或笔记 ID 再查一次。
每次都要拿全 `_raw/` 和 `Clippings/` 的名单，核对总数、路径归属和重复项，读完新增笔记后
才更新索引、清除确已删除的条目。名单不完整会报 `gate_error`，列目录或读笔记失败会保留原始原因。
任一次查重失败都以非零退出码停止，不生成草稿、不写库，失败的查重保留上次完整索引。
此时没有 `work_dir`，修好链路后重跑原命令。单独查重用 `{PY} {SCRIPT} lookup <URL> --gate …`，
只有查全且未命中才会返回 `not_found`。

公众号短帖在正文后按原顺序保留配图的微信链接。只取每项顶层的 `cdn_url`，先解 JavaScript 转义，
再解 HTML 实体，不附带水印图或分享封面。空列表正常出稿。列表缺失、结构不完整或某项没有可用
地址时，报 `convert_failed` 并指明 `picture_page_info_list`，不生成草稿。修好后重取原帖。

公众号正文只取唯一、闭合的 `#js_content`。保留页面加载前暂时隐藏的正文根，排除内层明确隐藏的
元素、脚本、样式、模板、内嵌框架和仅带 `class="rich_pages wxw-img"` 的空占位。图片优先取
`data-src`，其次取 `src`，不按像素、样式、关键词或重复地址删图。转换后逐张查顺序，在每两张图
之间及首尾按原顺序核对文字，允许空白和 Markdown 转义变化。核对后只按固定规则剪尾。
纯图片和短正文也可出稿。普通网页仍由 defuddle 选正文。微信公众号的高亮代码按每行 `code`
还原，保留数字、缩进和空行。

公众号正文公式优先取最外层 `data-formula` 里的 LaTeX。只有 MathJax 图时，按 SVG 内的
`data-mml-node="math"` 结构、字符和文字还原公式。行内用 `$…$`，独立成行或带
`\begin{aligned}` 的用 `$$…$$`。遇到无法还原的结构、缺字、公式丢失、重复或乱序就报
`convert_failed`，不生成残缺草稿。修脚本后重取，不手抄公式绕过。

公众号单格表格里，若用居中的行内块上下排两行、在上行底部画分数线，草稿写成
`(分子) ÷ (分母)`，保留中文、上下标和原有编号。同格其他公式照常转换。分式在转换中丢失、
重复或顺序变化会报 `convert_failed`。普通表格的下边框不当作分数线。

公众号「查看完整代码」提示后的单行等宽表格，行号在左列或每行开头时，按 `<br>` 换行，保留空行和
缩进。文件名和原文行号留在代码块外，跳号分段列出，便于对照正文和复制代码。普通数据表格照旧转换。
转换时若代码块丢失、重复或顺序变化，会报 `convert_failed`。

图片分支默认自动完成下载 → 本地识字 → 分批对照原图与修复排版 → 合稿 → 写库，可加
`--image-fetch ssh:<alias>` 指定下载出网。首次按平台分支安装固定 OCR 依赖；识字本身离线、
无聊天请求。最终成稿使用本机已登录的 Codex 读图模型，每批最多 6 个目标页，接受额度与耗时成本。
普通页也对照原图，复杂页在同一批中补救；不把高识字分数当完整性证明，不恢复逐页启动 agent。
接线、逐页产物与故障处理见 [转写调用](references/transcription.md)。

已经返回 `work_dir` 的入库失败，沿原目录跑 `{PY} {SCRIPT} resume <work_dir> --gate …`。它不重新查重或取源，保留已有
图片、识字证据与有效复核结果，只补缺失或失效的页；已有通过质量检查的草稿直接重试写库，
不重建导致内容冲突。旧图片草稿没有复核记录时拒绝自动写入，保留原字节，在新目录重做修订。
原文已写、REF 失败时也用 `resume`，重新 `ingest` 会命中原文而漏补 REF。
仅排查取源或转写时可加 `--draft-only`，到草稿为止不写库。

仅需草稿、排查失败或指定路径时才用 `{PY} {SCRIPT} fetch <URL> {WIRING}`；它不自动写库。
只有 `fetch --no-lookup` 可显式跳过两次查重，仅供排查取源或取草稿。要入库时用正常的 `ingest` 重新查重。
草稿及正文图片默认留在本机独立归档目录 `~/article_archive/<时间戳_链接指纹>/`，不自动清理，
不进入 iCloud；每篇的 `source.json` 对应 `images/` 与 `pages/`。可用 `ARTICLE_INGEST_WORK_ROOT`
覆盖根目录，或用 `--work` 指定单篇位置。原有缓存目录不自动搬迁，已有草稿仍可原路径继续。

多条链接逐条跑，不并发（gate 串行加锁）。按 `status` 分流：

| status | 含义 | 怎么办 |
|---|---|---|
| `exists` | 库里 `_raw/` 或 `Clippings/` 已有同一篇（微信短长链互认；小红书分享链取源后按笔记 ID 互认） | 报 `vault_paths`，结束，不重复入库 |
| `drafted` | `fetch` 抓到正文，草稿在 `work_dir` | 按需看草稿，再 `write` |
| `needs_transcription` | `fetch` 或显式 `ingest --manual-transcription` 留下图片分支 | 跑 `resume` 自动续做，或按下面的人工修复步骤处理 |
| `ocr_ready` / `transcription_failed` / `ocr_missing` | OCR 初稿可交复核 / 单独识字失败 / 缺识字环境 | 统一入口会把页级失败交视觉补救；缺环境先安装；都不表示已入库 |
| `review_failed` / `review_unavailable` / `review_required` | 对照失败、模型不可用，或缺有效复核 | 按 `pages` 与诊断修复，再 `resume`；不退回 OCR 原稿写库 |
| `deleted` | 平台已删：`infringement` 侵权投诉 / `violation` 违反规定 / `unavailable` 暂时无法查看 / `deleted_by_author` 作者删除 | 直接报删和原因，**不重试** |
| `convert_failed` | 正文边界异常、图片地址不可用、图文缺失或乱序、公式或代码恢复失败等 | 看 `detail` 中的图片序号、文字片段或结构错误，修复后重取，不写残稿 |
| `unfetchable` | `verify` 撞验证页；`network` 连不上；`thin` 非公众号页面转不出字或几乎没字，或被重定向到登录页（`detail` 写明最终地址）；`blocked` 401 或 403；`gone` 404 或 410；`empty_body` 正文清理后为空；`unknown` 未识别页面 | 报「抓不到 + reason + `detail`」，见下 |

抓不到时**不拿近似结果顶替**（搜索摘要、别处转载、模型记忆都不行），也**不改用 Exa、Jina
Reader 之类第三方抓取服务**（为什么见 `docs/decisions.md`「抓文章不依赖第三方抓取服务」）。
遇到 `verify` 默认等 60 秒重试一次，仍撞验证页再换出网。最终报 `verify` 不代表每条出网都撞验证页。
报 `thin` 时已试完全部出网。各次原因见 `attempts`，写明「重定向到登录页」的直接报要登录才能看。
`thin` 常见于靠 JS 渲染或要登录的站（知乎、掘金这类），按 [references/headless.md](references/headless.md)
的路线另说，不在这条主路里硬试。

`kind` 是 `article`（正文页）、`short`（公众号短内容，正文在页面数据里）、`page`（普通网页）或
`xhs`（小红书笔记）。
`attempts` 记录每次抓取走的哪条出网、结果和耗时，汇报时带上成功的那条。

### 图片正文分支（自动执行；以下供异常修复）

小红书先用原站移动页的数据，不经 defuddle，也不因为图片外的说明文字多就当正文齐全。脚本保留
原帖图片顺序、作者、发布日期与规范来源链接（笔记 ID，不带分享参数），不取评论与视频。

1. `{PY} {SCRIPT} images <work_dir>`：沿成功取页的出网下载到 `images/001.img` 等；可用
   `--fetch ssh:<alias>` 换一条已配置的出网。下载失败报 `image_failed` 与页码，不用空图顶替；
   链接过期时重新 `fetch --work <新目录>`，不反复重试旧图片地址。
2. `{PY} {SCRIPT} transcribe <work_dir> --collect-issues` 将缺失页识字到 `pages/001.md` 等，
   空结果、低分或公式保留诊断并继续收集疑难页，不让第一处识字失败丢掉后续页。
3. `{PY} {SCRIPT} review <work_dir>` 分批对照原图，修正错字、标题、段落、表格、公式及跨页断句，
   保存到 `reviewed/`；OCR 原稿不覆盖。仍无法辨认就报具体页码、保留原图和已通过页，不编字。
   装饰图才写 `<!-- 本页无正文文字 -->`；图表要表达关系，不能只抄标签。可加
   `--repair-pages 3 7` 强制重审指定页；换图或手改会使旧复核失效。
4. `{PY} {SCRIPT} assemble <work_dir>` 检查全部页有效复核、按序合成正文与 REF 骨架；
   `write` 再核对成稿与复核内容一致，不能绕过。已有草稿不重建；修订已入库内容另走新目录与冲突处理。
5. `resume` 自动完成上述缺失步骤并写库。文字入库，图片和转写留在本机独立归档目录，可在原帖失效后本地回看；
   不写 `_raw` 附件、不跨机同步、不承诺本机磁盘损坏后的恢复。需要在 SeraCC / sera 留图时，
   从这两台机器发起命令；在 Lightsail 发起会留在 Lightsail，应换回本机调用。

`login_required` / `source_unavailable` 表示没拿到原帖数据或有效笔记身份，换完配置的出网仍失败就
报告缺有效分享链接或登录态；不当成删除。`unsupported_content` 表示视频，不在本技能范围。
重新抓取用新工作目录（同一分钟默认目录撞上时指定 `--work`）。图片分支在目录已有 `source.json` 或
`meta.json` 时才报 `work_in_use`，续做用 `resume`。文字分支会重写同名草稿。
发布日期缺失时 `date` 是采集日，并显式记录 `published: null` 与日期依据，不冒充发布日期。

## 3. 按需看草稿（异常处理）

`work_dir` 里三个文件：`raw.md`（原文）、`ref.md`（REF 卡骨架）、`meta.json`（`raw_path` /
`ref_path` 等）。极简 A 类 REF 卡只建骨架，填标题、作者、来源链接，在「原文存档」下双链到
`_raw/` 原文。「一句话」留白给用户写，不写 AI 摘要或要点，不加主题 tag，只保留模板自带的
`zettelkastenReference`。检查草稿时只做下面两件：

1. **扫头尾残渣**：公众号正文页会剪掉阅读器横幅、「知道了 / 微信扫一扫」页脚、文末独立的
   「不喜欢」「阅读原文」、明确的推广语和投稿合作邮箱。仅在「以上，既然看到这里了…三连」固定
   推广块内连同署名一起剪；保留独立署名、编辑信息和版权声明。若还有能确认的页尾推广，删掉；**只删
   页面残渣，不改正文一个字**。拿不准的留着。图片稿由 `review` 对照原图后整理，不能直接改
   `raw.md` 绕过复核；要修订已合稿内容，用新目录重做，不增补或改写原文。
2. **路径（可选）**：默认文件名按 UTF-8 字节安全放宽（标题段 ≤ 180 字节 ≈ 60 个汉字、作者段
   ≤ 72 字节、整段文件名 ≤ 240 字节，避开 Linux/iCloud 255 字节硬上限）。只清理文件系统禁用字符
   （`\ / : * ? " < > |`）、Obsidian 链接敏感字符（`[ ] # ^ |`）、控制字符与首尾空格/点/连字符，
   保留中文标点与空格。`_raw` 与 `REF` 的 frontmatter 始终写入完整 `title:`；仅当 `REF` 标题因超
   字节上限实际被截断时才补 `aliases:`。想改短一点就改 `meta.json` 的 `raw_path` / `ref_path`
   （照库里现有 `_raw/作者-短标题-YYYYMMDD.md`、`REF-短标题-作者.md`），并同步改 `ref.md`
   「## 原文存档」下的 `[[…]]`——`write` 会校验两者一致和文件名 ≤ 240 UTF-8 字节。

## 4. 写：`{PY} {SCRIPT} write <work_dir> --gate …`

先建 `_raw/` 再建 REF。按 `status` 分流：

- `written`：两份的结果是 `created` 或 `existed`（同路径同内容，重跑无副作用），成功。
- `invalid_draft`：按 `problems` 改草稿再跑（`[[…]]` 与 `raw_path` 不一致、source 对不上等）。
- `conflict`：该路径已有**不同内容**的笔记。gate 永不覆盖；报给用户，由她决定改名重写还是放弃。
  前一步已建成的 `_raw` 不回滚（REF 可以换名再写）。
- 退出码 2（`backup_unhealthy`、`obsidian_offline`、`unreachable` 等）：链路没就绪，草稿留在
  `work_dir`，报原因，稍后原样重跑 `write`。`backup_unhealthy` 表示库备份检查失败（如快照过期、失败旗标），按
  vault-ops 的备份检查处理，不要绕过。

## 5. 汇报

一两句：入库了哪篇（标题、作者、发布日期或「发布日期未知」）、两个 vault 路径、走的哪条出网；
图片正文带总页数、OCR/复核的状态、补救页和实际模型调用次数；分开报告识字、质量检查和写库，
不把自动复核说成人工逐字核验或零误差。抓不到的给原因分类和缺什么。

## 退出码

`0` 当前步骤完成（drafted / needs_transcription / images_ready / transcribed / ocr_ready / reviewed / written / exists）；`needs_transcription`
只是交给读图环节，不代表已入库。`1` 拒绝或抓不到（deleted、unfetchable、conflict、
invalid_draft / transcription_failed / review_failed / review_required）；`2` 链路未就绪；`3` 用法或配置错误（缺 OCR/复核环境、缺 `winexec`/`scp`、没给 `--fetch` / `--gate`、在 Windows 上
用 `local` 抓取）。
