# claude_skills

我自己日常使用的 agent skills（Claude Code / Cursor / Codex / Antigravity / OpenCode 等平台通用），实现诸如「看下我和 Antigravity
聊过的那件事」「帮我把这篇文章存进笔记库」等短指令。

命名与路径规范见 **[conventions.md](conventions.md)**：所有跨项目路径一律 `~` 开头，
两台 Windows + Linux 集群共用同一份 skill。
仓库内 agent 的安全与并行约定见 [AGENTS.md](AGENTS.md)；本仓的决策记录（拍过板、有被否选项的）
在 [docs/decisions.md](docs/decisions.md)，格式与门限见 conventions.md §13。

项目规则正文统一维护在 `AGENTS.md`，同目录 `CLAUDE.md` 只留导入与守卫两行；新建和收口
都沿用这一形态，不向指针追加项目偏好。总纲见 [Ethos 的机械约定](global/ETHOS.md#机械约定)，
两行指针模板与加载模式差异见 [跨平台共存策略](neat-freak/references/agent-paths.md#跨平台共存策略)。
用户级全局适配链保持下文的部署方式。

## Skills

| Skill | 说明 |
|-------|------|
| `article-ingest` | 文章入 Obsidian 主库。`ingest` 先查重，取源后发现新链接再查。查重失败立即停止，残缺名单不覆盖索引。公众号短帖按原顺序保留每张配图的微信链接，排除水印和分享封面，列表读不全就停止出稿。公众号正文只取 `#js_content`，逐张保留原图链接，按图片之间的文字顺序核验，缺图、缺字或乱序报 `convert_failed`，不出残稿。剪掉文末「不喜欢」等按钮、固定签名推广和投稿合作邮箱，保留独立署名，公式优先取原页 LaTeX，只有 MathJax 图时按 SVG 结构还原为 `$…$` / `$$…$$`，还原失败则停止，单格表格里用上下两行和横线排出的分式写成 `(分子) ÷ (分母)`，保留上下标。语法高亮代码和「查看完整代码」下的带行号等宽表格转为代码块，保留换行、缩进，行号放在块外。默认文件名按 UTF-8 字节安全放宽（标题 ≤ 180 字节、作者 ≤ 72 字节、整段 ≤ 240 字节），保留可读标点并写入完整 `title:`，仅实际截断时补 `aliases:`。小红书先用本地 OCR 识字，再由已登录的 Codex 分批对照原图、修复表格、公式及 Markdown 排版，通过质量检查才写。首次用 `setup_ocr.py` 安装识字依赖。图片留在本机 `~/article_archive/`，文字只新建 `_raw/` 与 REF 骨架。已有工作目录用 `resume` 续做或补写 REF。[操作与边界](article-ingest/SKILL.md) |
| `grilling` | 把一个计划/想法组织成设计树，按轮追问用户直到达成共同理解；每题带推荐答案，事实自查不问用户 |
| `hv-analysis` | 用横纵分析法研究产品、公司、概念或人物，产出带来源的 Markdown 报告，并在环境已有依赖时安全生成 PDF；不自动触发，用 `/hv-analysis` 显式调用 |
| `neat-freak` | 点名才跑：整理项目文档、规则与记忆，与代码对齐；也供每周文档整理卡使用 |
| `mmd-explain` | 用 Mermaid 图示解释（`.mmd` + PNG，默认输出到项目 `docs/diagrams/` 并随项目文档纳入 Git）；Windows/Linux 分别使用 PowerShell/Bash renderer |
| `session-search` | 直接搜 Claude、Codex、Antigravity、Cursor 的[原始对话记录](session-search/SKILL.md)，不用事先归档；在看板项目机上连模型机的 Claude 记录一起搜，给出时间、原话片段、看板卡号和续聊命令 |
| `steelman` | 双向钢人压力测试：复述用户立场（Rapoport 法则，不阻塞）→ 正反最强论证 → 关键变量 → 只问一题（等回答）→ 给判断；立场不清先转 grilling；反谄媚机制 |
| `taskboard` | 操作 SeraCC 与无影待办看板。按卡号读正文和评论时，`taskctl` 自动跨板并标明来源。认领、改状态和发评论在目标看板用 `taskctl`，建卡落点、双边查找与数据边界见 [跨看板路由](taskboard/references/cross-board.md)。默认等待认领、待立项例外、共同讨论可留空验收标准和跨项目挂父卡见 [建卡规则](taskboard/SKILL.md#建卡)。给已有卡补挂父卡并同时选对接人，见 [旧卡补挂与交接](taskboard/references/fork-cli.md#旧卡补挂与交接)。子卡停住时父卡怎么处理见 [子卡停住](taskboard/references/fork-cli.md#子卡停住)，子卡全部结了怎么汇报见 [家族收口](taskboard/references/fork-cli.md#家族收口)。Antigravity 写入与终端续聊见 [会话归属与写入方标识](taskboard/SKILL.md#会话归属与写入方标识)。卡片描述和评论的公式写法见 [正文中的 LaTeX 公式](taskboard/SKILL.md#正文中的-latex-公式)。SKILL.md 保留通用规矩与按 prompt 原文判轮次的路由，普通调研材料的目录、网页入口和提交边界见「材料交付」。人手交付、讨论卡交回、原理留档页各在 `references/`，验收标准怎么写见 [两层验收标准](taskboard/SKILL.md#两层验收标准)，交付时怎么交见 [交汇报](taskboard/SKILL.md#交汇报)。自动轮以当轮派发或投递指令为准 |
| `ui-options` | 要比较界面或「做个 demo」时，在业务源码做变体，共用一页离线预览。只有尚无页面才用 `--new-surface` 说明原因。用 Chrome 和 playwright-core（1.x 正式版，最低 1.64.0）核验后在选项里嵌入局部截图，选定后用 `promote` 提取源码、`check-clean` 查残留。见[交付方式](ui-options/SKILL.md)和[跨项目命令](ui-options/references/usage.md) |
| `zettel-distill` | 点名才跑。从本次会话精选 ≤3 条概念或判断，实查编号后提议挂到哪张卡下或另开新根，逐条说明邻近卡为什么相关。只在必要时建议升号或下沉，跨树共享的论据只打双链。用户拍板后经本机 `vault-ops` 写入并回读，不回即不提卡 |

## 部署

- Claude Code 和 OpenCode 从 `~/.claude/skills` 读取技能。Windows 用下方快照部署时，把源码克隆到别处，
  留出该路径供发布脚本创建目录联接。直接使用源码时才把仓库克隆到这里。
- 安装集合由 [skills.manifest.json](skills.manifest.json) 声明，包括每个 skill 的目标客户端与
  支持平台；同步器不再扫描所有目录猜测 skill。
- `sync.local.json` 是可选且不入 Git 的 machine override，推荐放仓外
  `~/.claude/skills-runtime/sync.local.json`（快照运行时优先，直接运行源码时仓内配置优先）。需要稳定自定义
  `machine_id`、改安装根、关闭某个客户端/skill，或声明本机私有技能（`local_skills`）时，可参考
  [sync.local.example.json](sync.local.example.json)；完全采用 manifest 默认值时无需创建。
  关闭只停止管理该入口，不自动删除已有链接。
- 本机规则只维护一份。把 UTF-8 Markdown 放在仓外，例如 `~/.claude/local-rules/machine-facts.md`，
  将示例的 `local_rules` 条目合入本机配置并设 `"enabled": true`。只写凭据的使用约定，不写凭据值。
  运行下方同步命令后，Claude Code 和 Codex 各自得到独立受管块，Cursor 和 Antigravity
  各自得到独立规则文件。以后只改源文件再同步。原来手抄的内容不会自动删除，首次迁移时核对后去重。
  详见[本机私有规则](docs/sync-design.md#本机私有规则)。
- Windows 只读版本快照部署（将源码主检出与运行态解耦）：

  ```powershell
  # 预览（零磁盘修改）
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy_skills.ps1 -DryRun
  # 发布当前 HEAD（或 CODEX_TASKBOARD_DEPLOY_TARGET_HEAD）到只读快照并自动刷新四端
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy_skills.ps1
  # 回退到任意历史提交
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy_skills.ps1 -TargetHead <commit-sha>
  ```

  脚本用 `git archive` 导出不含 `.git` 的不可变只读快照到 `~/.claude/skills-runtime/releases/<releaseId>`：
  无启用 `local_skills` 时 `<releaseId>` 为 `<12位短SHA>`；若配置了启用的 `local_skills`，则按
  v1 确定性 SHA-256 合同计算内容指纹并命名为 `<12位短SHA>-<8位指纹>`，将私有技能以真实只读文件
  叠加拷贝进快照（跳过 `__pycache__`/`.git`/`.DS_Store`/`Thumbs.db`/`*.pyc`/`*.pyo`），并在
  `.deploy-meta.json` 写入 `commit`、`localSkillsHash` 与 `localSkills`。随后安全切换
  `~/.claude/skills` 目录联接（若目标为普通真实目录则 fail-closed 报错，不覆盖），调用新快照内的
  `sync_skills.ps1 -Command Sync -Scope All -RepairLinks`（自动带上本机 `sync.local.json`，
  将 Cursor/Codex 联接和 `~/.gemini/config/skills.json` 的单条 `include_only` 原地更新到新快照、
  纳入已叠加的私有技能），最后按 `-KeepReleases`（默认 5）清理更旧快照且永不删除当前活跃版本。
  部署后直接运行 `~/.claude/skills/scripts/sync_skills.ps1 -Command Doctor` 不传参也能自动找到
  `~/.claude/skills-runtime/sync.local.json` 并完成四端自检。
  私有技能从本机配置的 `source` 打包，工作树里被忽略的同名副本不会随提交发布。
  [在隔离快照中核对私有技能](docs/sync-design.md#隔离核对私有技能)时，分别指定临时发布根和临时联接。
  工作轮只能改候选树时，已验证的本机补丁可通过[看板发布交接](docs/sync-design.md#看板发布交接)随版本生效。
  提交说明只引用本机交接单的编号和摘要。发布器核验实际入口、客户端和离线用例后才替换私有源，保留原目录。
- Windows 上也可直接对当前目录预览、同步或检查 Cursor、Codex 与 Antigravity：

  ```powershell
  # 仅在需要 machine override 时执行下一行
  Copy-Item sync.local.example.json sync.local.json
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/sync_skills.ps1 -Command Sync -DryRun
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/sync_skills.ps1 -Command Sync
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/sync_skills.ps1 -Command Doctor
  ```

  默认 `Scope=All`，同时同步 skill 与全局规则投影；可用 `-Scope Skills` / `-Scope Rules`
  单独处理。Cursor skill 目标为 `~/.cursor/skills`，Codex 官方用户级 skill 目标为
  `~/.agents/skills`，脚本逐 skill 创建目录联接、不覆盖已有真实目录；Antigravity 在
  Windows 上不跟随目录联接，同步器改由维护 `~/.gemini/config/skills.json` 中指向本仓的
  `include_only` 条目（保留同文件内其他条目及 `~/.gemini/config/skills/` 下已有真实目录）。
  `Doctor` 还会顺带检查本机 Git 全局 `http.extraHeader` 是否已设 `Connection: close`（经代理链向
  GitHub HTTPS 推送时的防断流建议项）。
- Linux 上同样先预览，再同步 Cursor、Codex 与 Antigravity：

  ```bash
  cp sync.local.example.json sync.local.json
  bash scripts/sync_skills.sh sync --dry-run
  bash scripts/sync_skills.sh sync
  bash scripts/sync_skills.sh doctor
  ```

  该脚本需要 Bash、`jq` 和 GNU `realpath`，默认同时同步 skill 与全局规则；可用
  `--scope skills` / `--scope rules` 单独处理。它与 Windows 保持对称的仓外 `sync.local.json`
  查找顺序及 `local_skills` 声明与冲突校验，按 manifest 为 Cursor 与 Codex 逐 skill
  创建符号链接（`~/.cursor/skills/` 和 `~/.agents/skills/` 下已有的真实目录视为客户端专属
  内容，不会被覆盖或删除），为 Antigravity 维护 `~/.gemini/config/skills.json` 中的本仓
  条目。旧命令 `scripts/sync_cursor_skills.sh` 仍保留，作为只处理 Cursor 的兼容入口。
  当前只承诺 Windows 与 Linux，不宣称支持 macOS。
- 跨平台 skill 的 `SKILL.md` 只保留公共流程和平台路由；运行时仅加载当前平台 reference。
  `mmd-explain` 在 Windows 使用
  [`references/windows.md`](mmd-explain/references/windows.md)，在 Linux 使用
  [`references/linux.md`](mmd-explain/references/linux.md)。浏览器、renderer 和字体由各平台
  doctor 自动探测，机器私有路径仅通过本机环境变量覆盖，不写进 Git。
- [global/ETHOS.md](global/ETHOS.md) 是跨客户端全局规则的唯一维护源，承载全局合伙人宪章
  `Ethos`（人类编辑母本位于 Obsidian 主库 `1-Zettelkasten/2201-4 Ethos.md`，通过确定性脚本
  `python scripts/compile_ethos.py` 提取正文、将双链浓缩为极短 `[[编号]]` 索引、拼接末尾跨端机械约定，
  并内置 Antigravity 按 `## ` 节切分后每片 `< 24,000` UTF-8 字节门禁与总体积门禁；可用 `--check` 校验同步状态）。
  四个客户端用不同的薄适配读取同一正文：
  - Claude：`~/.claude/CLAUDE.md` 导入 `skills/global/CLAUDE.md`，后者只含
    `@ETHOS.md`；同步本机规则时保留已有的公共导入行。
  - Cursor：同步器生成用户级
    `~/.cursor/rules/claude-skills-ethos.mdc`（`alwaysApply: true`）。这是当前 Cursor
    3.9.16 的文件化 User Rule；同步器只管理声明的文件，不接管整个 `rules/` 目录，并在升级时安全清理
    确含旧受管标记的 `claude-skills-common.mdc`（未受管同名文件绝不误删）。
  - Codex：公共规则只替换 `~/.codex/AGENTS.md` 的
    `<!-- BEGIN/END claude_skills:global-ethos -->` 标记区块（遇到单段合法旧标记
    `claude_skills:global-common` 时原地平滑升级替换），块外本机规则原样保留。
  - Antigravity：同步器以 `antigravity_rules_dir` 模式将 `global/ETHOS.md` 按二级标题 `## `
    边界确定性切分为 `~/.gemini/config/rules/claude-skills-ethos-*.md`（`trigger: always_on`，
    默认单分片打包上限 18,000 字节，远低于 Antigravity 单文件 24,000 字节硬截断上限，共享全局 20,000
    token 规则预算），与机器私有 `~/.gemini/AGENTS.md` 彻底物理分家。升级同步时自动从
    `~/.gemini/AGENTS.md` 剥离旧 `global-ethos`/`global-common` 受管区块（完整保留块外机器私有规则；
    纯受管空壳则直接删除），并在分片数收缩时自动清理带受管标记的多余旧分片（同目录其他未受管规则绝不误删）。
  - Hermes（Lightsail 上的常驻助手）不归本仓同步器管：规则正文由私有仓的脚本从管理机推进
    它的 `SOUL.md`，skills 没有同步。接入评估与方案见
    [docs/sync-design.md](docs/sync-design.md) §10。
- 首次接线或 `ETHOS.md` 更新后，用新 task 验证实际加载；Cursor 如未立即刷新，执行 Reload
  Window 后在 Settings → Rules 确认 `claude-skills-ethos` 出现在用户规则中。
- 规则投影与 skill 链接分别计数。同步器遇到畸形标记、新旧标记并存、目录/reparse target，或同名但没有
  管理标记的目标 Cursor / Antigravity 规则文件时只报冲突，不覆盖。编译校验与 Windows 隔离回归可运行：

  ```powershell
  python scripts/compile_ethos.py --check
  python -B -m unittest scripts/test_compile_ethos.py
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test_sync_rules.ps1
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test_deploy_skills.ps1
  ```

会话搜索离线检查（只用临时目录里的假记录）：`python -B -m unittest discover -s session-search/tests`。

文章入库离线行为检查（不访问真实笔记库）：`python -B -m unittest discover -s article-ingest/tests -v`。
其中 doctor 用例覆盖连通但备份失败、无法连接与旧 probe 缺字段，检查 JSON 原因和非零退出码；
诊断结果的含义与处理见 [article-ingest 接线与诊断](article-ingest/SKILL.md#1-选平台分支拿到调用前缀与接线参数)。
网页、图片和诊断共用远端系统探测。Windows 用 `winexec` 和 `scp`，只有通过 SFTP 读到 Linux 内核标识才用 SSH 执行命令，远端 gate 也遵守这项检查。详见[远端接线](article-ingest/references/windows.md#远端系统探测)。
真实图片验收用 OCR Python 运行 `article-ingest/tests/verify_local_ocr.py --source <含 source.json 与 images 的目录> --work <全新结果目录>`，多篇重复 `--source`；默认只验离线识字，禁止进程/网络，不生成可入库成稿。加 `--review` 则真实调用分批原图对照，并用有状态替身验证只新建写库、重复、冲突、缺页与原字节续写；识字阶段仍禁止进程/网络，另记复核调用证据。两种都仅复用原图，不复制旧转写，不验证当次原站下载或正式库写入。

双机 Remote Control、SSH host、Computer Use、machine-local 配置边界和验收矩阵见
[docs/sync-design.md](docs/sync-design.md)。同步仓库不包含 ChatGPT/Codex auth、SSH 私钥、
整份 `~/.codex/config.toml`、Computer Use allowlist 或 Clash 本机运行期配置。

## Credits

`neat-freak` 与 `hv-analysis` 源自
[KKKKhazix/Khazix-Skills](https://github.com/KKKKhazix/Khazix-Skills)，按 MIT License 使用。
`hv-analysis` 固定导入提交
[`30c131e`](https://github.com/KKKKhazix/Khazix-Skills/commit/30c131ee3d804db7b31e4951c62018d5bde27e08)，
并做了本仓库的安全和跨客户端适配。`neat-freak` 基于上游 v3.0.0（提交 `2b4a645`，
2026-07-20）继续维护，保留跨客户端同步约定；平台路径以当前
官方文档和本仓库 `neat-freak/references/agent-paths.md` 为准，不直接照搬上游的历史路径表。

`grilling` 源自 [mattpocock/skills](https://github.com/mattpocock/skills)，按 MIT License 使用；
中文直译自上游提交
[`1495d01`](https://github.com/mattpocock/skills/commit/1495d014303e041c51c29f9e442485ba06f5878d)
的 `skills/productivity/grilling/SKILL.md`，后续修改以本仓库为准；上游的 `grill-me`
入口层（内容仅为「Run a `/grilling` session」一行）未移植。
