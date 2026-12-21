---
name: taskboard
description: SeraCC 与无影待办看板：查历史卡、判断建卡落点、读卡、认领、改状态、评论、挂关系、交付回写。用户说 todo、看板、面板、「我做过某某卡吗」，输入含卡片编号（如 TODOHUB-3）、e-taskboard、看板派发指令，或需要记录新待办时使用。
---

# taskboard — 操作中央看板

待办的事实源是卡片所属的看板。默认 `taskctl` 连本机（todo_hub 仓 `dashi-taskboard/` 里的 dashi fork）。
在 SeraCC 或无影新建卡、查历史卡前，先读[跨看板路由](references/cross-board.md)。按派发须知操作已有卡时，使用须知指定的看板。
消费 `taskctl` 的 JSON 输出（读评论默认是纯文本读物，要结构带 `--json`）。卡片编号以看板或 prompt 给出的为准，不猜、不派生、不改写前缀——编号错了会把工作记到别人的卡上。

**判成功要看 `error` 字段或退出码，不能只看输出能否解析**：用法错误、版本冲突返回的同样是合法
JSON，`JSON.parse` 成功不代表写进去了。管道里包一层解析脚本时尤其容易把失败读成成功。

## 先认这一轮：读哪份

各类轮次的规矩互不相同，只读这一轮用得上的。判据只看这一轮收到的指令原文，不猜；前六行从上
往下命中第一行即止，最后一行与之叠加：

| 这一轮的指令原文里有 | 是哪一轮 | 照什么做 |
|---|---|---|
| 【自动派发会话须知】（含「无仓库项目」「冻结 SSH 目标」两个变体） | 自动工作轮 | 照须知做，这一轮的规矩以须知原文为准；交付评论另读 [delivery-comment.md](references/delivery-comment.md) |
| 【自动预调研会话须知】 | 讨论卡预调研轮 | 照须知做，不读别的 |
| 【看板完成钩子】 | 完成收尾轮 | 照指令做；另读 [closeout.md](references/closeout.md) |
| 【看板评论回应】【看板子卡交付】【看板家族复查】【看板家族收口】【看板候选冲突重解】【看板 main 归并冲突】【看板落位测试闸修正】等系统投来的【看板…】指令 | 系统指令轮 | 以本轮投递指令为准，按它验收、ACK 或改状态 |
| 以上都没有，卡是直接交付（`deliver`） | 人手派的会话 | 读 [deliver.md](references/deliver.md) 与 [delivery-comment.md](references/delivery-comment.md) |
| 以上都没有，卡是共同讨论（`discuss`） | 人手派的会话 | 读 [discuss.md](references/discuss.md) |
| 卡属于 todo_hub 项目（与上面各行叠加） | — | 本卡要往决策记录追加拍板节时读 [notes-page.md](references/notes-page.md) |

