---
name: taskboard
description: SeraCC 与无影待办看板：查历史卡、判断建卡落点、读卡、认领、改状态、评论、挂关系、交付回写。用户说 todo、看板、面板、「我做过某某卡吗」，输入含卡片编号（如 TODOHUB-3）、e-taskboard、看板派发指令，或需要记录新待办时使用。
---

# taskboard — 操作中央看板

待办的事实源是卡片所属的看板。默认 `taskctl` 连本机（todo_hub 仓 `dashi-taskboard/` 里的 dashi fork）。
有卡号就直接用 `taskctl issue get <卡号>` 读正文、`taskctl comment list <卡号>` 读评论。卡在另一块看板时，这两条命令会自动转过去读并标明来源。
在 SeraCC 或无影新建卡、查历史卡前，先读[跨看板路由](references/cross-board.md)。按派发须知操作已有卡时，使用须知指定的看板。
`taskctl` 读卡、搜卡、列卡默认只回用得上的 JSON 字段，直接读，不接管道裁剪；要全部内容加 `--full`。
改卡、发评论只回一行回执，带新的 `version`。读评论和 `consult` 默认输出纯文本，要结构带 `--json`。卡片编号以看板或 prompt 给出的为准，不猜、不派生、不改写前缀——编号错了会把工作记到别人的卡上。

**判成功要看 `error` 字段或退出码，不能只看输出能否解析**：用法错误、版本冲突返回的同样是合法
JSON，`JSON.parse` 成功不代表写进去了。

**给另一张卡递话**直接用 `taskctl comment add <卡号> --body "要说的话"`。对方在跑且能插话时自动送进本轮，
没在跑、插不进或没赶上就留到下次开工，不另开轮。只有 `commentDispatch.receipt=accepted` 才能说会话已收下，
待收不算送达。持卡会话给本卡记进展不会插给自己。要点名请人答复才用 `--ask`，明确调整预约才用 `--wake`，
详见 `taskctl help comment add`。

## 先认这一轮：读哪份

各类轮次的规矩互不相同，只读这一轮用得上的。判据只看收到的指令原文，不猜；前六行从上往下命中
第一行即止，最后一行与之叠加：

