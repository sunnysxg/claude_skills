# claude_skills

我自己日常使用的 agent skills（Claude Code / Cursor / Codex / Antigravity / OpenCode 等平台通用），实现诸如「在 playground
新建项目帮我尝试…」「当前 session 到上限，汇总工作为交接文档给下一个 agent」等短指令。

命名与路径规范见 **[conventions.md](conventions.md)**：所有跨项目路径一律 `~` 开头，
两台 Windows + Linux 集群共用同一份 skill；全局归档在 `~/_sxg/`（每台机器各一份）。
仓库内 agent 的安全与并行约定见 [AGENTS.md](AGENTS.md)；本仓的决策记录（拍过板、有被否选项的）
在 [docs/decisions.md](docs/decisions.md)，格式与门限见 conventions.md §13。

项目规则正文统一维护在 `AGENTS.md`，同目录 `CLAUDE.md` 只留导入与守卫两行；新建和收口
都沿用这一形态，不向指针追加项目偏好。总纲见 [Ethos 的机械约定](global/ETHOS.md#机械约定)，
两行指针模板与加载模式差异见 [跨平台共存策略](neat-freak/references/agent-paths.md#跨平台共存策略)。
用户级全局适配链保持下文的部署方式。

## Skills

| Skill | 说明 |
|-------|------|
| `article-ingest` | 文章入 Obsidian 主库。`ingest` 先查重，取源后发现新链接再查。查重失败立即停止，残缺名单不覆盖索引。公众号正文页剪掉文末「不喜欢」等按钮、固定签名推广和投稿合作邮箱，保留独立署名。小红书先用本地 OCR 识字，再由已登录的 Codex 分批对照原图、修复表格、公式及 Markdown 排版，通过质量检查才写。首次用 `setup_ocr.py` 安装识字依赖。图片留在本机 `~/article_archive/`，文字只新建 `_raw/` 与 REF 骨架。已有工作目录用 `resume` 续做或补写 REF。[操作与边界](article-ingest/SKILL.md) |
| `git-workflow` | 执行 Git 写操作；按项目指令文件里的 Git 规则执行，没有规则时用保守默认并问一次 |
| `grilling` | 把一个计划/想法组织成设计树，按轮追问用户直到达成共同理解；每题带推荐答案，事实自查不问用户 |
| `handoff` | 写交接文档到 `~/_sxg/handoff/{project}.md`，供下一个 session/agent 接手 |
| `hv-analysis` | 用横纵分析法研究产品、公司、概念或人物，产出带来源的 Markdown 报告，并在环境已有依赖时安全生成 PDF；不自动触发，用 `/hv-analysis` 显式调用 |
| `leader` | 将一句话需求整理成有边界、验收和断点续跑机制的 agent 任务书 |
| `pickup` | 接手上次工作：待办事实源读中央看板（只读，不认领），交接文档补上次会话上下文（兼容旧式项目根 `HANDOFF.md`） |
| `lq` | 把当前问答记录到项目的 `_sxg/qa_log.md` |
| `playground` | 在 `playground/` 下新建实验项目 |
| `neat-freak` | 会话收尾时整理文档与记忆，与代码对齐 |
| `mmd-explain` | 用 Mermaid 图示解释（`.mmd` + PNG，默认输出到项目 `_sxg/diagram/`）；Windows/Linux 分别使用 PowerShell/Bash renderer |
| `session-log` | 在 Cursor / Claude Code / Codex / Antigravity CLI [归档会话](session-log/SKILL.md)，同一 UUID 重复归档时更新原条目；Codex Desktop / Claude Code Desktop 在宿主工具可用时直接改当前 chat 标题（CCD 传 `"self"`，并顺手补历史遗留），Claude/Cursor CLI 可选 Stop hook 执行标题建议 |
| `session-search` | 按关键词、项目、时间检索已归档的 session 摘要 |
| `steelman` | 双向钢人压力测试：复述用户立场（Rapoport 法则，不阻塞）→ 正反最强论证 → 关键变量 → 只问一题（等回答）→ 给判断；立场不清先转 grilling；反谄媚机制 |
| `taskboard` | 操作 SeraCC 与无影待办看板：读卡、认领、改状态和评论走 `taskctl`，建卡落点、双边查找与数据边界见 [跨看板路由](taskboard/references/cross-board.md)。默认等待认领、待立项例外、agent 补齐验收和跨项目挂父卡见 [建卡规则](taskboard/SKILL.md#建卡)。给已有卡补挂父卡并同时选验收人，见 [旧卡补挂与交接](taskboard/references/fork-cli.md#旧卡补挂与交接)。父卡验收子卡、上交 Sarah 和提交家族终稿见 [家族验收与收口](taskboard/references/fork-cli.md#子卡交付-ack)。Antigravity 写入与终端续聊见 [会话归属与写入方标识](taskboard/SKILL.md#会话归属与写入方标识)。卡片描述和评论的公式写法见 [正文中的 LaTeX 公式](taskboard/SKILL.md#正文中的-latex-公式)。SKILL.md 保留通用规矩与按 prompt 原文判轮次的路由，普通调研材料的目录、网页入口和提交边界见「材料交付」。人手交付、交付评论、讨论卡交回、完成收尾、原理留档页各在 `references/`，整条评论和进展更新的写法见 [回复格式](taskboard/SKILL.md#回复格式)，成果入口的单入口与必要重复同名示例见 [交付评论模板](taskboard/references/delivery-comment.md)。自动轮以当轮派发或投递指令为准 |
| `ui-options` | 用户要比较 UI 呈现 / 交互设计方案，或说「做个 demo」「给这个做个 demo」时，用项目自己的设计 token 在项目草稿目录 `_sxg/artifacts/<卡号小写>/` 生成一页本地 HTML 对比（几个方案 × 几种情形 × 宽度），侧栏渲染让她选，选定后回写看板；不用 Artifact |
| `zettel-distill` | 收尾时从本次会话精选 ≤3 条值得进用户 Zettelkasten 的概念/判断，给具体到卡的落点提案，用户拍板后经本机 `vault-ops` 写入并回填 session log；默认由 `neat-freak` 收尾链在 `session-log` 之后触发，用户不回即不提卡 |

## 部署

- 仓库 clone 到 `~/.claude/skills`（Claude Code 直接读取，OpenCode 也扫描该目录）。
- 安装集合由 [skills.manifest.json](skills.manifest.json) 声明，包括每个 skill 的目标客户端与
  支持平台；同步器不再扫描所有目录猜测 skill。
- `sync.local.json` 是可选且不入 Git 的 machine override，推荐放仓外
  `~/.claude/skills-runtime/sync.local.json`（优先于仓内 `sync.local.json`）。需要稳定自定义
  `machine_id`、改安装根、关闭某个客户端/skill，或声明本机私有技能（`local_skills`）时，可参考
  [sync.local.example.json](sync.local.example.json)；完全采用 manifest 默认值时无需创建。
  关闭只停止管理该入口，不自动删除已有链接。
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
    `@ETHOS.md`；机器特有内容可继续放在用户级文件的导入行下面。
  - Cursor：同步器生成用户级
    `~/.cursor/rules/claude-skills-ethos.mdc`（`alwaysApply: true`）。这是当前 Cursor
    3.9.16 的文件化 User Rule；同步器只管理这一文件，不接管整个 `rules/` 目录，并在升级时安全清理
    确含旧受管标记的 `claude-skills-common.mdc`（未受管同名文件绝不误删）。
  - Codex：同步器只替换 `~/.codex/AGENTS.md` 的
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
- 归档目录 `~/_sxg/` 各机器独立，skill 首次写入时自动创建。

文章入库离线行为检查（不访问真实笔记库）：`python -B -m unittest discover -s article-ingest/tests -v`。
其中 doctor 用例覆盖连通但备份失败、无法连接与旧 probe 缺字段，检查 JSON 原因和非零退出码；
诊断结果的含义与处理见 [article-ingest 接线与诊断](article-ingest/SKILL.md#1-选平台分支拿到调用前缀与接线参数)。
真实图片验收用 OCR Python 运行 `article-ingest/tests/verify_local_ocr.py --source <含 source.json 与 images 的目录> --work <全新结果目录>`，多篇重复 `--source`；默认只验离线识字，禁止进程/网络，不生成可入库成稿。加 `--review` 则真实调用分批原图对照，并用有状态替身验证只新建写库、重复、冲突、缺页与原字节续写；识字阶段仍禁止进程/网络，另记复核调用证据。两种都仅复用原图，不复制旧转写，不验证当次原站下载或正式库写入。

双机 Remote Control、SSH host、Computer Use、machine-local 配置边界和验收矩阵见
[docs/sync-design.md](docs/sync-design.md)。同步仓库不包含 ChatGPT/Codex auth、SSH 私钥、
整份 `~/.codex/config.toml`、Computer Use allowlist 或 Clash 本机运行期配置。

## Credits

`neat-freak`、`leader` 与 `hv-analysis` 源自
[KKKKhazix/Khazix-Skills](https://github.com/KKKKhazix/Khazix-Skills)，按 MIT License 使用。
`leader` 与 `hv-analysis` 固定导入提交
[`30c131e`](https://github.com/KKKKhazix/Khazix-Skills/commit/30c131ee3d804db7b31e4951c62018d5bde27e08)，
并做了本仓库的安全和跨客户端适配。`neat-freak` 基于上游 v3.0.0（提交 `2b4a645`，
2026-07-20）继续维护，保留跨客户端同步与「待办 → `session-log` → `zettel-distill`」收尾链约定；平台路径以当前
官方文档和本仓库 `neat-freak/references/agent-paths.md` 为准，不直接照搬上游的历史路径表。

`grilling` 源自 [mattpocock/skills](https://github.com/mattpocock/skills)，按 MIT License 使用；
中文直译自上游提交
[`1495d01`](https://github.com/mattpocock/skills/commit/1495d014303e041c51c29f9e442485ba06f5878d)
的 `skills/productivity/grilling/SKILL.md`，后续修改以本仓库为准；上游的 `grill-me`
入口层（内容仅为「Run a `/grilling` session」一行）未移植。

`handoff` 为本仓库原生 skill；2026-08-17 吸收同一上游 `skills/productivity/handoff`
的三条原则（引用不复制、隐去敏感信息、按参数裁剪焦点），并按其 `agents/openai.yaml`
约定禁用 Codex 隐式触发。上游「交接文档存系统临时目录」一条明确不采；正文以本仓库为准。
