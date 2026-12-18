# Agent 规则、记忆与 skill 路径速查

不同 Agent 平台的规则、记忆与 skill 入口不同。平台机制会变；涉及写入、加载顺序或尺寸上限
时，优先核对当前官方文档和本机诊断，不把本表当成永远不变的事实。

通用原则：

- 区分人工维护的规则、Agent 自动记忆、机器生成的历史/索引；三者不能共用写入规则。
- 发现多个平台目录不等于每个平台都在使用；先检查 realpath、加载列表和当前客户端。
- 同名 skill 的复制副本不会自动合并。只编辑权威真身；复制安装要显式同步或退役。

## Claude Code

| 用途 | 路径 |
|---|---|
| 跨会话记忆(全局) | `~/.claude/projects/<encoded-project-path>/memory/` |
| 记忆索引文件 | `~/.claude/projects/<...>/memory/MEMORY.md` |
| 全局指令 | `~/.claude/CLAUDE.md` |
| 项目级指令 | 本工作空间由 `CLAUDE.md` 显式导入同目录 `AGENTS.md` 正文（可层级嵌套，见下方共存策略） |
| Skills 目录 | `~/.claude/skills/<name>/SKILL.md` |

记忆文件用 YAML frontmatter:`name`、`description`、`type`(user / feedback / project / reference)。

## Cursor

| 用途 | 路径 |
|---|---|
| 项目级指令 | 项目根 `AGENTS.md`（或 `CLAUDE.md`，Cursor 会兼容读取） |
| 项目规则目录 | `<project>/.cursor/rules/*.mdc`（旧式 `.cursorrules` 已弃用） |
| 用户级全局规则 | 官方入口为 Cursor Settings → Rules → User Rules；支持 user file rules 的版本也读取 `~/.cursor/rules/*.mdc` |
| 斜杠命令 | `.cursor/commands/<name>.md` |
| **Skills 目录** | `~/.cursor/skills/<name>/SKILL.md`（**不**自动读 `~/.claude/skills/`） |

Cursor 没有独立的「记忆文件 + 索引」机制（内置 Memories 由 IDE 自己管理，不在文件层）。
同步时参照 Codex 的做法：跨会话项目事实写进项目根 markdown。

**与 `~/.claude/skills` 同步**：单一事实源在 claude_skills 仓库；Windows 用 junction，
Linux 用 symlink：

```bash
powershell -NoProfile -ExecutionPolicy Bypass -File `
  ~/.claude/skills/scripts/sync_skills.ps1 -Command Sync -DryRun            # Windows
bash ~/.claude/skills/scripts/sync_skills.sh sync --dry-run                # Linux
```

`~/.cursor/skills/` 里已是真实目录的 skill（如 `factorhub-handadd`）保留不动。

## OpenAI Codex

| 用途 | 路径 |
|---|---|
| Codex home | `$CODEX_HOME`，默认 `~/.codex` |
| 跨会话指令(全局) | `$CODEX_HOME/AGENTS.override.md`；不存在时读 `$CODEX_HOME/AGENTS.md` |
| 项目级指令 | 项目根 `AGENTS.md`(可层级嵌套) |
| 项目级 override | `AGENTS.override.md`(若存在,覆盖同目录 AGENTS.md) |
| Skills 目录 | `~/.agents/skills/<name>/SKILL.md` 或项目内 `.agents/skills/<name>/` |
| System skills | 由 Codex 自带；本机可见于 `~/.codex/skills/.system`，不是用户安装目标 |

截至 2026-08-11，Codex 官方用户级和项目级 skill 根分别是 `~/.agents/skills` 与
`.agents/skills`。这不是把整个 `~/.codex` 改名为 `~/.agents`：配置、全局指令、session 和
系统内容仍属于 `$CODEX_HOME`。`~/.codex/skills/.system` 是 Codex 自带内容，不是用户安装
目标；不要删除或接管它。

OpenAI 于 2026-02-01 在 [openai/codex#10317](https://github.com/openai/codex/pull/10317)
加入项目级 `.agents/skills`，明确动机是让多个 Agent 共用一个位置、减少软链和复制；
2026-02-03 的 [openai/codex#10437](https://github.com/openai/codex/pull/10437) 又加入用户级
`~/.agents/skills`。截至 2026-08-11，当前官方文档使用 `.agents/skills`；维护时以当前官方
文档和本机加载列表为准。

Codex 可能提供宿主生成的 memories、rollout summaries 或索引。这些内容没有明确写入授权时
只读；项目稳定事实仍写入作用域正确的 `AGENTS.md` / docs，不直接编辑机器生成记忆。

Codex 默认只查 `AGENTS.md` / `AGENTS.override.md`；只有本机 `config.toml` 的
`project_doc_fallback_filenames` 显式列出其他名字时，才把 `TEAM_GUIDE.md`、`.agents.md` 等
当作 fallback（默认列表为空）。`project_doc_max_bytes` 控制整个项目指令链的合计读取上限，维护时
应读取本机配置，不把某个版本的默认值写死为项目约束。

## Antigravity

| 用途 | 路径 |
|---|---|
| 全局公共规则（App / CLI / IDE 共通） | `~/.gemini/config/rules/claude-skills-ethos-*.md`（同步器以 `antigravity_rules_dir` 模式按 `## ` 节切分生成带 `trigger: always_on` 的模块规则，每片 `< 24,000` 字节） |
| 全局本机私有指令 | `~/.gemini/AGENTS.md`（同步器升级时自动剥离历史受管标记块，100% 留给本机私有事实，无本机内容则不落空文件） |
| 项目级指令 | 项目根及祖先目录至 `.git` 根的 `AGENTS.md` / `GEMINI.md`、`.agents/rules/*.md` |
| 全局 Skills 目录与清单 | `~/.gemini/config/skills/<name>/SKILL.md` 与 `~/.gemini/config/skills.json`（同步器通过 `skills.json` 的 `include_only` 条目指向 `~/.claude/skills`，不建 Windows junction） |
| 项目级 Skills | `.agents/skills/<name>/SKILL.md` |
| CLI 配置与会话转写 | `~/.gemini/antigravity-cli/settings.json`、`~/.gemini/antigravity-cli/brain/<conversation-id>/.system_generated/logs/transcript.jsonl` |

