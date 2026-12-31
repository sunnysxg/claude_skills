# 跨设备、跨客户端同步设计

本文定义两台 Windows 电脑与 Linux host 上的 ChatGPT/Codex、Claude Code、Cursor 与
OpenCode 如何共享公共 skills，同时保留每台机器的认证、网络和 GUI 权限边界。

## 1. 分层

| 层 | 解决的问题 | 是否进本仓库 |
|---|---|---|
| Git 公共层 | skills、manifest、跨平台规则、同步/检查脚本 | 是 |
| machine override | `machine_id`、客户端/skill 启用状态、非默认安装根、本机私有技能 `local_skills` 和规则 `local_rules` | 否，使用仓外 `~/.claude/skills-runtime/sync.local.json`（兼容仓内 `sync.local.json`） |
| Remote Control | 支持的客户端与指定 host 配对，进入该 host 的项目和 task | 否，逐设备配对 |
| SSH host | 跨机 filesystem/shell、远端项目、跨 host handoff | 否，使用本机 SSH 配置和密钥 |
| Computer Use | 在实际执行 GUI 的 host 上控制本机应用 | 否，权限与 allowlist 均为 machine-local |
| 运行期/认证 | ChatGPT/Codex auth、SSH 私钥、Clash 本机 DNS/运行期配置 | 否，禁止同步 |

同一 ChatGPT 账号不等于设备自动配对。每个受支持客户端仍需与每个要控制的 host 完成
Remote 设置。远程项目的文件、shell、skills、MCP、浏览器和 Computer Use 都来自实际执行
任务的 host。

SSH 连接只通过 OpenSSH key 和可信 VPN/mesh 使用。不要把 Codex app-server 的 transport
直接暴露到公网或共享网络。跨 host handoff 前，两台机器要保存同一 Git 仓库的匹配项目；
Codex 在目标 host 创建或复用 worktree 并转移 task 和 Git 状态。

Windows Computer Use 使用活动桌面，任务执行期间要保持机器解锁、联网并让目标应用处于
前台。`always_allowed_app_ids` 属于 `$CODEX_HOME/config.toml` 的本机决策，不进入 Git，也
不由同步脚本写入。

## 2. 单一事实源和安装目标