「以上都没有」= 她在对话里交代的、看板「派遣」按钮开出的对话。看板自动起的轮次由派发器挪本卡
状态，自己挪会被收尾检查判成越权（TODOHUB-349 实撞）。同一对话里后到的系统指令只管它自己那
一轮：自动工作轮之后收到家族收口指令，[家族终稿](references/fork-cli.md#家族收口)怎么交、状态由谁
处理，都按当次指令执行。【看板自动叫醒】（额度恢复）接着按被掐断的那一轮做。

## 调用方式

`taskctl <子命令>`，已在 PATH。找不到 = 该机没跑过 `board.ps1 install`，降级用显式路径，**写正斜杠**：

```
node C:/Users/sarah/.taskboard/app/dashi-taskboard/cli/taskctl.mjs <子命令>
```

exit code 3 = 看板服务没在跑。跑一次幂等拉起再重试，**不要自己 `npm start`**——那是拿开发代码
配空数据库冒充生产：

```
powershell -NoProfile -ExecutionPolicy Bypass -File C:/Users/sarah/Projects/todo_hub/scripts/board.ps1 ensure
```

- 命令、参数与取值现查 `taskctl help` / `taskctl help <资源> [动作]`（从 taskctl 解析表生成，
  含本 fork 独有语义）；[references/cli.md](references/cli.md) 是上游原文，**两份冲突以 help 为准**，
  help 打印不了的几句见 [references/fork-cli.md](references/fork-cli.md)
- 交付纪律以本 skill 为准，cli.md 只管语法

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
- 其他环境取不到会话编号时显式传 `--thread-id <当前会话 UUID>`；连 UUID 都没有就用
  `claude-YYYYMMDDHHMM` 一次性 id，同一会话从一而终。
- 写入方标识 `--agent codex|claude|cursor|antigravity` 决定看板署名和会话入口，自动识别规则见
  `taskctl help` 的全局选项——**Cursor IDE 的聊天窗口必须显式带 `--agent cursor`**，别记成 claude。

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
- **对接 Sarah 的卡由她确认**。Agent 不直接把卡挪到 `done`。对接父卡的子卡由父卡提交
  [验收回执](references/fork-cli.md#子卡交付-ack)，由看板按推进方式处理归档或后续上线。
- **进 `todo` 的门槛是自包含的 `## 验收标准`**：只看这一节就能知道任务的对象与场景、外部结果、
  边界和逐项判定方式，不拿实现方案或「测试通过」冒充需求。建卡 agent 负责补齐，不要求 Sarah
  亲自写；各验收项一律 agent 自验，不设交给她验的项——她要看就自己开产品看。共识散在评论里的
  先归并回描述，评论留作历史。默认排队、暂存例外与缺关键答案时的处理见下面「建进哪一列」；
  assignee 是谁不决定操作权限。`backlog` 可以只是种子。
- **等她的卡必须停在她会看的列**：等确认、要她拍板才能继续，都是 `in_review`；不要把等她的卡
  留在 `backlog` 指望被看到。**干不下去用 `blocked`**（按上表判据），**不再做用 `canceled`**，
  不从 `in_progress` 跳过交付记录直接改状态。
- **拍板要回写卡片**：会话里讨论出的结论，把「拍了什么、落在哪些文件、这张卡还剩哪半没做」写回
  卡片评论或描述——只写进 decisions.md 或规则文件，从看板上看等于什么都没发生。

## 目的地与推进方式

建卡时可设目的地、推进方式和执行 agent 的初值。建完后，只有**直属父卡的绑定会话**能改
向它交付（`reportsTo=parent`）的子卡的这三项：执行 agent、与父卡相同的有效目的地、
以及父卡本身为直接交付时的推进方式。参数见 `taskctl help issue update`，改字段保留子卡的原会话。
这三项的其余修改由 Sarah 决定，包括父卡自身和对接 Sarah 的子卡。整包上线（`bundleRelease`）
也只有 Sarah 能改。超出权限的变更在评论里提议。

- **对接人**（`reportsTo`）决定谁验收。已有父卡的子卡，Sarah 和 agent 都可以单独改对接人。
  网页详情补挂已有卡时，可同时选「父卡」或「我」（Sarah），默认「父卡」。命令行的一步补挂和
  单独交接见[旧卡补挂与交接](references/fork-cli.md#旧卡补挂与交接)，子卡原执行会话照旧。

- **目的地**（`destination`）：只用 `production` 生产。生产 = 交付时系统直接把候选合并进 main、
  push、部署，有发布凭据后确认只归档。验收入口只有生产实例。收口时机跟着它走
  （见 deliver.md、closeout.md）。
  - `dev` 开发**已停用（TODOHUB-493）**：建卡、改卡、`--default-destination dev` 都会 400
    `DESTINATION_RETIRED`，常驻验收实例已停。存量开发卡照常走完。以下是不再使用的路径，开回来时
    再看：开发 = 候选由系统合入 dev 集成分支，她在常驻 dev 实例上验，点完成 = 放行、触发合并上线。
- **推进方式**（`advanceMode`）：`deliver` 直接交付（默认）/ `discuss` 共同讨论。需要她参与才能
  成形的，建卡时用 `--mode discuss` 标成共同讨论。`todo` 列的讨论卡由派发器起只调查不实施的
  预调研轮。改推进方式只改字段、不起会话，讨论卡转实施还要退回等待认领（见 discuss.md）。

## 建卡

在 SeraCC 或无影先按[跨看板路由](references/cross-board.md)选目标看板和项目。在本机可用
`context current` 确认当前项目；在目标看板用 `issue search --project <项目 id> <词>…` 或对应入口找同题旧卡（含完成卡）。
撞上未交付的同题卡在那张卡评论追加，不另建；同一看板上旧卡已交付时，新建同时 `--related` 它。
琐碎请求不上板；粒度按 todo_convention.md（一个会话
能做完为界）。独立卡是常态；一个需求大到必须拆才建家族（父卡协调需求，子卡实施），一级为限，
要三层就是拆错了，回父卡重拆。加需求保持原卡范围。

- **家族可跨项目**：在同一看板上，`issue create --parent <卡号>` 可指定另一个项目的直属父卡，
  子卡默认向该父卡交付（`--reports-to user` 可在建卡时指定向 Sarah 交付）。已有卡见
  [旧卡补挂与交接](references/fork-cli.md#旧卡补挂与交接)。跨仓拆分以当轮派发须知为准，长期说明见
  todo_hub 的 `dashi-taskboard/shared/dispatch-prompts.mjs` 与 `docs/agent/saga.md`「家族」。
- **建进哪一列**：默认 `todo`（等待认领），拿不准是否该暂存也进 `todo`；只有命中下面明确
  例外才进 `backlog`（待立项）。
  - Sarah 在卡描述、评论或对话里要求「建卡」「分两张卡」「这个单独做」「之后要做 X」，以及
    agent 在主动工作中判断出的可执行后续，都默认排队；不以「未明确授权／只是 agent 提的／
    想让她再看一眼／拿不准」为由暂存。建卡 agent 从原话与上下文补齐对象、边界、外部结果和
    可独立判定的 `## 验收标准`，不等她补描述或拖卡。
  - 实施前确需她先回答关键问题，或她要求先讨论 → 建 `todo --mode discuss`，由预调研轮先调查、
    整理事实、问题与选项；验收标准验这份预调研成果，不虚构实施答案。仅是可逆的实现选择则自行判断。
  - 有明确前置卡 → 建 `todo` 时同时 `--blocked-by <前置卡号>`，不拿 `backlog` 表达等前置。
    前置尚未卡片化时按她的原话整理成卡，再带真实关系创建后续卡；不虚构依赖或前置已完成的事实。
  - `backlog` 只用于她明说「先记一下／待立项／先别做」的暂存，以及来源本身是她未审阅的
    inbox 采集、访客建议等等待筛选通道；主动工作中发现的后续不归入这类采集内容。同段话既有
    具体请求又明确先别做时，服从暂存要求。
  - 排队不扩大高风险、破坏性操作或外部代发的授权；讨论卡只调查不实施，转实施仍由她拍板。
    不批量迁移存量卡，不改用户字段权限。等待认领卡必须显式传 `--status todo`，不依赖 CLI 省略值。
- **独立验收必须、无例外**：每张卡（家族子卡同样）的 `## 验收标准` 验的是它自己的交付物，
  不靠兄弟卡或整条链跑通才可验（「后端就绪」可以独立验，不等 UI 长出来）。写不出可独立
  判定的验收项 = 这张卡的边界切错了，回去重切，不靠「验收时一起看」兜。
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

## 正文里提到别的卡写 @ 链接

同一看板的评论与描述里提到别的卡写成 `[@<卡号>](?project=<该卡项目 id>&issue=<卡号>)`（例：
`[@CLAUDESKILLS-43](?project=claude-skills&issue=CLAUDESKILLS-43)`）；git trailer、命令参数、
文件名仍写裸卡号。另一看板的来源卡写在正文首行，注明看板和裸卡号，见[跨看板路由](references/cross-board.md)。

- 项目 id 取那张卡 `issue get` 里的 `projectId`，**不是卡号前缀改小写**（`CLAUDESKILLS` 的项目
  是 `claude-skills`）；拼错了点开落到错误的项目里。
- 链接是相对查询串，照原样写，不补 `http://…` 或 `/` 开头——本机、公网下点开才都落在同一个
  实例上（`/dev/` 验收通道已停用，TODOHUB-493；开回来时它同样适用）。
- 看板派发／回应指令里自带这句，人手起的会话只能靠本节。事实源是 todo_hub
  `dashi-taskboard/shared/card-mention.mjs` 的 `cardMentionNote`，改措辞先改模块再照抄过来。

## 正文中的 LaTeX 公式

卡片描述和评论正文里可以直接写 LaTeX 公式。行内用 `$…$` 或 `\(…\)`，块级用 `$$…$$` 或 `\[…\]`。
同一段含金额时，公式优先用反斜杠分隔符。要原样显示美元符号，可以写 `\$`。

## 回复格式

下面这段与 todo_hub `dashi-taskboard/shared/advance-modes.mjs` 的 `REPLY_FORMAT_RULE` 逐字相同，
改这里先改那边（那边有对账测试，不一致当场红）。看板派任务的 prompt 已自带它；这里给不经过看板
prompt 的会话（她在桌面自己开的对话）读。交付评论的完整模板见
[delivery-comment.md](references/delivery-comment.md)。

把球交回 Sarah 的那条评论（交付、预调研结束、家族终稿 / 上交、收尾；回她评论的直接答，不套）开头固定三行「做了啥：」「要你干啥：」「要你知道：」，预调研把「要你干啥」提到第一行；三行合计不超过 160 字。做了啥：用一句大白话直说做成了、没改或现在办不到，以及她能看见或能做什么，不罗列代码改动。要你干啥：只写动作加一个入口——纯归档（已上线）／点完成上线／去〈页面或按钮〉看〈什么〉／回答第 N 题（推荐已给）／改成直接交付并退回等待认领／手机验一下／不用做／需要你处理：〈一句〉；不指向别的卡描述或原对话，验收入口只给生产实例。要你知道：最多 3 条、每条带处置，只放没做完／没验到的（写「已建卡 @X」或「要做就说我建卡」）、和她上一条说的不一样的、顺手建的卡 @X；没有就写「没有」。三行后空一行、单独一行 `---`、再空一行，之下是记录层：只用 `##` 二级标题、不用三级标题，标题按序从「用例变化／为什么这么做／怎么验的／哪里看／其它」里选（预调研用「已查清的事实／我替你定掉的可逆项／只有你能答的问题」），没内容的节不写；同一成果入口优先只出现一次；三行头已有入口且「哪里看」没有新增信息时省略该节；确需在三行头与记录层重复引用时，同一目标链接必须使用完全相同、具体的显示名称，不用「全文」「点这里」等泛称。不复述三行、不另开遗留或风险节；加粗只用于列表项开头几个字或一句结论；超过一屏的原理或取舍进留档页只留链接。整条评论和每次进展更新都按这个要求写，包括「为什么这么做」和「怎么验的」。用自然的大白话中文，先直说成没成、能不能办到，以及对读者有什么影响。需要交代边界时，说清现在什么能用、什么办不到、什么保持原样。按读者不是职业软件工程师来写，正常使用中文标点，不把内部协议、实现细节或测试日志写成电报体。绕不开的技术词第一次出现时，用日常话说明它在干什么，别只把英文缩写换成中文名词。

## 材料交付

下面这段逐字镜像 todo_hub `dashi-taskboard/shared/advance-modes.mjs` 的
`MATERIAL_DELIVERY_RULE`，与上面的 `REPLY_FORMAT_RULE` 分开维护；改文字先改来源。
看板 prompt 已自带它，这里也覆盖她在桌面直接开的会话：

普通调研结论直接写在评论；长文写成看板数据目录 `artifacts/<项目 id>/<卡号小写且短横线换下划线>/`（完整路径取 `taskctl project list` 里该项目的 `artifactsPath`）下的 HTML，评论保留摘要和 `./artifacts/<项目 id>/<目录名>/<文件>.html` 相对链接，不为交付进 Git。本地 Markdown 路径不能代替阅读入口；项目工程文档和原理留档页仍按项目规则。

- **目录从项目映射取**：用 `taskctl context current` 或 `taskctl project list` 返回的对应项目
  `artifactsPath`，不从候选工作树的 cwd 推导；项目 id 用卡片的 `projectId`。例如卡号
  `CLAUDESKILLS-63` 的目录名是 `claudeskills_63`。自动轮以本轮实际授权和明确给出的目录为准；
  没有可用映射或写权限时，全文写进评论，不构造不可用链接。
- **只有仓库改动才提交**：仅评论或 artifacts 网页不为提交新建仓内文件或空提交。有仓库代码、
  工程文档等改动时，仍按本轮指令与项目规则交付候选；正式原理留档页的适用范围见
  [notes-page.md](references/notes-page.md)。

## 来源与漂移

改写自 dashi fork 内 `skills/manage-taskboard`（上游 baseline-20260814），上游更新时对照合并。
`references/cli.md` 保持上游原文以便 diff；fork 自己的命令与分区判据由 `taskctl help` 出正文，
看板改命令或语义时改的是 todo_hub，本 skill 不跟着开对齐卡。
