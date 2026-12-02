# taskctl：本 fork 的命令参考在 help 里

本 fork 的命令、参数、取值与分区判据以 taskctl 自己打印的为准，用到哪条现查哪条：

```
taskctl help                   全部子命令、全局选项（--agent 自动判定）、退出码
taskctl help <资源> [动作]     一条子命令的参数、取值与本 fork 独有语义，如 taskctl help issue create
taskctl help statuses          分区判据表
```

help 从 taskctl 的解析表与 todo_hub `dashi-taskboard/shared/` 的语义模块现生成，快层用例钉住
两边一致。本文件补充使用背景与服务端的结算规则。

- **与 [cli.md](cli.md) 冲突时以 help 为准。** cli.md 是 dashi 上游原文，保持不动只为对照上游
  diff，不随本 fork 更新（例：它说挂关系会改写卡的 `threadId`，本 fork 不会）。help 打印不了
  这句，因为 cli.md 是本 skill 仓里的文件，taskctl 不知道它存在。
- **读评论默认不是 JSON。** cli.md 说 taskctl 一律出 JSON，本 fork 的 `comment list` /
  `comment get` 例外：默认打印纯文本读物，不含看板调度器的记录（播报 / 成果 / 要你处理，只在首行
  之后写一行计数）；`--all` 连调度器记录一起显示；`--json` 才给结构化 JSON——服务端载荷原样，
  一律完整、不受 `--all` 影响，`body` 只是正文、`annotations` 是批注，没有 `text` 字段。用户写的
  评论 agent 改不了也删不了：服务端 403 `COMMENT_EDIT_AGENT_FORBIDDEN`，要补充就另发一条评论。
  这条 help 各自都有（`taskctl help comment list` / `comment get` / `comment update`），留在这里
  是因为它推翻的是 cli.md 那句，照 cli.md 拿 `JSON.parse` 读评论会直接失败。
- **help 与看板实际行为对不上，改的是 todo_hub**（解析表旁的 `dashi-taskboard/cli/taskctl-help.mjs`
  或语义模块），不在本 skill 补写、也不开 claude_skills 对齐卡。这是维护分工，不是命令语义，
  help 里没有位置写。
- **派发器实现细节不在 help 里**：定时写法的变体（`T` 分隔、带秒、只写日期）与 `scheduled` hold
  在派发器闸门里的顺序，事实源是 todo_hub `dashi-taskboard/shared/task-schedule.mjs` 与
  `docs/agent/dispatch.md`「卡级定时」。help 只描述 CLI 收什么，不描述派发器怎么排。

## 旧卡补挂与交接

在网页详情的「添加子议题」里选已有卡，或从子卡详情设置父议题时，可以同时选谁验收。默认「父卡」，
也可以选「我」（Sarah）。带父关系新建子卡时同样默认由父卡验收。

命令行把子卡号写在前面，同时指定父卡和对接人：

```text
taskctl issue relation add <子卡号> --type parent --issue <父卡号> --reports-to parent|user
```

`parent` 是父卡，`user` 是 Sarah。旧脚本省略 `--reports-to` 时沿用原补挂规则，首次补挂仍由 Sarah
验收。已有父关系时可用 `taskctl issue update <子卡号> --reports-to parent|user` 单独交接。补挂和
只改对接人都保留子卡原来的执行会话。参数现查 `taskctl help issue relation` 和 `taskctl help issue update`，
长期规则见 todo_hub `docs/agent/saga.md`「家族」。

## 子卡交付 ACK

ACK 是父卡会话对本次交付的验收回执。收到【看板子卡交付】后，先核对子卡验收标准、评论和验证证据，
按本次投递指令用父卡号和原样的 delivery id 提交 `dispatch family ack`。参数见
`taskctl help dispatch family`。子卡交付须选 `--decision`，复查和收口按各自的投递指令办理。
收下和退回的正文供验收执行者推进工作，由父卡 agent 自定格式，无需三行头。ACK 会在父卡活动流
留一条可展开的进度记录，直接把验收证据写进 ACK 正文即可。

- **`accept` 收下**：生产直接交付子卡须有发布凭据（卡片上记着成果生效的时间）。共同讨论子卡直接验
  材料。两者收下即归档。存量开发直接交付子卡收下后等 Sarah 确认父卡再放行。最后一张收下时仍只
  记录该子卡的验收证据。完整判据见 todo_hub `docs/agent/saga.md`「家族」。
- **`return` 退回**：在正文写明子卡可据此执行的修改，看板把理由写回子卡并退回「等待认领」。
  每张子卡最多退回三次。满三次应上交，看板也会把第四次退回转为上交。
- **`escalate` 上交 Sarah**：按 [回复格式](../SKILL.md#回复格式) 写完整三行头和记录层，写清待她
  处理的事，由看板把父卡交到「等你确认」。先沿用已有拍板。
  需要她接手的包括父卡自身的目的地、整包上线、执行 agent 或推进方式，改需求范围或
  验收标准，花钱或改额度开关，删数据或动生产实例，对外发消息，以及子卡已退回三次仍需处理。

**留给终稿的条目**可以作为子卡交付 ACK 的独立参数，用 `--for-summary-file <UTF-8 文件>` 传原文。
单行也可用 `--for-summary <文本>`，两者二选一，和必填的 ACK 正文分别传。

```text
taskctl dispatch family ack <父卡号> --delivery-id <本次投递 ID> --decision accept --body-file <验收正文文件> --for-summary-file <待汇总原文文件>
```

无法运行 taskctl 时按投递指令用最终回答兜底。首行用 `FAMILY_HANDIN: <决定>`，后面写验收正文。
如有待汇总条目，在正文后另起一行写 `FAMILY_FOR_SUMMARY:`，下一行开始写原文。

## 家族收口

手建和自动拆卡的父卡用同一套收口规则。直属子卡全部结清且父卡已进入「处理中」时，看板另投
【看板家族收口】。父卡还在「待立项」或「等待认领」时先等它开工。已在「等你确认」的父卡，家族变化
并再次结清后可以重汇总。

父卡按自己的验收标准核对整组结果，逐条核对待汇总原文，按 Sarah 的使用影响合并去重，舍弃的在记录层
简述理由。用这次收口投递的 ID 提交一条完整三行头的家族终稿。看板在终稿 ACK 成功时才把条目标为已用。

生产直接交付的父卡如果符合只做协调的条件，终稿回执成功后由看板移到「等你确认」，记下生效时间，提交号留空。
先做了自己的代码再拆卡的生产父卡，等原成果发布、队列结清后才收口，保留原发布凭据。结清、纯协调和
发布的完整判据见 todo_hub `docs/agent/saga.md`「家族」，实际执行以本轮投递指令为准。
