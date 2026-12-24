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

在网页详情的「添加子议题」里选已有卡，或从子卡详情设置父议题时，可以同时选对接人。默认「父卡」：
上线后直接完成，由父卡汇总。也可以选「我」（Sarah）：交她确认。带父关系新建子卡时同样默认「父卡」。

命令行把子卡号写在前面，同时指定父卡和对接人：

```text
taskctl issue relation add <子卡号> --type parent --issue <父卡号> --reports-to parent|user
```

`parent` 是父卡，`user` 是 Sarah。旧脚本省略 `--reports-to` 时沿用原补挂规则，首次补挂仍交 Sarah
确认。已有父关系时可用 `taskctl issue update <子卡号> --reports-to parent|user` 单独交接。补挂和
只改对接人都保留子卡原来的执行会话。参数现查 `taskctl help issue relation` 和 `taskctl help issue update`，
长期规则见 todo_hub `docs/agent/saga.md`「家族」。

## 子卡停住

子卡上线后由看板直接结成「完成」，不叫醒父卡，也没有回执要交。看板只在两种时候叫醒父卡：某张子卡
停住了、现在没人在做，或这一轮的子卡全部结了（见下一节）。Sarah 在父卡上发评论、家族成员用
`dispatch family review` 请求复查，照旧会叫醒它。

收到「子卡停住了」的投递后，先查清原因，对着章程（父卡的描述和验收标准）决定怎么让它继续，再按投递里
给的命令和 delivery id 交回执，参数见 `taskctl help dispatch family`：

- **`return` 让它重新开工**：先改好子卡，正文写改了什么、接着怎么做。活太大就重新分：这张缩到一张卡
  的量，其余另建子卡。每张子卡最多三次，第四次看板会转成上交 Sarah。
- **`escalate` 上交 Sarah**：只用于必须由她决定或提供条件的事。正文用大白话写清出了什么事、要她决定
  什么、你推荐哪种。
- **这张不用做了**：直接把子卡移到取消，不用回执。
- 回执提示通知已作废，说明子卡已经重新开工或结清，不用再处理。

成果已经完成的子卡要返工时没有回执可交：改好它的描述和验收标准，再移回「等待认领」。

## 家族收口

直属子卡全部结了、父卡在「处理中」时，看板投一次「这一轮的子卡全部结了」。

1. **先做一次整体检查**：对着章程看合起来做成没有，具体查什么以投递里写的为准。
2. **还差改动才能做成**：直接建子卡补上，用 `dispatch family ack` 说明补什么，这次不交汇报。新子卡全部
   结了会再叫醒父卡。
3. **做成了**：交一份整个家族的[汇报](../SKILL.md#交汇报)，打印预填表和提交时都带上这次投递的
   `--delivery-id`。父卡随后挪到哪一列由看板处理。

完整判据见 todo_hub `docs/agent/saga.md`「家族」，实际执行以本轮投递指令为准。
