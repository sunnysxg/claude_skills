# Agent 工作约定

- 本仓库是公开、可移植的 skills 单一事实源。禁止提交 auth、token、SSH 私钥、整份
  `~/.codex/config.toml`、Computer Use allowlist、Clash 本机配置或其他凭据。
- 安装集合只由 `skills.manifest.json` 声明；每个 skill/alias 必须显式声明 `platforms`，
  alias 必须声明 `canonical`。不要恢复根目录 Git symlink，也不要通过扫描所有目录自动安装
  未声明内容。Codex 用户 skill 只允许安装到 `~/.agents/skills`；`~/.codex/skills/.system`
  是 Codex 自带内容，不得声明为客户端目标或由同步器接管。
- 跨客户端全局正文只维护 `global/ETHOS.md`（由 `scripts/compile_ethos.py` 从 Obsidian 主库母本
  `1-Zettelkasten/2201-4 Ethos.md` 确定性编译生成，保留 `[[编号]]` 极短索引并内置 Antigravity 按
  `## ` 分片后每片 `< 24,000` UTF-8 字节与总体积门禁及 `--check` 校验）。`managed_rules` 只生成声明的
  Cursor 用户规则文件（`~/.cursor/rules/claude-skills-ethos.mdc`）、Codex `~/.codex/AGENTS.md`
  标记区块，以及 Antigravity `~/.gemini/config/rules/claude-skills-ethos-*.md` 按 `## ` 节切分的
  `always_on` 模块规则分片（与机器私有 `~/.gemini/AGENTS.md` 物理分家）；同步器遇到 `legacy_names`
  （如 `global-common`）的单段合法旧区块时原地升级替换，遇到 `legacy_paths` 或收缩多余旧分片且确含
  受管标记时安全清理，遇到 `legacy_block_paths`（如 `~/.gemini/AGENTS.md`）中的旧受管区块时自动剥离
  （保留块外机器私有内容，纯受管空壳则删除），未受管同名文件绝不误删，也不接管整个 `rules/` 目录。
  畸形/重复标记、新旧标记并存和未受管的同名目标文件必须报冲突。Antigravity skill 通过
  `~/.gemini/config/skills.json` 中的本仓 `include_only` 条目管理（保留同文件内其他条目与
  `~/.gemini/config/skills/` 下的真实目录），JSON 畸形或重复本仓条目必须报冲突且不覆盖。
- Windows 同步器必须保持 `-DryRun`、`Doctor`、幂等、错误链接显式修复，以及普通文件/
  真实目录绝不覆盖；规则同步还必须保持 `Scope=Skills/Rules/All`、原子写入和块外内容
  保留。未显式传 `-LocalConfigPath` 时按 `<RuntimeRoot>/sync.local.json`（运行于或经联接
  指向 `<RuntimeRoot>/releases/<releaseId>` 时）→ `<RepoRoot>/sync.local.json` →
  `~/.claude/skills-runtime/sync.local.json` 依次查找，并支持读取 `local_skills`（快照态
  自动指向快照内只读副本，非快照独立态跳过仓外项的 Antigravity `include_only` 并清晰提示）。
  Antigravity `skills.json` 同步支持自动识别同 `releases/<hex>` 与
  `releases/<hex>-<8位指纹>` 历史快照路径及 `-LegacySourcePaths` 并原地替换，命中多条
  重复本仓条目时仍报 `DuplicateRepoEntry` 冲突且不覆盖。