- Claude Code 与 OpenCode 从 `~/.claude/skills` 读取技能。[Windows 快照部署](#windows-只读版本快照部署)
  时该入口联接到只读版本，源码另放；直接使用源码时可在该入口克隆仓库。
- Cursor 安装根为 `~/.cursor/skills`（Windows junction / Linux symlink）。
- Codex 官方用户级 skill 根为 `~/.agents/skills`（Windows junction / Linux symlink）。
- Antigravity（App / CLI / IDE）使用官方发现清单 `~/.gemini/config/skills.json`：实测
  Windows `agy 1.5.16` 扫描 `~/.gemini/config/skills/` 时不跟随目录联接（junction），因此
  同步器改为在 `~/.gemini/config/skills.json` 中维护指向本仓的单个 `include_only` 条目，
  保留同文件内用户自定义条目及 `~/.gemini/config/skills/` 下的真实目录，Windows 与 Linux
  使用同一清单机制。

这里不是把整个 `~/.codex` 改名为 `~/.agents`：Codex 配置、全局 `AGENTS.md` 和运行状态仍
属于 `$CODEX_HOME`（默认 `~/.codex`），只有用户级/项目级 skill 的官方发现根迁到
`~/.agents/skills` / `.agents/skills`。`~/.codex/skills/.system` 属于 Codex 自带内容，不是
用户安装目标，也不在本仓库同步器的管理范围内。OpenAI 在 2026-02-01 的
[openai/codex#10317](https://github.com/openai/codex/pull/10317) 加入项目级 `.agents/skills`，
明确动机是让多个 Agent 共用一个位置、减少软链和复制；2026-02-03 的
[openai/codex#10437](https://github.com/openai/codex/pull/10437) 又加入用户级
`~/.agents/skills`。截至 2026-08-11，Codex 官方文档也只推荐 `.agents/skills`；本仓库只声明
这一项 Codex skill 目标。

Cursor 和 Codex 在 Windows 使用目录联接（junction），在 Linux 使用符号链接。不要链接它们的整个 skills 根；
逐 skill 链接才能保留客户端自带或机器专属目录。

`skills.manifest.json` 是安装集合的唯一清单。它显式声明 canonical skill、兼容别名、目标
客户端和支持平台，不通过扫描仓库目录猜测安装内容。每个 skill/alias 都必须声明
`platforms`；alias 还要声明 `canonical`，使 machine override 能同时控制 canonical 与旧名。
alias 只用于仍有真实调用方的短期迁移，迁移完成后从 manifest 删除。`mmdexplain` 已在
2026-07-27 退役，canonical 名称只有 `mmd-explain`。同步器没有 prune，因此曾安装过旧
alias 的机器需各自确认并删除旧链接；不能删除 canonical 源目录。

`managed_rules` 与 skill 清单并列，声明由 `global/ETHOS.md` 生成的客户端规则投影。规则
投影不是 skill，也不是客户端根目录链接；它有独立的 DryRun、Doctor、冲突保护、历史命名平滑升级和统计。

链接建立成功不等于客户端一定能加载。`git-workflow` 已随看板接管自动工作树与提交发布流程而退役（列在
`retired_skills`，同步时自动摘除旧受管链接）；曾沉淀在其中的 GitHub 远端连接与代理防断流配置下沉至装机自检：
GitHub 远端统一走 HTTPS + Git Credential Manager（失败单元小可自愈且兼容系统代理），经代理链推送的机器全局设置
`git config --global http.extraHeader "Connection: close"`（避免 curl 复用 `GET info/refs` 连接发
`POST git-receive-pack` 时被链路掐断重发、触发假 `cannot lock ref` 报错；仅系统代理模式的机器另设
`http.proxy http://127.0.0.1:<混合端口>`），由 `sync_skills` 的 `Doctor` / `doctor` 输出状态提示。
`session-search` 直接读四家客户端的原始记录，不建索引、不写归档。各家位置、哪些内容算「说出口的话」和
续聊方式都写在 [脚本](../session-search/scripts/session_search.py)里，跨机器的做法见 §7。

`taskboard/SKILL.md` 与同目录的 references 是任务面板技能的共享正文。四端通过上述入口引用同一份内容。跨仓家族的运行规则随
todo_hub 的派发和投递指令更新，技能正文提供[建卡入口](../taskboard/SKILL.md#建卡)和
[旧卡补挂与交接指引](../taskboard/references/fork-cli.md#旧卡补挂与交接)。子卡停住和家族收口的
完整判据见 todo_hub `docs/agent/saga.md`「家族」，[回执参考](../taskboard/references/fork-cli.md#子卡停住)
说明怎么提交。人手派的共同讨论卡见[交回材料](../taskboard/references/discuss.md#交回材料)。交付时统一
[交汇报](../taskboard/SKILL.md#交汇报)，填法以 `taskctl help dispatch report` 为准。跨项目的汇报、评论和解释遵循
[全局合伙人宪章](../global/ETHOS.md#5-三类事才找我--结论先行)。

## 3. Windows 使用方法

需要覆盖 manifest 默认值或声明本机私有技能的 Windows 机器，可创建不入 Git 的 override（推荐放在
仓外 `~/.claude/skills-runtime/sync.local.json`，避免受管主检出写守卫阻断；仍向后兼容仓内
`sync.local.json`）：

```powershell
Copy-Item sync.local.example.json ~/.claude/skills-runtime/sync.local.json
```

未显式传入 `-LocalConfigPath` 时的查找顺序：

- `scripts/deploy_skills.ps1`：① `<RuntimeRoot>/sync.local.json` → ② `<RepoRoot>/sync.local.json`。
- `scripts/sync_skills.ps1`：① 若当前运行在（或经联接指向）`<RuntimeRoot>/releases/<releaseId>`
  内，先看上两级 `<RuntimeRoot>/sync.local.json` → ② `<RepoRoot>/sync.local.json` → ③ 回退
  `~/.claude/skills-runtime/sync.local.json`（仅在存在且未处于其他隔离 `<RuntimeRoot>` 时采用）。
  因此直接执行 `~/.claude/skills/scripts/sync_skills.ps1 -Command Doctor` 不传参也能读到仓外配置。

可把 `machine_id` 改成稳定、易识别且不含凭据的名称，例如 `home-win`、`cloud-win`；也可
覆盖客户端安装根、关闭客户端、逐项关闭 skill，或通过 `local_skills` 声明包含本机私有路径的
私有技能（如 `vault-ops`、`sera-ops`）：

```json
{
  "skills": {
    "mmd-explain": {
      "enabled": false
    }
  },
  "local_skills": [
    {
      "name": "vault-ops",
      "source": "~/.claude/local-skills/vault-ops",
      "platforms": ["windows", "linux"],
      "targets": ["cursor", "codex", "antigravity"],
      "enabled": true
    }
  ]
}
```

`local_skills` 字段与 fail-closed 约束：

- `name` 须满足 `^[a-z0-9][a-z0-9-]{0,63}$`；`source` 支持 `~/` 便携路径、绝对路径或相对
  `sync.local.json` 所在目录的相对路径。
- 省略默认值：`platforms` 默认 `["windows", "linux"]`；`targets` 默认
  `["cursor", "codex", "antigravity"]`；`enabled` 默认 `true`。同样遵守 `skills.<name>.enabled`
  的逐项开关。
- **fail-closed 校验**：`local_skills` 内部重名、与公开 `skills.manifest.json` 的 skill 或
  alias 重名、与 `git archive` 顶层目录/文件冲突、`source` 目录不存在或缺少 `SKILL.md`、
  声明未在 manifest 定义的 `targets` 或不支持的 `platforms`，一律直接报错退出，不静默跳过或覆盖。

同步器先按当前平台过滤 manifest 与 `local_skills`，再应用本机 override。若未来为某个 canonical skill 临时
增加 alias，关闭 canonical 时 alias 也同时停止管理。禁用不会删除旧链接，显式退役的清理范围见下方 `retired_skills`。

先预览，再同步，再检查：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/sync_skills.ps1 -Command Sync -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/sync_skills.ps1 -Command Sync
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/sync_skills.ps1 -Command Doctor
```

Windows 和 Linux 默认处理 Cursor、Codex 与 Antigravity。同步规则时，若有指向 Claude 的有效
[本机私有规则](#本机私有规则)，Claude 也加入默认和可选客户端。可用 `-Client` 或 `--client` 指定范围。

### 本机私有规则

每台机器单独维护一份仓外 UTF-8 Markdown。在本机 `sync.local.json` 合入以下字段即可启用。
`sync.local.example.json` 里的对应条目默认关闭，复制示例时先把它的 `enabled` 改为 `true`。

```json
{
  "local_rules": [
    { "name": "machine-facts", "source": "~/.claude/local-rules/machine-facts.md" }
  ]
}
```

修改源文件后，在 Windows 运行 `.\scripts\sync_skills.ps1 -Command Sync -Scope Rules`，
在 Linux 运行 `bash scripts/sync_skills.sh sync --scope rules`。默认的全量同步也会更新。
预览加 `-DryRun` 或 `--dry-run`，用 `Doctor` 或 `doctor` 只读检查缺失、漂移与冲突。
只同步技能时不读取私有规则。Windows 发布快照通过相同的同步入口直接读取仓外源，
正文不复制进快照，不参与技能指纹计算。

| 客户端 | 示例条目的投影位置 |
|---|---|
| Claude Code | `~/.claude/CLAUDE.md` 内的 `local-machine-facts` 受管块，保留已有的 `@skills/global/CLAUDE.md` 导入 |
| Codex | `~/.codex/AGENTS.md` 内的 `local-machine-facts` 受管块，与 `global-ethos` 分开更新 |
| Cursor | `~/.cursor/rules/claude-skills-local-machine-facts.mdc`，带 `alwaysApply: true` |
| Antigravity | `~/.gemini/config/rules/claude-skills-local-machine-facts-01.md` 起的 `always_on` 分片，不占用 `~/.gemini/AGENTS.md` |

- `name` 必填且唯一，使用 1 到 44 个小写英文字母、数字或短横线，首字符不能是短横线。
  生成的标记名统一加 `local-`。`source` 必填，可用 `~/`、绝对路径或相对于配置文件的路径。
  只存机器事实与使用约定。正文会写入各客户端并随规则加载，禁止写密钥、令牌或凭据值。
- `enabled` 默认 `true`。`platforms` 默认 `["windows","linux"]`，
  `targets` 默认 `["claude","codex","cursor","antigravity"]`，可指定非空子集。
  目标模板由 `skills.manifest.json` 的 `local_rule_targets` 声明。本机 `clients.<名称>.enabled`
  控制默认选择，显式 `-Client` 或 `--client` 沿用原有选择逻辑。Claude 只参与指向它的私有规则，
  不创建技能链接。禁用、改名或移除条目会留下原投影，旧内容仍可能被加载。首次迁移手抄内容、
  停用或改名时，核对后清掉相应旧块和专用文件。
- 同一文件里的受管块先合成，再按文件原子替换。源文件缺失、为空、夹带受管标记，或目标块
  重复、嵌套、交叉、专用文件无受管标记时，预检失败，整轮规则不写入。Antigravity 沿用
  `## ` 分节，预留文件头和标记的空间，按 CRLF 计算每片严格小于 24,000 个 UTF-8 字节。
  单节放不下时需要拆成多个二级标题。缩短正文后只清理该条目多出的受管分片。

### 隔离核对私有技能

Windows 上验证私有技能改动时，在本轮临时目录准备一份单独的 JSON 配置，只保留要测的
`local_skills` 条目。把待验项的 `source` 指向候选目录，配套技能也要列出。相对路径按这份
配置所在目录解析。下例以临时配置 `candidate.json` 为输入。

```powershell
$tempRoot = if ($env:CODEX_TASKBOARD_ROUND_TEMP_DIR) { $env:CODEX_TASKBOARD_ROUND_TEMP_DIR } else { $env:TEMP }
$trial = Join-Path $tempRoot ([guid]::NewGuid().ToString("N"))
& ./scripts/deploy_skills.ps1 -TargetHead HEAD -LocalConfigPath (Join-Path $tempRoot "candidate.json") `
    -RuntimeRoot (Join-Path $trial "runtime") -LinkPath (Join-Path $trial "entry") -SkipSync
```

`-SkipSync` 仍会切换 `-LinkPath` 并在 `-RuntimeRoot` 下清理旧快照，所以两处都要隔离。
从临时 `entry/<技能名>` 运行离线回归，按下节排除规则核对候选与快照的文件清单和逐文件摘要。
正式发布另读本机配置中的私有源，合并公开提交不会带走被 Git 忽略的候选。发布后按相同方法
核对私有源和实际运行入口，单看公开提交号无法判断私有代码是否生效。

### 看板发布交接

Windows 看板的自动发布可以接手一份已验证的私有技能补丁。只用于已有受管快照、配置在
`<RuntimeRoot>/sync.local.json`、目标是已启用的 `<RuntimeRoot>/../local-skills/<name>` 真实目录的机器。
普通部署和显式 `-TargetHead` 沿用当前私有源，不消费交接单。私有内容、补丁、交接单都留在本机。

1. 在隔离目录对照当前快照和可编辑源。按下节 v1 合同核对**全部启用项**的完整指纹，应用补丁、
   运行离线样本、核对新指纹，再反向应用并逐文件确认回到原版。两次都使用
   `git -c core.autocrlf=false -c core.whitespace=cr-at-eol apply`。交接期间目标目录若有链接或
   v1 忽略的条目会停止，以免整目录替换丢失未核验的文件。
2. 在本机看板数据目录 `artifacts/claude-skills/claudeskills_<本卡数字>/local-skill.json` 写 UTF-8
   无 BOM 对象。字段为 `name`、`before`、`after`（分别为发布前、发布后的 64 位小写指纹）、
   `patchCard`（补丁所在卡数字）、`patchHash`（补丁原始字节的 SHA-256 小写摘要）、`reverse`（布尔值）、
   `offlineTests`（已核准可离线执行的 Python unittest 用例数，无此套件填 0）。发布器只读同项目
   `claudeskills_<patchCard>/<name>-<patchCard>.patch`，不接受命令或自选路径。
3. 在公开提交说明尾部留一个空行，再写 `Local-Skill-Handoff: <本卡数字> <交接单原始字节的 SHA-256 小写摘要>`。
   发布器只在看板通过 `CODEX_TASKBOARD_DEPLOY_TARGET_HEAD` 指定版本时读取当前快照以来的新提交，
   包括合并进来的提交。一次只接一单。缺交接单、摘要不符、其他私有技能同时变化或客户端有冲突时停止。
   `-DryRun` 只核对输入并预报目标指纹，`-SkipSync` 不可用于交接。
4. 补丁只应用于未封存的暂存副本。已是目标指纹就跳过应用。发布器复算内容、检查补丁可逆性、
   预演同步，切换后从入口跑 `Doctor`，复核实际指纹和指定的 `scripts/test*.py` 离线套件。
   测试缺失、跳过或失败都会报错，恢复旧联接和客户端。通过后再校验可编辑源，替换该技能，
   在 `<RuntimeRoot>/.previous-<name>-<随机编号>` 留下原目录。发布日志的 `[handoff]` 记录实际版本和备份位置。
   若进程在两次目录移动之间退出，同一版本重试时会核对交接单、已切换的快照和暂存的旧目录后再继续。
   回退私有内容需新交接单，沿用原补丁，交换前后指纹，翻转 `reverse`，核定回退版用例数。

### Windows 只读版本快照部署

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy_skills.ps1 -DryRun
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy_skills.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/deploy_skills.ps1 -TargetHead <commit-sha>
```

`deploy_skills.ps1` 按 `-TargetHead`（未传时优先读 `CODEX_TASKBOARD_DEPLOY_TARGET_HEAD`，
仍空则取 `HEAD`）通过 `git archive` 导出不含 `.git` 的干净文件树；若存在当前平台匹配且启用的
`local_skills`，则按 **v1 确定性内容指纹合同**计算 `localSkillsHash`（与下游
`todo_hub/scripts/ensure_claude_skills_deploy.mjs` 逐字节一致）：

1. 按 `name` 做 ASCII 字典序升序（`StringComparison.Ordinal`）；无启用项时 `localSkillsHash = null`、
   `localSkills = []`，发布目录名保持 `<12位小写短SHA>`。
2. 递归遍历各私有技能 `source` 下所有常规文件，跳过任意目录段或文件名（忽略大小写）为
   `__pycache__`、`.git`、`.DS_Store`、`Thumbs.db` 以及扩展名为 `.pyc` / `.pyo` 的条目。
3. 相对路径统一用 POSIX `/` 并在每个技能内按 `StringComparison.Ordinal` 升序排列，向单个 SHA-256
   增量哈希器依次喂入 UTF-8 `"<skillName>\0<relPath>\0<fileByteLength>\0"` + 原始文件字节 + `"\n"`，
   取 64 位小写 hex 为 `localSkillsHash`，发布目录名为 `<12位小写短SHA>-<localSkillsHash前8位>`。
4. 在 `Set-TreeReadOnly` 之前将启用的 `local_skills` 拷贝为 `$stagingDir\<name>` 下的**真实目录与
   真实文件**（禁止联接/软链，排除上述构建/系统垃圾文件），写入 `.deploy-meta.json`（含 `commit`、
   `shortCommit`、`localSkillsHash`、`localSkills`、`deployedAt`、`sourceRepo`），整棵树加 `ReadOnly`
   后原子移入 `<RuntimeRoot>/releases/<releaseId>`；复用已有发布目录时同时校验 `commit` 与
   `localSkillsHash`（不匹配则 fail-closed 报错）。

随后安全切换 `<LinkPath>`（默认 `~/.claude/skills`）目录联接（遇到普通真实目录或文件
fail-closed 报错，不覆盖），并调用新快照内的 `sync_skills.ps1 -Command Sync -Scope All -RepairLinks`
把四端全部切到新快照：

- **快照态感知**：`sync_skills.ps1` 读取 `$sourceRoot\.deploy-meta.json`；若某 `local_skill` 已
  叠加进快照且 `$sourceRoot\<name>\SKILL.md` 存在，其源路径自动指向快照内真实目录——Cursor 与
  Codex 获得指向快照的受管联接（`-RepairLinks` 可将旧手工源码仓联接平滑切到快照），Antigravity
  的 `~/.gemini/config/skills.json` 保持**单条**指向当前快照路径的条目，其 `include_only` 自动包含
  所有启用的公开技能与按 ASCII 序附加的 `local_skills`。
- **非快照独立态**：直接对源码仓跑 `sync_skills.ps1` 且 `local_skills` 指向仓外目录时，Cursor 与
  Codex 按 `source` 建联接，Antigravity 跳过仓外项并输出清晰提示（不把不存在的相对路径写入
  `include_only`）。
- **跨格式原地替换**：`Get-ReleasesRootFromSource`、`Test-ManagedSourceRoot` 与
  `Get-ReleaseEntries` 均识别 `^[0-9a-fA-F]{7,40}(?:-[0-9a-fA-F]{8})?$`，支持 `<12位短SHA>` 与
  `<12位短SHA>-<8位指纹>` 之间无缝原地替换与旧版清理；匹配多条时仍报 `DuplicateRepoEntry`
  冲突不覆盖。

最后清理超出 `-KeepReleases`（默认 5）的最旧版本且永不删除当前活跃版本；旧目录被占用时仅输出
告警，不使部署失败。隔离回归（建议在 Windows PowerShell 5.1 与 PowerShell 7 下均运行）：

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test_deploy_skills.ps1
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test_sync_rules.ps1
```

安全规则：

- 普通文件和真实目录永不覆盖。
- 正确 junction 重复执行不变。
- 指向错误位置的 junction 默认报冲突；只有显式 `-RepairLinks` 才替换链接本身。
- `retired_skills` 声明已经从安装集合移除的名称。同步只移除所选客户端内、指向本仓同名技能的联接或符号链接，包括同一发布根内的历史快照。DryRun 展示待移除链接，Doctor 报告残留。同名真实目录和外部链接保留。Antigravity 随本仓清单更新，Claude 随发布快照切换。
- 不自动删除 manifest 之外的目录，也没有 prune 行为。
- 默认 `Scope=All`；`-Scope Skills` 只管理 skill 链接，`-Scope Rules` 处理公共和本机规则。
- Cursor 公共规则只写专用的 `~/.cursor/rules/claude-skills-ethos.mdc`；若同名目标文件存在但没有
  管理标记，报冲突且不覆盖。声明 `legacy_paths`（如 `~/.cursor/rules/claude-skills-common.mdc`）
  时，仅当旧文件确含 `legacy_names` 的单段合法受管标记才在正式 `Sync` 时安全清理（未受管同名文件
  绝不误删；畸形旧标记报冲突）。
- Codex 公共规则只替换 `~/.codex/AGENTS.md` 的 `claude_skills:global-ethos` 管理区块，区块前后本机内容
  原样保留；遇到 `legacy_names`（如 `claude_skills:global-common`）的单段合法旧区块时原地平滑升级
  为新标记区块（不产生双区块重复加载）；缺失标记时追加，单侧/重复/逆序标记或新旧标记并存时报冲突。
- Antigravity 以 `antigravity_rules_dir` 模式在 `~/.gemini/config/rules/` 下生成按 `## ` 节切分的
  `claude-skills-ethos-*.md`（`trigger: always_on`，默认打包上限 18,000 字节，严格 `< 24,000`
  字节单文件硬上限），不接管同目录其他未受管规则；收缩时仅删除确含受管标记的多余旧分片；对声明在
  `legacy_block_paths`（`~/.gemini/AGENTS.md`）中的旧受管标记块，正式 `Sync` 时安全剥离标记块并完整保留
  块外本机私有内容（无块外非空白内容时删除空壳文件），畸形标记报冲突。
- 脚本只写选中客户端的技能和规则目标，不读取或复制认证、密钥、整份 Codex 配置、Computer Use
  allowlist、Clash 配置或 session 归档。

## 4. Linux 使用方法

Linux 使用与 Windows 相同的 manifest、仓外 `sync.local.json` 查找顺序与 `local_skills`、`local_rules` 声明：

```bash
cp sync.local.example.json ~/.claude/skills-runtime/sync.local.json
bash scripts/sync_skills.sh sync --dry-run
bash scripts/sync_skills.sh sync
bash scripts/sync_skills.sh doctor
```

依赖 Bash、`jq` 与 GNU `realpath`。客户端选择与 [Windows](#3-windows-使用方法) 相同，可以用
`--client cursor` 等参数缩小客户端范围，用 `--scope skills` / `--scope rules` 缩小操作
类型。`local_skills` 声明读取、冲突校验（重名、缺 `SKILL.md`、非法 `targets`/`platforms`）
与快照态感知均与 Windows 对称。安全语义与 Windows 一致：

- 普通文件和真实目录永不覆盖。
- 正确 symlink 重复执行不变。
- 错误 symlink 默认报冲突，只有 `--repair-links` 才替换链接本身。
- 不扫描、删除或接管 manifest 之外的客户端专属目录。

旧 `scripts/sync_cursor_skills.sh` 只是一层兼容包装，内部调用 manifest 同步器。当前只支持并
验收 Linux，不宣称支持 macOS。

## 5. Skill 内的平台路由

安装过滤与运行时选择是两层：

1. manifest `platforms` 与 `sync.local.json` 决定这台机器是否安装该 skill。
2. skill 已安装后，公共 `SKILL.md` 识别当前系统，只加载对应平台 reference 和脚本。

`mmd-explain` 是第一项完整实现：

| 平台 | 只读 reference | doctor | renderer |
|---|---|---|---|
| Windows | `references/windows.md` | `scripts/doctor.ps1` | `scripts/render.ps1` |
| Linux | `references/linux.md` | `scripts/doctor.sh` | `scripts/render.sh` |

公共 `fonts.css` 同时列出 Noto 与 Windows 字体回退；系统不存在的字体由浏览器自然跳过。
Windows 自动探测 `mmdc`/`npx`/`pnpm`、Chrome/Edge/Brave、Microsoft YaHei 与 Segoe UI Emoji；
Linux 自动探测显式 renderer、conda、PATH 和 fontconfig。只有自动探测不够时才在本机设置
`MMD_EXPLAIN_MMDC`、`MMD_EXPLAIN_CONDA_ENV` 或 `PUPPETEER_EXECUTABLE_PATH`，这些值不入 Git。
若 Codex bundled `pnpm` 的配套 Node 不在 PATH，Windows adapter 只为当前渲染进程临时注入，
不写入机器级环境变量。

平台 reference 必须由公共 `SKILL.md` 直接链接，避免深层引用；agent 不读取或执行另一个
平台的安装步骤。未支持的平台只输出 `.mmd`，不得暗示 renderer 已验证。

## 6. ETHOS 与全局指令

项目级与本节的用户级分开维护：项目正文只放 `AGENTS.md`，`CLAUDE.md` 是普通文件，只有
导入与守卫两行；总纲见 [ETHOS 的机械约定](../global/ETHOS.md#机械约定)，两行模板及
Claude 的加载模式与版本差异见 [agent-paths.md](../neat-freak/references/agent-paths.md#跨平台共存策略)。
不双写、不用文件软链替代指针，也不把项目规则转进用户级文件。这项约定不改变 manifest、
同步器或下面的用户级链；全局 `ETHOS.md` 更新仍通过 `Scope=Rules` 分发。

`global/ETHOS.md` 是跨客户端规则的唯一仓内事实源，由确定性脚本 `scripts/compile_ethos.py` 从
Obsidian 主库母本 `1-Zettelkasten/2201-4 Ethos.md` 编译生成（提取 `# 内容` 至 `# 感想` 正文，
将行内代码外的双链浓缩为极短 `[[编号]]` 索引，拼接 5 条厂商中立机械约定，并内置 Antigravity 按
`## ` 节分片后每片 `< 24,000` UTF-8 字节门禁与总体积门禁；`--check` 用于校验零漂移）。客户端入口只做加载适配，
不再各维护一份正文：

| 客户端 | 入口 | 投影方式 | 本机内容边界 |
|---|---|---|---|
| Claude Code | `~/.claude/CLAUDE.md` → `skills/global/CLAUDE.md` | `global/CLAUDE.md` 仅用 `@ETHOS.md` 相对导入 | 用户级入口导入行之外可追加本机规则 |
| Cursor 3.9.16+ | `~/.cursor/rules/claude-skills-ethos.mdc` | 同步器生成带 `alwaysApply: true` frontmatter 的用户文件规则，并安全清理含旧受管标记的 `claude-skills-common.mdc` | 只接管专用受管文件，不碰同目录其他未受管规则 |
| Codex | `~/.codex/AGENTS.md` | 同步器更新 `claude_skills:global-ethos` 标记区块（`managed_block` 拷贝正文；单段合法旧区块 `global-common` 原地升级） | 区块前后内容原样保留 |
| Antigravity | `~/.gemini/config/rules/claude-skills-ethos-*.md` | 同步器以 `antigravity_rules_dir` 模式按 `## ` 节确定性切分生成带 `trigger: always_on` 的模块规则（默认每片 `≤ 18,000` 字节），并从 `~/.gemini/AGENTS.md` 自动剥离历史受管标记块 | `~/.gemini/AGENTS.md` 100% 留给本机私有规则；`config/rules/` 同目录未受管规则不动 |

Cursor 官方稳定入口仍是 Settings → Rules → User Rules；当前 SeraCC 的 3.9.16 已确认实现
`~/.cursor/rules/*.mdc` 用户文件规则。同步器采用文件入口，便于从 `ETHOS.md` 自动更新和
Doctor 比对；旧 Cursor 或云端环境若不加载它，应在官方 User Rules 中放一条读取 `ETHOS.md`
的短规则，不能同时再复制整份正文，避免重复注入。

Codex 不解析 Claude 的 `@import`，所以不能让 `~/.codex/AGENTS.md` 只写
`@skills/global/...`。同步器会把 `ETHOS.md` 正文复制进管理区块；历史上唯一一行
`@skills/global/AGENTS.md` 的旧占位会在精确匹配时迁移，若文件还有其他内容则不删除。

OpenCode 在未配置自己的 `~/.config/opencode/AGENTS.md` 时会回退到 Claude 用户规则，但它
不保证解析 Claude 的递归 `@import`；本机尚未安装 OpenCode，本切片不宣称已做运行时验收。
若以后启用，应在 manifest 增加独立 target 或通过 OpenCode `instructions` 直接指向 `ETHOS.md`。

不要同步整份 `~/.codex/config.toml`。Codex 个人全局习惯放用户级 `AGENTS.md`，仓库规则放
作用域最接近项目的 `AGENTS.md`；两层一并生效。

Windows 的编译校验与 managed-rule 隔离回归：

```powershell
python scripts/compile_ethos.py --check
python -B -m unittest scripts/test_compile_ethos.py
powershell -NoProfile -ExecutionPolicy Bypass -File scripts/test_sync_rules.ps1
```

覆盖首次创建、DryRun、Doctor 漂移、幂等不改 mtime、块外内容保留、精确旧占位迁移、
`global-common -> global-ethos` 原地平滑升级、Antigravity 按 `## ` 分片生成与收缩清理、
`~/.gemini/AGENTS.md` 历史受管块剥离（保留 `cpu005` 等本机内容或删除纯受管空壳）、旧受管 Cursor
文件清理（含未受管同名文件保护），以及畸形/新旧并存/未受管文件冲突。Linux 隔离回归运行 `bash scripts/test_sync_rules.sh`。两端均覆盖单源四端更新、双块合并、分片上限、冲突阻断、客户端筛选和无配置兼容性。

## 7. 会话搜索跨机器

模型机（看板派发 Claude 的机器）从看板配置 `~/.taskboard/data/remote-claude.json` 读取，仓库里不写机器名。
看板派发时已把那台的记录增量镜像到项目机 `~/.claude/projects/taskboard-remote-<主机名>/`，脚本先搜镜像，
再经 ssh 只取没镜像或镜像落后的那几份（例如 Sarah 直接在那台机器上开的对话），放临时目录、搜完即删。
连不上时照常给出镜像结果并提示可能漏掉。没有这份配置的机器只搜本机。

Cursor 的 IDE 和命令行对话都落在 `~/.cursor/projects/*/agent-transcripts/`。Antigravity 优先读
`transcript_full.jsonl`，因为 `transcript.jsonl` 会截断长消息。

## 8. 并行写入约束

两个 agent 不得同时写同一 checkout。每个并行任务使用独立 worktree 和独立分支，通过 Git
commit/merge 协调。Handoff 可以在 Local、worktree 和匹配的 SSH host 项目间移动 task，但
同一分支不能同时 checkout 在两个 worktree。

## 9. 验收矩阵

| 场景 | 期望 | 本切片 |
|---|---|---|
| 两台 Windows 首次 `-DryRun` | 预览技能链接、Antigravity 清单与规则变更，不改磁盘 | 已实现 |
| 两台 Windows 正式 Sync 后 Doctor | 启用的技能指向当前快照或所选源码，重复运行幂等 | 已实现 |
| 客户端已有真实目录 | 报冲突并保留原目录 | 已实现 |
| 现有错误 junction | 默认报冲突；`-RepairLinks` 才替换 | 已实现 |
| `mmdexplain` 别名退役 | manifest 只保留 canonical；旧链接不由 prune 自动删除 | vmcc 与 `1ljnof8iufvprec` 已清理；其他曾安装机器待各自清理 |
| Codex `.system`/插件缓存 | 不扫描、不删除、不覆盖 | 已实现 |
| 每机不同安装根/客户端组合 | untracked override 可改 root/enabled | 已实现 |
| skill 平台过滤 | Windows/Linux 只管理 manifest 中包含当前平台的条目 | 已实现并在两平台隔离 dry-run |
| 逐-skill machine override | 关闭 canonical 时 alias 同时停止管理；未知名称报错 | 已实现并在两平台隔离 dry-run |
| Linux 首次 dry-run | 报告 Cursor/Codex symlink 计划，不创建目录 | 已在 Linux host 实机验收，零冲突 |
| Linux Sync、Doctor、重复 Sync | manifest 声明的 skill 链接与规则投影分别通过，重复运行幂等 | 已在 Linux host 实机验收 |
| Linux 冲突与修复 | 保留真实目录；错误 symlink 仅显式 repair | 已实现并在 Linux host 隔离验收 |
| Windows `mmd-explain` | doctor 探测浏览器/字体；真实 renderer 生成中文与 emoji 正常的 PNG | 已在当前 Windows host 用 bundled pnpm/Node 实机验收；第二台待执行 |
| Linux `mmd-explain` | doctor 通过；真实 conda renderer 生成中文与 emoji 正常的 PNG | 已在 Linux host `/tmp` 验收 |
| `session-search` 四家原始记录 | 工具输出、注入规则、子代理不计入；镜像与补取去重；模型机或看板连不上时明说；看板输出缺字段时报错退出 | 2026-12-24 Windows 夹具与 SeraCC 真实记录通过（含模型机上无镜像的对话）；Linux 待实机验证 |
| Remote Control | 每个控制端与每个 host 单独配对；同账号不视为已配对 | 人工验收 |
| SSH host | key + 最小权限账户 + VPN/mesh；无公开 app-server listener | 人工验收 |
| Windows Computer Use | 在执行 host 前台运行，保持解锁；allowlist 不跨机 | 人工验收 |
| Git 敏感边界 | auth、私钥、`config.toml`、allowlist、Clash 运行期文件不入库 | 已设计，需 CI 检查 |
| `ETHOS.md` 确定性编译与分片字节门禁 | `compile_ethos.py` 从主库母本编译 `global/ETHOS.md`、保留 `[[编号]]` 索引、验证按 `## ` 分片后每片 `< 24,000` UTF-8 字节与总体积门禁及 `--check` | 2026-12-24 实测最新定稿总体积 `23,797 / 48,000` CRLF 字节，自动切分为 2 片（`16,147B` + `7,816B`，每片远低于 `24,000B` 上限）；单测与主库 `--check` 全绿 |
| ETHOS → Claude adapter | 相对 `@ETHOS.md` 导入只加载一份正文 | 已实现；上线后复验 |
| ETHOS → Cursor user file rule | 生成专用 alwaysApply `claude-skills-ethos.mdc`，并安全清理旧受管 `claude-skills-common.mdc`（未受管同名文件不动） | Windows PS 5.1/7 隔离回归通过；上线后复验 |
| ETHOS → Codex managed block | 更新 `global-ethos` 公共区块（旧 `global-common` 单段合法区块原地升级）且保留机器私有区块 | Windows PS 5.1/7 隔离回归通过；上线后复验 |
| ETHOS → Antigravity antigravity_rules_dir | 在 `~/.gemini/config/rules/` 生成按 `## ` 节切分的 `claude-skills-ethos-*.md`（`trigger: always_on`，每片 `< 24,000` 字节），并从 `~/.gemini/AGENTS.md` 自动剥离旧受管块（保留 `cpu005` 等本机事实或删空壳） | 2026-12-18 Windows PS 5.1/7 隔离回归与 `agy 1.5.32` 实机多文件顺序零截断验证通过；Linux 待实机复验 |
| Antigravity skills.json 清单 | 维护 `~/.gemini/config/skills.json` 本仓 `include_only`（含已叠加的 `local_skills`），保留其他条目，畸形 JSON 或重复本仓条目报冲突；跨版本快照原地替换路径 | 2026-11-25 Windows 隔离回归、本机 Sync/Doctor 与 `agy 1.5.16` 实机验证通过；2026-12-16 扩展 `releases/<hex>` 与 `-LegacySourcePaths` 原地替换及 `DuplicateRepoEntry` 冲突保护；2026-12-18 扩展 `releases/<hex>-<8hex>` 与 `local_skills` 纳管及仓外配置自动发现，PS 5.1/7 隔离回归通过，Linux 待实机复验 |
| Windows 只读版本快照部署与回退 | `deploy_skills.ps1` 导出不含 `.git` 的只读快照、支持仓外 `<RuntimeRoot>/sync.local.json` 与 `local_skills` 真实只读叠加及 v1 确定性 SHA-256 指纹命名、fail-closed 切换 `~/.claude/skills` 联接、自动刷新四端、按 `-KeepReleases` 清理旧版并支持按 `-TargetHead` 幂等回退 | 2026-12-16 初版 PS 5.1/7 隔离回归通过；2026-12-18 补齐 `local_skills` 叠加、v1 指纹跨语言对齐与仓外配置查找，Windows PowerShell 5.1 与 PowerShell 7 隔离回归（`scripts/test_deploy_skills.ps1`、`scripts/test_sync_rules.ps1`）全项通过；下游 `ensure_claude_skills_deploy.mjs` 对齐与实机迁移由父卡 TODOHUB-1085 接续 |
| 两个 agent 并行 | 独立 worktree/branch，不共写 checkout | 流程约束 |

## 10. Hermes 接入（评估，未实施）

Hermes（Nous Research 的 agent 框架）作为常驻助手跑在 Lightsail，经飞书对话。2026-09-23
实查的现状与结论如下；是否实施待 Sarah 拍板，拍板后按 `conventions.md` §13 进
`decisions.md`。

**现状。**

- 规则：COMMON 由私有仓 `lightsail-playground/hermes/sync_rules.ps1` 从管理机经 ssh 写进
  `~/.hermes/SOUL.md` 的 `claude_skills:global-common` 标记区块——与本仓 Codex 投影同一套
  标记，但要人在管理机上手动跑。实查时区块停在 2026-09-08，已落后 COMMON 一处改动。
- skills：Lightsail 上没有本仓的 clone，Hermes 只认自己的 `~/.hermes/skills/`（按类别分目录，
  手动拷来的放 `local/`）。`local/hv-analysis` 与本仓当前版本逐字节相同，是早先手动拷的。

**格式不需要转换层。** Hermes 的技能就是目录 + `SKILL.md`（YAML frontmatter 的 `name` /
`description`，另认 `platforms` 与 `metadata.hermes.*` 条件字段），与 Agent Skills 规范同一套；
`references/`、`scripts/` 按渐进加载处理。它还原生支持 `config.yaml` 的
`skills.external_dirs`：递归发现其中的 `SKILL.md`，跟随符号链接；外部目录视为「他人拥有」，
Hermes 自主的技能维护（curator、后台复盘）不改它，只有用户当面让它改时才会写。与
`~/.hermes/skills/` 重名时本地优先、静默遮蔽外部同名项。

**建议做法（未实施）。**

1. Lightsail 上 clone 本仓（公开仓，https 只读即可），manifest 新增 `hermes` 客户端，
   `root` 设成一个专用目录（如 `~/.hermes/external-skills/claude_skills`），由 Linux 同步器照
   现有语义逐 skill 建符号链接；`config.yaml` 的 `skills.external_dirs` 指向这个目录。只链
   manifest 声明给 `hermes` 的 skill，不把整个 clone 挂进去——否则依赖 SeraCC 本机看板、
   Claude/Codex transcript 或桌面宿主的 skill 也会出现在 Hermes 的技能列表里。
2. COMMON 改由 Lightsail 上的 Linux 同步器以现有 `managed_block` 模式写 `SOUL.md`，同一套
   标记，接替管理机上的手动脚本。
3. 触发挂在 Lightsail 的定时任务上：`git pull --ff-only` 后跑同步；clone 脏了或不能快进时
   只报错不动。触发点不能是「记得在管理机上跑一下」——上面那一处漂移就是这么来的。
4. 接线后删掉 `~/.hermes/skills/local/` 里与本仓同名的旧拷贝，否则它们会静默遮蔽同步来的
   新版本。

候选的首批 skill：`article-ingest`（Linux 本机抓取，gate 客户端本来就在 Lightsail）、
`hv-analysis`、`grilling`、`steelman`。不给的：`taskboard`
（看板只在 SeraCC 本机）、`session-search`、`neat-freak`（依赖支持客户端的对话记录与记忆）、`ui-options`（Linux 可用 Node 单独封装真页面，完整交付仍需本机 Chrome、运行时加载的 playwright-core（1.x 正式版，最低 1.64.0）和草稿目录，见[两段式核验](../ui-options/references/usage.md)）。

**不做的代价与门槛。** 当下没有 Hermes 必须用的新 skill；按需把单个 skill 手动拷进
`skills/local/` 仍然可行，代价是会像 SOUL.md 一样悄悄过期。触发实施的门槛：出现第二个要给
Hermes 用的 skill，或 Sarah 重新把 Hermes 当主力入口用。

## 11. 官方参考

- [Codex skills：保存位置、symlink 与渐进加载](https://learn.chatgpt.com/docs/build-skills)
- [Agent Skills 规范：SKILL.md frontmatter](https://agentskills.io/specification)
- [Codex Remote Control、SSH host 与跨 host handoff](https://learn.chatgpt.com/docs/remote-connections)
- [Computer Use：Windows 前台运行与本机 app policy](https://learn.chatgpt.com/docs/computer-use)
- [Codex worktree 与 Local/Worktree handoff](https://learn.chatgpt.com/docs/environments/git-worktrees)
- [Claude Code：CLAUDE.md 导入与相对路径解析](https://code.claude.com/docs/zh-CN/memory#importing-additional-files)
- [Cursor Rules：项目规则与全局 User Rules](https://docs.cursor.com/context/rules)
- [OpenCode Rules：全局文件、Claude fallback 与 instructions](https://opencode.ai/docs/rules/)
- [Antigravity Rules：全局 AGENTS.md 与 `@[label](path)` 文件内联](https://antigravity.google/docs/rules)
- [Antigravity Skills 与 Customization Discovery（`~/.gemini/config/skills.json`）](https://antigravity.google/docs/customization-discovery)