Antigravity 对单个规则文件设 24,000 UTF-8 字节硬上限（展开 `@[label](path)` 后计，YAML frontmatter 不计入该上限），所有激活的全局与 `always_on` 规则共享 20,000 token 总预算。CLI 中改动 skills 后可用 `/skills reload` 刷新。

## OpenClaw

| 用途 | 路径 |
|---|---|
| 用户级 skills | `~/.openclaw/skills/<name>/SKILL.md`（首次运行自动创建） |
| 项目级 skills | `.openclaw/skills/<name>/SKILL.md`（仓库根目录下） |
| Workspace skills | 当前 workspace 的 `skills/` 目录 |

**加载优先级**：workspace > project-agent > personal-agent > managed/local > bundled > extra dirs。同名 skill 高优先级覆盖低优先级。

OpenClaw 没有独立的"记忆文件 + 索引"机制，跨会话信息可放在项目根的 markdown（CLAUDE.md / AGENTS.md / 等价文件）里，参照 Codex 的做法。frontmatter 支持 `metadata.openclaw` 字段做加载时的 gating（按 OS、环境变量、二进制依赖筛选），但不是 neat-freak 必需的。

## OpenCode

| 用途 | 路径 |
|---|---|
| 全局配置 | `~/.config/opencode/` |
| 项目配置 | `.opencode/` |
| Skills 目录(项目) | `.opencode/skills/`、`.claude/skills/`、`.agents/skills/` 等兼容目录 |
| Skills 目录(全局) | `~/.config/opencode/skills/`、`~/.claude/skills/`、`~/.agents/skills/` |

OpenCode 读取 Claude Code 和 Codex 的兼容目录，所以同一个 skill 装在 `~/.claude/skills/`
下即可识别。OpenClaw 走自己的 `~/.openclaw/skills/`，需要单独装一份（或用符号链接）。

## 如果当前 agent 没有独立记忆系统

跳过"记忆"那一层,把功夫全花在:
- 项目根 markdown(CLAUDE.md / AGENTS.md / 本平台等价文件)
- README.md
- docs/

仍然是有效的同步——记忆是锦上添花,docs 才是项目知识的最低保障。

## 共存检查

1. 列出实际存在的平台目录和同名 skill 的 realpath。
2. 判断每个入口是 junction/symlink、复制安装还是独立真实目录。
3. 只修改权威真身；复制副本若没有独有内容，应退出扫描路径，而不是再链接一份制造重复。
4. 验证客户端实际加载，而不只验证文件存在；使用 skill list、诊断入口或新 task。
5. Windows/Linux 的链接方式服从本仓库 manifest 和同步器，不手工链接整个 skills 根。

## 跨平台共存策略

项目规则正文一律写进 `AGENTS.md`；不原生加载 `AGENTS.md` 的客户端只留转发指针，不另写规则正文
（总纲见 `global/ETHOS.md#机械约定`）。同目录 `CLAUDE.md` 只保留以下导入与守卫两行：

```text
@AGENTS.md
本文件只做指针。项目规则正文一律写进 AGENTS.md，不要往这里追加任何内容。
```

新建、收口、记项目偏好与 `/init` 后整理都写同一正文；不追加 Claude 专属规则，不反向指回
`CLAUDE.md`。Windows 使用普通文件和相对导入，不用文件 symlink；docs/ 和 README 也不分客户端。

Claude 的原生 `AGENTS.md` 自动发现与 `@AGENTS.md` 显式导入是两条加载路径。默认模式下，
会话启动目录或祖先有项目级 `CLAUDE.md`、`.claude/CLAUDE.md` 或 `CLAUDE.local.md`，就不再自动
发现 `AGENTS.md`；用户级和组织级 CLAUDE、`.claude/rules/` 不触发这项排除。显式导入仍有效，
官方保证它不会让同一 AGENTS 文件重复加载。两条路径的当前限制以
[官方 memory 文档](https://code.claude.com/docs/en/memory#agentsmd)为准，不把默认回退条件说成所有模式都忽略 AGENTS。

需要同时原生发现两类文件时，Project instructions 可选 `claude-md-and-agents-md`；当前设置键是
`pluginConfigs` → `cc-plugin-agents-md@builtin` → `options` → `instructionFiles`（旧版使用
`agents-md@builtin`）。该选项写在用户设置 `~/.claude/settings.json`、命令行 `--settings` 或组织
设置中，项目和 local 设置不生效。本工作空间的指针方案不需要改该设置，也不改用户级全局适配链。
2.1.280 起可用 `/memory` 和 `/context` 核查直接发现的 AGENTS；旧版本不能仅凭列表缺席判断
未加载。工作树应在实际会话中核对路径，区分独立会话与继承上下文的隔离子 agent。

## 官方复核入口

- Claude Code memory：<https://code.claude.com/docs/en/memory>
- Claude Code worktrees：<https://code.claude.com/docs/en/worktrees>
- Codex skills：<https://learn.chatgpt.com/docs/build-skills>
- Codex AGENTS.md：<https://learn.chatgpt.com/docs/agent-configuration/agents-md>
- Antigravity Rules & Discovery：<https://antigravity.google/docs/customization-discovery>
- Agent Skills specification：<https://agentskills.io/specification>