- Windows 只读版本快照部署走 `scripts/deploy_skills.ps1`：按 `-TargetHead`（默认取
  `CODEX_TASKBOARD_DEPLOY_TARGET_HEAD` 或 `HEAD`）用 `git archive` 导出不含 `.git` 的
  只读快照至 `<RuntimeRoot>/releases/<releaseId>`（默认 `~/.claude/skills-runtime`）；
  未传 `-LocalConfigPath` 时优先读 `<RuntimeRoot>/sync.local.json`，其次回退
  `<RepoRoot>/sync.local.json`。存在启用的 `local_skills` 时按 v1 确定性 SHA-256 合同计算
  `localSkillsHash`（排除 `__pycache__`/`.git`/`.DS_Store`/`Thumbs.db`/`*.pyc`/`*.pyo`），
  发布目录名为 `<12位短SHA>-<8位指纹>`（无启用项时保持 `<12位短SHA>`），以真实只读文件
  叠加拷贝进快照并在 `.deploy-meta.json` 记录 `commit`、`localSkillsHash` 与 `localSkills`；
  名称冲突、缺 `SKILL.md`、非法 `targets`/`platforms` 或元数据不匹配均 fail-closed 退出。
  对非链接真实目录的 `<LinkPath>`（默认 `~/.claude/skills`）fail-closed 拒绝覆盖，
  切换联接后调用快照内 `sync_skills.ps1 -Command Sync -Scope All -RepairLinks` 刷新
  四端，并按 `-KeepReleases` 清理更旧快照（永不删除当前活跃版本）；传入历史提交
  `-TargetHead` 即可幂等回退。隔离回归使用 `scripts/test_sync_rules.ps1` 与
  `scripts/test_deploy_skills.ps1`，只使用隔离临时根，不直接拿 live 客户端目录做破坏性验证。
- Linux 同步器必须读取同一 manifest，保持 `--dry-run`、`doctor`、幂等、显式
  `--repair-links` 及与 Windows 对称的 `--scope`、仓外配置查找、`local_skills` 校验与
  managed-rule 安全语义；只支持 Linux，不为未验收的 macOS 暗示兼容性。
- `sync.local.json` 是 machine-local override，保持 untracked，推荐放仓外
  `~/.claude/skills-runtime/sync.local.json`（兼容仓内路径）。公共规则与机器私有内容分层，
  可逐客户端、逐 canonical skill 启停，也可声明本机私有技能 `local_skills`（见
  `docs/sync-design.md`）；不整文件同步用户级配置，也不因禁用自动删除链接。
- `local_rules` 只从仓外 Markdown 读本机规则，四端落点由 manifest 的 `local_rule_targets`
  声明。Claude 和 Codex 的独立受管块按文件合成后原子替换，Cursor 与 Antigravity 使用
  `claude-skills-local-` 前缀的专用文件。私有正文不进 Git 或发布快照。隔离回归另跑
  `bash scripts/test_sync_rules.sh`，字段与停用语义见 `docs/sync-design.md`。
- 修改 skill 时完整读取其 `SKILL.md` 和本次涉及的 references/scripts；删改任何一段前先
  `git blame`（或 `git log -L`）看它是哪笔提交为什么加的——SKILL.md 是 prompt，放不下注释，
  一句话存在的理由只在 commit 正文里；同步更新 README 与相关设计文档，避免平台路径和兼容性
  说明漂移。带否决项的设计决策进 `docs/decisions.md`（`conventions.md` §13）。
- 跨平台 skill 的公共 `SKILL.md` 只做平台路由；平台差异放直接引用的
  `references/windows.md`、`references/linux.md` 与对应脚本。优先运行时探测，机器路径只用
  本机环境变量覆盖，不硬编码 hostname、浏览器或字体位置。
- 并行 agent 使用不同 worktree/branch，通过 Git 协调；禁止两个 agent 同时写同一 checkout。
- 本仓库 Git 规则：
  - session 开始：本仓库多机共用，动手前先 `git fetch` 对比远端；落后且可 fast-forward
    时直接 pull，有分叉或工作区不干净时报告后再定
  - commit：用户明确要求时执行，一次要求覆盖本轮连续、相关的改动
  - push：用户验收通过、要求 commit 时随 commit 一并推送，无需单独授权；未经验收的
    提交仍不推送（2026-08-20 Sarah 拍：多机共用仓晚推的分叉风险大于误推已验收内容的风险）
  - branch / pull_request：沿用现有流程，需要新建时询问
  - commit_message：`[模块][Tag] 中文摘要` 模板，模块名见 `conventions.md` 第 11 节