| 指令原文里有 | 是哪一轮 | 照什么做 |
|---|---|---|
| `## 本轮须知（…）`，括号里是直接交付、带队统筹或共同讨论 | 看板自动起的轮次 | 照须知做，这一轮的规矩以须知原文为准；汇报另看下面「交汇报」 |
| 带投递号（`deliveryId`）的投递：新评论回应、子卡停住、这一轮的子卡全部结了、家族复查 | 系统投递轮 | 以本次投递为准，按它回应、处理或交汇报；家族类另读 [fork-cli.md](references/fork-cli.md#子卡停住) |
| 没有新须知，但同一会话早先收到过本轮须知（如「上一次没做完就停下了」「工作目录换成 …」） | 自动轮续做 | 须知不重发，仍照早先那份做 |
| 以上都没有，卡是直接交付（`deliver`） | 人手派的会话 | 读 [deliver.md](references/deliver.md) |
| 以上都没有，卡是共同讨论（`discuss`） | 人手派的会话 | 读 [discuss.md](references/discuss.md) |
| 以上都没有，卡是带队统筹（`coordinate`） | 人手派的会话 | 照看板给带队卡的须知做：读 `~/.taskboard/app/dashi-taskboard/shared/contracts/stage-notices.ts` 里 `coordinate` 那一段，建子卡另看下面「建卡」 |
| 卡属于 todo_hub 项目（与上面各行叠加） | — | 本卡要往决策记录追加拍板节时读 [notes-page.md](references/notes-page.md) |

「人手派的会话」是她自己开对话交代的。看板的「派遣」按钮只把卡放回排队，起来的是自动轮。看板自动起的
轮次由派发器挪本卡状态，自己不挪（TODOHUB-349 实撞）。同一对话里后到的投递只管它自己那一轮：自动工作轮
之后收到「子卡全部结了」，[整个家族的汇报](references/fork-cli.md#家族收口)怎么交、状态由谁处理，都按当次投递执行。

## 调用方式

`taskctl <子命令>`。PATH 找不到时，在 PowerShell 用显式路径，**写正斜杠**：

```
node (Resolve-Path ~/.taskboard/app/dashi-taskboard/cli/taskctl.mjs).Path <子命令>
```

exit code 3 = 看板服务没在跑。跑一次幂等拉起再重试，**不要自己 `npm start`**——那是拿开发代码
配空数据库冒充生产：

```
powershell -NoProfile -ExecutionPolicy Bypass -File (Resolve-Path ~/Projects/todo_hub/scripts/board.ps1).Path ensure
```

- 命令、参数与取值现查 `taskctl help` / `taskctl help <资源> [动作]`（从 taskctl 解析表生成，
  含本 fork 独有语义）；help 打印不了的几句见 [references/fork-cli.md](references/fork-cli.md)
- 交付纪律以本 skill 为准，help 只管语法

## 会话归属与写入方标识

每个写操作都要归属到一个会话，否则看板认不出这张卡是谁在做、「查看对话」也打不开。读操作不需要。

- Codex 内自动读 `CODEX_THREAD_ID`。
- Claude Code 内：桌面 App 里跑时取 `CLAUDE_CODE_HOST_SESSION_ID`（侧栏那行编号去掉 `local_`
  前缀），终端裸跑才取 `CLAUDE_CODE_SESSION_ID`。两者都不用显式传。**顺序不能反**——
  `claude://resume?session=` 只认宿主 id，拿 CLI id 会导入成一条无标题的重复记录。
- Cursor 内自动读 `CURSOR_CONVERSATION_ID`（派发器起 `cursor-agent` 时注入；IDE 聊天窗口没有）。
- Antigravity（命令 `agy`）的工具进程注入 `ANTIGRAVITY_CONVERSATION_ID`（当前会话 UUID）和
  `ANTIGRAVITY_AGENT`（身份标记）。`--agent agy` 是 `--agent antigravity` 的别名，落库统一记
  `antigravity`。
- 同时继承多个 agent 的会话变量时，Windows 上 taskctl 从当前进程向上找最近的原生宿主
  （Antigravity 对应 `agy.exe`），并核对它是否对应其中一个会话变量。无法核实时显式指定写入方和会话。
  Antigravity 用 `--agent antigravity --thread-id <当前会话 UUID>`，缺少自动注入时也用这两个参数。
  非交互新会话用 `agy --print <提示词> --output-format stream-json`，编号取流里的
  `init.conversation_id`。**不要从 brain 目录的修改时间猜会话编号。**
- Antigravity 的「查看对话」提供终端命令 `agy --conversation <UUID>`，按原编号续聊。
  Windows 上找不到 `agy` 时，用 `LOCALAPPDATA` 下的 `agy/bin/agy.exe` 执行同一命令。
- 没有环境身份时，同时传 `--agent <写入方>` 和 `--thread-id <当前会话 UUID>`。只给编号时，看板
  须能查到该会话的归属。连 UUID 都没有就用 `claude-YYYYMMDDHHMM` 一次性 id，同一会话从一而终。
- 写入方标识 `--agent codex|claude|cursor|antigravity` 决定看板署名和会话入口，自动识别规则见
  `taskctl help` 的全局选项——**Cursor IDE 的聊天窗口必须显式带 `--agent cursor`**，别记成 claude。
  `consult` 的 `--agent` 指咨询对象，发起者身份用 `--caller-agent`，见 `taskctl help consult`。

## 分区：每一列装什么

挪状态前先跑 `taskctl help statuses`：打印七列的字段值、界面文案、判据与「球在谁手上」，直接读
todo_hub 的状态语义模块，本文不抄。**判据一栏是归位的唯一依据**——只看判据就能定位，不靠「这个
她大概想看吧」的感觉。

「球在谁手上」按 agent 视角读：`todo` 一挪进去就等于放手，派发器几秒内就可能领走；
`in_progress` 只有绑定的那个会话能动；写着 Sarah 的列是等她动手的地方，等她的卡必须停在那里
（见下面流转规则）。

流转规则（挪本卡状态之前先按「先认这一轮」确认这一轮归不归你挪）：

- **先读后动**：已有卡先 `issue get` + `comment list`，读完描述和最新评论再决定动不动——评论是
  现行需求，含打回重做。评论说等待／别执行时，停下汇报，不改状态。内嵌图片附件只在理解需求
  确实需要时下载。
- **认领**：可开工的 `todo` 带当前 `version` 挪 `in_progress`，成功之前不继续。已是
  `in_progress` 的卡只有绑定当前会话才继续，**别的会话认领的卡永远不碰**——两个会话同时写同
  一张卡会互相覆盖。
- **版本冲突**：并发写用最新 `version` + `--if-version`。冲突就重新 `issue get` + `comment list`，
  仅当它仍是可认领的 `todo`、未绑他会话、未归档、描述评论都没变时，用新 version 重试一次；否则
  停下汇报，不循环抢占。
- **对接 Sarah 的卡由她确认**。Agent 不直接把卡挪到 `done`。对接父卡的子卡上线后由看板
  直接结成「完成」，不进「等你确认」，也不用父卡收。
- **共同讨论卡的「验收标准」留空也能进 `todo`**。直接交付和带队统筹至少要写一条 Sarah 能感受到的结果，
  Sarah 建的卡或她自己挪的卡不拦。把评论里说定的改动归到这一栏，写法见「两层验收标准」。
  默认排队、暂存例外与缺关键答案时的处理见「建进哪一列」。`backlog` 可以只是种子。
- **等她的卡必须停在她会看的列**：等确认、要她拍板才能继续，都是 `in_review`；不要把等她的卡
  留在 `backlog` 指望被看到。**干不下去用 `blocked`**（按上表判据），**不再做用 `canceled`**，
  不从 `in_progress` 跳过汇报直接改状态。
- **拍板要回写卡片**：会话里讨论出的结论，把「拍了什么、落在哪些文件、这张卡还剩哪半没做」写回
  卡片评论或描述——只写进 decisions.md 或规则文件，从看板上看等于什么都没发生。

## 字段权限与推进方式

- **谁能改**：推进方式、执行 agent、对接人、挂摘关系，所有 agent 都能改。标题、描述、状态等其余字段
  在有人做这张卡时，只有持卡会话能改，向父卡交付的子卡还可由直属父卡会话改；没人在做时谁都能改。
  立刻派发和永久删除只有 Sarah 能做。被拒时改发评论。
- **对接人**（`reportsTo`）决定成果交给谁：父卡 = 上线后直接完成，由父卡最后汇总；Sarah =
  停在「等你确认」由她确认。网页详情补挂已有卡时，可同时选「父卡」或「我」（Sarah），默认「父卡」。
  命令行的一步补挂和单独交接见[旧卡补挂与交接](references/fork-cli.md#旧卡补挂与交接)，子卡原执行会话照旧。
- **推进方式**（`advanceMode`）：`deliver` 直接交付（默认）/ `discuss` 共同讨论 / `coordinate`
  带队统筹（守章程、拆派子卡，自己不改代码；子卡全部结了做一次整体检查再汇报）。
  需要她参与才能成形的，建卡时用 `--mode discuss`。`todo` 列的讨论卡由派发器起只调查不实施的预调研轮。改推进方式只改字段、不起会话，转实施见 discuss.md。
- **上线到哪**由项目「执行目标」的目标分支决定，要不要先批准看项目的发布审批策略；卡上不设目的地，
  每张卡独立发布。

## 建卡

在 SeraCC 或无影先按[跨看板路由](references/cross-board.md)选目标看板和项目。在本机可用
`context current` 确认当前项目；在目标看板用 `issue search --project <项目 id> <词>…` 或对应入口找同题旧卡（含完成卡）。
撞上未交付的同题卡在那张卡评论追加，不另建；同一看板上旧卡已交付时，新建同时 `--related` 它。
琐碎请求不上板；粒度按 todo_convention.md（一个会话
能做完为界）。独立卡是常态；一个需求大到必须拆才建家族（父卡守方向，子卡实施）。加需求保持原卡范围。

- **要上线的改动才建子卡，数量不限**：每张子卡都要对得上父卡描述或验收标准里的一条结果，对不上的不建。
- **查一下、审一下、出对照方案的事不建卡**：Sarah 明确要求这类事用你自带的子代理做；没有子代理，
  或想听另一家模型的意见，就用 `taskctl consult`。这条管的是做一张卡途中冒出来的事，她点名要单独
  调研的卡照建。
- **家族只有两层**：给子卡再建子卡、把带着子卡的卡挂到别的卡下面，看板都会拒绝。子卡嫌活太大时不自己拆，
  用 `taskctl issue move <本卡号> --status blocked --blocked-reason <建议怎么分>` 交回父卡重新分。
- **家族可跨项目**：在同一看板上，`issue create --parent <卡号>` 可指定另一个项目的直属父卡，
  子卡默认向该父卡交付（`--reports-to user` 可在建卡时指定向 Sarah 交付）。已有卡见
  [旧卡补挂与交接](references/fork-cli.md#旧卡补挂与交接)。跨仓拆分以当轮派发须知为准，长期说明见
  todo_hub 的 `dashi-taskboard/shared/contracts/stage-notices.ts` 与 `docs/agent/saga.md`「家族」。
- **建进哪一列**：默认 `todo`（等待认领），拿不准是否该暂存也进 `todo`；只有命中下面明确
  例外才进 `backlog`（待立项）。
  - Sarah 在卡描述、评论或对话里要求「建卡」「分两张卡」「这个单独做」「之后要做 X」，以及
    agent 在主动工作中判断出的可执行后续，都默认排队；不以「未明确授权／只是 agent 提的／
    想让她再看一眼／拿不准」为由暂存。建卡 agent 从原话与上下文补齐对象和边界，直接交付和带队统筹
    还要写清外部结果和可独立判定的验收标准，不等她补描述或拖卡。
  - 实施前确需她先回答关键问题，或她要求先讨论 → 用 `--status todo --mode discuss` 建卡。
    验收标准写批准后要做成什么，还不知道就空着。描述写要弄清的问题、背景（她的原话和未核实的猜想）、
    硬边界、已定的事、走不通的路和该查的一手数据，不写「什么算好方案」。可逆的实现选择自行判断。
  - 有明确前置卡 → 建 `todo` 时同时 `--blocked-by <前置卡号>`，不拿 `backlog` 表达等前置。
    前置尚未卡片化时按她的原话整理成卡，再带真实关系创建后续卡；不虚构依赖或前置已完成的事实。
  - `backlog` 只用于她明说「先记一下／待立项／先别做」的暂存，以及来源本身是她未审阅的
    inbox 采集、访客建议等等待筛选通道；主动工作中发现的后续不归入这类采集内容。同段话既有
    具体请求又明确先别做时，服从暂存要求。
  - 排队不扩大高风险、破坏性操作或外部代发的授权；讨论卡只调查不实施，转实施仍由她拍板。
    不批量迁移存量卡。等待认领卡必须显式传 `--status todo`，不依赖 CLI 省略值。
- **验收项必须能独立判定**：每张卡（包括家族子卡）只验自己的交付物。比如「后端就绪」可以独立验，
  不等 UI 长出来。必须等兄弟卡或整条链跑通才能验的，回去重切边界，不靠「验收时一起看」兜。
- **追加还是新卡**：新发现落在某张**未交付**卡的现有验收范围内 → 在那张卡评论追加；自成
  验收标准、或相关卡已交付／在验 → 新建卡并挂关系。拿不准固定走「新卡 + related + 评论
  说明」，不留自由裁量空间。
- **parent 答归属、blockedBy 答时序**：parent = 属于哪个需求，blockedBy = 开工前必须等谁；
  两者正交、可并存。**无链视为可并行**——判断过两张卡既无逻辑先后、也不改同一片代码，才
  不拉链；有先后，或会改同一片代码（哪怕先后无所谓），都要拉 blockedBy，先后无所谓时方向
  任选。派发器的 blocker 门就是这张图的执行器，不另写调度规则。判据之外不额外挂关系。
- **同主题禁止孤儿卡**：同主题卡按本节开头的方式查找；同一看板上与现行活跃卡同主题的新卡必须
  挂关系——有父卡挂 parent，无父卡时与同主题卡拉 blockedBy。判断走严，拿不准只挂 related 并
  评论说明。挂关系不改对方卡的会话归属，别人正在做的卡照挂不误（见 `taskctl help issue
  relation`）。
- **关系跟着建卡一起给，不建完再挂**：建卡时已知的关系一律用 `issue create` 的
  `--parent` / `--blocked-by` / `--blocks` / `--related` 一次带上，服务端与建卡同一个事务落库。
  分两次调用，中间那张 `todo` 卡就是一张没人挡的可派卡，派发器几秒内就认领开工
  （TODOHUB-268、TODOHUB-280 实撞，最快 3.8 秒）；建 `backlog` 同样一起给，免得挪 `todo` 前
  忘了补。`issue relation add` 只留给**给已经存在的卡补挂关系**。选项与报错见
  `taskctl help issue create`。

## 两层验收标准

验收标准是卡上单独一栏，只写会改到卡片以外的东西（项目、机器、文件、别的卡）。
「交一份对照方案」这类只关于卡片自己的要求写在描述里。建卡时有验收标准就用 `--acceptance-file`
一次给齐，已有的卡用 `taskctl issue acceptance` 逐条增删改，文件格式见 `taskctl help issue acceptance`。

- **上层写 Sarah 能感受到的结果**，一条一句，比如「上线在 20 秒内」。她不会去试但知道会怎样的事
  （「新版本坏了会自动退回」）和明确不做的事也算。
- **下层写 agent 怎么查这一条**，全部由 agent 自验，不设交给她验的项。「128 个测试全绿」这类每张卡
  都要过的检查，两层都不写。
- 她感觉不到的内部改动，上层写「你感觉不到变化」加图什么，比如「你感觉不到变化，图的是以后加一种
  提醒只改一处」。

写到多细由你把握。

## 正文里提到别的卡写 @ 链接

同一看板的评论、汇报与描述里提到别的卡写成 `[@<卡号>](?project=<该卡项目 id>&issue=<卡号>)`（例：
`[@CLAUDESKILLS-43](?project=claude-skills&issue=CLAUDESKILLS-43)`）；git trailer、命令参数、
文件名仍写裸卡号。另一看板的来源卡写在正文首行，注明看板和裸卡号，见[跨看板路由](references/cross-board.md)。

- 项目 id 取那张卡 `issue get` 里的 `projectId`，**不是卡号前缀改小写**（`CLAUDESKILLS` 的项目
  是 `claude-skills`）；拼错了点开落到错误的项目里。
- 链接是相对查询串，照原样写，不补 `http://…` 或 `/` 开头——本机、公网下点开才都落在同一个
  实例上。
- 看板的须知不带这条，各类会话都以本节为准。生成与识别这种链接的代码在 todo_hub
  `dashi-taskboard/shared/card-mention.mjs`，格式变了以它为准。

## 正文中的 LaTeX 公式

卡片描述和评论正文里可以直接写 LaTeX 公式。行内用 `$…$` 或 `\(…\)`，块级用 `$$…$$` 或 `\[…\]`。
同一段含金额时，公式优先用反斜杠分隔符。要原样显示美元符号，可以写 `\$`。

## 交汇报

把球交回 Sarah 或父卡，用 `taskctl dispatch report <卡号>`，它就是交付评论，不用另写。所有卡、所有推进
方式、看板派的和她自己开的对话都是这一条。先加 `--template` 打印预填表，填好再用 `--report-file` 提交，
填得不对会当场说怎么改。有哪几格、每格怎么写只看 `taskctl help dispatch report`，这里不抄。

- 中途的进展用 `taskctl comment add`。汇报和进展都用大白话写，按读者不是职业软件工程师来写。
- 给她看的入口只指向生产实例，不指向本会话起的实例，也不让她跑命令拉起什么。同一个链接在一份汇报里
  出现两次时，用同一个具体的名字，免得看成两份成果。
- **改了既有行为的卡**，在「正文」里点名删改了哪几条旧用例、为什么。一条都没动时，写明钉着旧行为的
  是哪条、为什么还留着；说不出理由就是该删没删。

## 材料交付

看板的须知只给本卡的草稿目录，完整规矩在这里。

普通调研结论直接写在汇报或评论里；长文写成看板数据目录 `artifacts/<项目 id>/<卡号小写且短横线换下划线>/`（完整路径取 `taskctl project list` 里该项目的 `artifactsPath`）下的 HTML，汇报或评论里保留摘要和 `./artifacts/<项目 id>/<目录名>/<文件>.html` 相对链接，不为交付进 Git。本地 Markdown 路径不能代替阅读入口；项目工程文档和原理留档页仍按项目规则。

- **目录从项目映射取**：用 `taskctl context current` 或 `taskctl project list` 返回的对应项目
  `artifactsPath`，不从候选工作树的 cwd 推导；项目 id 用卡片的 `projectId`。例如卡号
  `CLAUDESKILLS-63` 的目录名是 `claudeskills_63`。自动轮以本轮实际授权和明确给出的目录为准；
  没有可用映射或写权限时，全文写进汇报的「正文」，不构造不可用链接。
- **只有仓库改动才提交**：只有汇报、评论或 artifacts 网页时，不为提交新建仓内文件或空提交。有仓库代码、
  工程文档等改动时，仍按本轮指令与项目规则交付候选；正式原理留档页的适用范围见
  [notes-page.md](references/notes-page.md)。

## 来源与漂移

改写自 dashi fork 内 `skills/manage-taskboard`（上游 baseline-20260814），上游更新时对照合并。
上游命令参考的原文在 todo_hub 的 Git 历史里（提交 `b9f0e3c6`），本 skill 不留副本；命令与分区判据由 `taskctl help` 出正文，
看板改命令或语义时改的是 todo_hub，本 skill 不跟着开对齐卡。
