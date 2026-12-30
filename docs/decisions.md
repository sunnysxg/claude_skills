# claude_skills 决策记录

只记「不记的话，下一个不知情的会话会把被否方案再提一遍」的决策；模板与门限见 [conventions.md](../conventions.md) §13。
只追加；推翻旧决定就追一节新的，并把旧节的「状态」行改成「已被〈日期 主题〉取代」。

## 2026-08-18 skill 与项目共用一套决策记录，不按 skill 各配设计说明

状态：现行

在「SKILL.md 是 prompt，放不下模型看不见的注释，某句为什么保留、为什么删只能落在正文之外」的场景下，面对「几个月后改 skill 的人分不清是目标变了还是坑忘了，静默删掉有理由的句子」的顾虑，选「与项目决策记录同一机制：本仓 `docs/decisions.md` 单文件、只记有被否选项的决策，触发 = 决策包拍板 / grilling 定稿，检查点 = neat-freak『知识放在哪里』表」，否「每个 skill 各一份 `references/design.md`（MADR 精简版）」「理由全部写进 SKILL.md 正文（skill-creator 派）」「改 skill 前必须 `git blame` 涉及段落（句子级规则）」「fork skill-creator / 加脚本门禁」，以达「一套机制、写入成本最低、跨项目自动继承」，接受「句子级『这句为什么在』仍只在 commit 正文里；模块级『这个 skill 为什么存在』没有专门位置，需要时以一条决策记录承载」。

否决理由：
- 每 skill 一份 design.md：把 skill 层与项目层拆成两套模板、两处路由；Sarah 08-18 明确不按 skill 拆——若 7 号卡与 skill 强绑定宁可取消。
- 理由进正文：正文变长（neat-freak / hv-analysis 已近 500 行建议上限），且理由本身会影响模型行为；COMMON 规则层刻意「不带理由」是同一取舍。
- 句子级 blame 规则：未拍（Sarah 未答），零成本，出现真事故随时可补。
- 脚本门禁 / fork skill-creator：skill-creator 是桌面端内置插件，不能持久改；目前没有一起坐实的「误删有理由句子」事故，不为尚未出现的需要立规则。

出处：CLAUDESKILLS-7；08-18 grilling（todo_hub 会话）；同日 todo_hub `docs/decisions.md`「CLAUDE.md 只留规则，决策进 docs/decisions.md」。

## 2026-08-20 neat-freak 是收尾唯一用户入口与收尾类任务挂载点

状态：已被〈2026-12-24 会话搜索直读原始记录，收尾链解散〉取代

在「收尾动作越来越多（文档对齐、看板回写、session-log、zettel-distill），而一个会话何时收尾只有用户能判断」的场景下，面对「收尾入口一多，用户要么记不全、要么漏跑」的顾虑，选「neat-freak 是收尾时用户唯一要主动运行的入口；任何『收尾时希望运行』的新任务挂进其本地收尾链的固定顺序，不自立用户入口；执行情况靠 session-log 改名在侧栏可见」，否「Stop-hook 自动收尾」「各收尾任务自立触发入口」「收尾汇报里报全板 in_review 计数」，以达「用户只记一个动作、漏收尾可被发现」，接受「收尾链变长时 neat-freak 单次耗时上升；纯问答会话不改名，在侧栏与漏收尾不可区分（合法情形，不是 bug，不要去修）」。

否决理由：
- Stop-hook 自动收尾：hook 只知道 turn 结束，不知道 session 收尾；收尾时机的判断只在用户手里。
- 收尾任务自立入口：入口数随任务数线性涨，靠用户记住多个收尾命令必漏（机制不靠自律）。
- 收尾汇报报全板 in_review 计数：看板假设用户一直在看，网站自己会说的东西 agent 不重复，agent 只说用户不知道的——「等你处理」清单只列本会话（Sarah 2026-08-20 拍）。

出处：CLAUDESKILLS-17。

## 2026-08-20 等用户的卡必须停在用户会看的状态（in_review / blocked）

状态：现行；其中「要用户输入/拍板才能继续挪 blocked」那半已被 todo_hub〈2026-09-09 讨论完的卡
进「等你确认」等拍板，blocked 判据收窄〉（`docs/decisions/202609091125-discussion-cards-wait-in-review.md`，
来源 TODOHUB-205）取代——等拍板同样进 `in_review`，`blocked` 收窄为「等下去有代价且系统自愈
手段已用尽」。「不得停在 backlog」那半仍现行。

在「agent 把活做完或推进到需要用户才能继续，卡却停在 backlog，『等你』只存在于评论散文里、按状态查不到」的场景下（实例：CLAUDESKILLS-12 的活已随 -6 做完并提交，卡仍停 backlog），面对「用户的验收队列不可查询、跨会话积压隐身」的顾虑，选「等验收挪 in_review、要用户输入/拍板才能继续挪 blocked、共同讨论进行中留 in_progress 属正常；不得把等用户的卡留在 backlog 指望被看到」，否「不立约定、靠各会话收尾汇报口头补偿」，以达「in_review + blocked 两列即用户的待办队列，一条查询可见」，接受「in_progress 里仍混有等用户回复的共同讨论卡，靠会话往来本身承载，状态列不完全等于队列」。

出处：CLAUDESKILLS-17（Sarah 2026-08-20 批复「要让我看的要么在 blocked 要么在 in_review；共同推进的在 in_progress 是正常的」）；规则落 taskboard skill「分区」一节的流转规则（原核心流程第 8 条）、neat-freak 收尾链待办步。

## 2026-08-20 worktree 指派规则：托管树 + 合并纪律，上限默认 3 进项目指令文件

状态：部分现行；自动派发工作树已由看板托管，git-workflow 已随〈2026-12-29 看板中台时代技能断舍离〉退役，人手交付保留在 `taskboard/references/deliver.md`

在「多 agent 并发处理看板卡，桌面 App 已自动为部分会话建 worktree 而无配套纪律，todo_hub 出现本地 main 与 origin/main 分叉、claude_skills 出现 8 天脏树」的场景下，面对「树和分支只生不灭、成果散落在树里回不了 main」的顾虑，选「worktree 优先用 Claude Code 托管机制，规则层只写纪律（完成 = 已合并回主分支或已开 PR；认领时把树/分支登记进卡的开发上下文；同仓并行树默认 ≤3，项目指令文件可覆盖），落 git-workflow 与 taskboard skill」，否「手工 worktree SOP」「只靠 cleanupPeriodDays 自动清扫」「规则正文进 COMMON」「上限默认 5-10」「上限配置放 `_sxg`」，以达「并发不打架、树用完即收、看板可查每卡在哪干活」，接受「Codex 侧进树机制未对齐（另卡跟踪）；上限执行点在派发侧，agent 只能自查不能强制」。

否决理由：
- 手工 SOP：重造桌面 App 已有的轮子（自动建树、退出清理、Auto-archive after PR merge、cleanupPeriodDays 清扫），且靠自律维护（机制不靠自律）。
- 只靠自动清扫：有未提交/未推送工作的树永远被清扫跳过，claude_skills 的 8 天脏树即实例。
- 规则进 COMMON：按 COMMON 收录三问细节归 skill；git-workflow 的触发条件天然覆盖 git 写操作。
- 上限 5-10：瓶颈是 Sarah 的 review 带宽不是磁盘，社区共识 2-3 起步；定 3。
- 上限放 `_sxg`：`_sxg` 定位即非现役项目事实的权威位置（COMMON 归档节）。
- 关键事实：桌面深链派遣的会话不自动落 worktree（实测 TODOHUB-31 会话 cwd = 主检出；自动建树只覆盖 App 内新会话/任务 chip 路径）——这是纪律必须写进 skill 规则层、不能全托给桌面机制的原因。

出处：CLAUDESKILLS-19（实测证据与最佳实践来源见该卡评论）；并发仓改分支流的项目级落地（todo_hub CLAUDE.md「开发直接在 main」改写）随该仓分叉调和后另行处理。

## 2026-08-20 做完卡即检查对旧卡的影响，挂 taskboard 完成步而非收尾链或定期巡板

状态：现行；其中「机械核对 blocks 关系、把解锁的 `blocked` 卡挪回 todo」那半已被〈2026-09-01
blocked 卡的自动解锁全归派发器，skill 只留 backlog 半句〉取代

在「任务完成会改变旧卡的事实基础——有卡被解锁（实例：TODOHUB-33 挂 blockedBy CLAUDESKILLS-19，后者已 done 而无人发现）、有卡被顺带解决而失去存在理由（实例：CLAUDESKILLS-12 的活随 -6 做完，卡停 backlog 无人知晓）——而看板没有任何机制发现这类僵尸状态」的场景下，面对「检查挂错位置要么漏掉主要路径、要么高频空转」的顾虑，选「挂 taskboard 核心流程『做完并自验后』：机械核对本卡 blocks 关系（全部 blocker 清才算解锁，反例 SUN2LIVE-4 两个 blocker 一清一在，不得挪）+ 全板 open 卡标题速扫；硬证据的疑似已解决卡评论证据并挪 in_review 等裁决，软怀疑只评论；永不自动 done/canceled 别人的卡」，否「挂 neat-freak 收尾链」「定期巡板 GC」「只机械查 relations」「自动 cancel 失去存在理由的卡」，以达「每次完成即结清它对看板的影响，在信息最鲜活的时刻做判断」，接受「速扫质量依赖会话注意力，外部不可核验；open 卡增长到数百张时标题速扫会退化，届时再议」。

否决理由：
- 挂 neat-freak 收尾链：一个会话可能处理多张卡，积到收尾一起查时各卡改了什么的记忆已衰减，逐卡在完成时查信息最全（Sarah 2026-08-20 拍）；且只覆盖用户主动收尾的会话，做完卡不跑收尾的会话（实例：本卡实施会话）漏检。
- 定期巡板 GC：靠日程的机制会死（机制不靠自律）；完成任务的会话是唯一知道「刚改了什么」的一方，检查成本在它手里最低。
- 只机械查 relations：实测全板 60 张 open 卡仅 3 张有 blocked_by，覆盖率 3/60；「无关联、被顺带解决」才是主要形态，必须标题速扫加判断。
- 自动 cancel：卡是用户创建的意图，误判即销毁；挪 in_review + 证据评论可逆，且正好落进用户的验收队列。

出处：CLAUDESKILLS-17（Sarah 2026-08-20 追加需求与拍板）。

## 2026-09-01 blocked 卡的自动解锁全归派发器，skill 只留 backlog 半句

状态：部分现行。检查旧卡时不手动解锁的纪律保留。依赖结清自动解锁的前提已被 TODOHUB-679 取代，业务阻塞须处理后显式移回 `todo`。

在「TODOHUB-90 起派发器每轮无条件扫描全部 blocked 卡自动解锁，TODOHUB-155 又给失败隔离的 blocked 卡加了持久标记让扫描跳过它（否则整轮从零重派、同样失败同样被拽回，TODOHUB-126 实撞烧掉 $34 / 1h45m），而这个标记是服务端内部字段、不进 API 载荷」的场景下，面对「skill 仍指示 agent 手动把解锁的 blocked 卡挪回 todo，agent 看不见隔离标记，照做就绕开刚补上的护栏、重启同一个烧钱循环」的顾虑，选「删掉 skill 里手动挪 `blocked` 的指示，只保留『blocker 已清却停在 `backlog` 的只评论不挪』，并明写 `blocked` 一律不碰及其原因；同时把这半句从纪律 7（开发卡完成收尾）挪进纪律 6（交付），两种目的地都会走到」，否「把隔离状态暴露进任务载荷、skill 改成『除失败隔离外』」「原样保留、只在 skill 里加一句提醒」，以达「同一件事只由一处执行，agent 不再并行维护一份看不全信息的人肉版本」，接受「派发器不跑的机器上没有自动解锁——但那种机器上也没有自动派发、没有失败隔离，问题不成立」。

否决理由：
- 暴露隔离状态给 agent：为一条人肉复核多加一个对外字段和一条 agent 必须记住的例外；机制侧每轮已在做同一件事，人肉版本再正确也只是冗余，而它出错的代价是成环烧钱。
- 只加提醒不删：判据本身（全部 blocker 都已 done/canceled 且停在 `blocked` → 挪 `todo`）仍然成立地指向错误动作；prompt 里同时写「照做」和「小心别照做」是最差解。
- 留在纪律 7：纪律 7 只有开发卡走（生产卡在交付前收口、点完成不再投递指令），留在那里等于生产卡永远不做这项检查，与 2026-08-20 那节「每次完成即结清它对看板的影响」相悖。

出处：CLAUDESKILLS-25（相关 TODOHUB-155；派发器实现见 todo_hub `dashi-taskboard/server/dispatcher.mjs` 的 `releaseUnblockedTasks`，每轮 `runPass` 无条件调用）。

## 2026-09-01 fork 与上游的行为分歧写进 fork-cli.md，cli.md 保持上游原文一字不改

状态：已被〈2026-12-25 taskboard skill 不再带上游的 cli.md〉取代

在「taskboard skill 的 `references/cli.md` 是 dashi 上游原文的镜像、保持不动只为对照上游 diff，而本 fork 已经改掉了它描述的部分行为（TODOHUB-114 让 `issue relation add/remove` 不再改写卡的 `threadId`），cli.md 那句 `Its singular threadId is the ... most recently created or changed the issue` 按字面读会让 agent 不敢给别人正在开发的卡挂关系」的场景下，面对「要么改 cli.md 让读者一次读对但污染上游 diff 基线，要么另写一处让基线干净但读者读不到」的顾虑，选「行为分歧与 fork 独有命令一律写 `references/fork-cli.md`，并在 SKILL.md 的路由段明写『两份冲突时以 fork-cli.md 为准』、在会触发犹豫的纪律条目（纪律 4 挂关系、纪律 6 家族复查）各补一句指针」，否「直接改 cli.md 对应行（TODOHUB-161 卡面原话）」「在 cli.md 里插带标记的 fork 注记」「只写 fork-cli.md 不动 SKILL.md」，以达「cli.md 仍能一条 diff 看清上游改了什么，同时 agent 沿 SKILL.md 的既有路由必然读到正确行为」，接受「读者要读两份文件才拿到完整语义；上游哪天自己也改了这个行为，fork-cli.md 里的对照段要手工回收」。

否决理由：
- 改 cli.md：SKILL.md「来源与漂移」一节写死了 cli.md 保持上游原文，git log 也显示它自 161b3c7 导入后一次没动过；一旦开始就地打补丁，下次上游更新时分不清哪些差异是上游的、哪些是我们自己写的，这份镜像的唯一用途就没了。
- 带标记的 fork 注记：污染程度低一些，但仍要求每次 diff 时人肉跳过我们的 hunk，而 fork-cli.md 这个分册机制（8d8f388 建立）本来就是为这件事存在的，不必再造第二套。
- 只写 fork-cli.md 不动 SKILL.md：SKILL.md 原来的路由只说 fork-cli.md 装「本 fork 独有的命令与参数」，agent 读到 cli.md 那句错的话不会想到去别处求证——分册机制要成立，路由必须先说清楚谁覆盖谁。

出处：TODOHUB-161（相关 TODOHUB-114 行为变更、TODOHUB-127 家族三触发器；`retainThread` 实现见 todo_hub `dashi-taskboard/server/database.mjs` 的 `#touchTask`）。

## 2026-09-01 决策记录两种形态并存：单文件是默认，一决策一文件按「有没有多会话并发写」升级

状态：现行

在「conventions.md §13 只描述单文件 `docs/decisions.md`，而样本项目 todo_hub 已在 TODOHUB-116 改成一决策一文件（正文在 `docs/decisions/<12 位时间戳>-<slug>.md`，通读靠不进 git 的生成视图 `docs/decisions_timeline.md`），照 §13 去看样本的会话看到的是另一套」的场景下，面对「要么把 todo_hub 的治法上提成全局默认、要么让 §13 继续只认单文件由各项目自行升级」的顾虑，选「§13 明写两种形态并存：写法完全一样，落盘方式两种；判形态看项目里已有的是哪种（有 `docs/decisions/` 目录就是拆文件，只有 `docs/decisions.md` 就是单文件，都没有就新建单文件），升级判据是这个仓有没有多会话并发写而不是决策条数」，否「上提为全局默认拆文件」「§13 保持单文件、只改样本指针」，以达「指针与样本一致，且两种项目的 agent 读同一节都能照做」，接受「§13 变长了一小节；跨项目不再有唯一形态，agent 每次要先看一眼项目现状」。

否决理由：
- 上提为全局默认拆文件：拆文件解决的是共享文件并发追加的冲突，而这条只在多会话并发写同一个仓时才咬人（目前只有 todo_hub 与 claude_skills 开了自动派发）；对单人串行的项目，通读要多一个聚合脚本和一个不进 git 的生成产物，成本没有对应收益。Sarah 2026-09-01 直接拍「不上提，让指针一致就好」。
- 只改样本指针、§13 继续只认单文件：drift 是修掉了，但下一个开并发的项目仍会踩 todo_hub 踩过的坑（TODOHUB-87/78/92/97 各实撞一次共享文件冲突，每次都让发布 saga 卡住），而那时 §13 里没有可照抄的形态描述。Sarah 同一条要求里补了「conventions 不能都支持吗」，即两种都写进去。
- 顺带的次级取舍：`docs/decisions/` 下文件名沿用 todo_hub 存量的 kebab-case（`<12 位时间戳>-<英文 slug>.md`）而不是 §1 的 snake_case，写成 §1 的第二条例外——否则要么样本再次违规、要么回改 todo_hub 四十多个文件名。

出处：CLAUDESKILLS-28（drift 由 TODOHUB-116 造成，TODOHUB-163 收口时发现；拆分理由的原文见 todo_hub `docs/decisions.md`「为什么拆成一卡一文件」一节）。

## 2026-09-15 原理留档页只对看板仓自己的卡触发

状态：现行

在「taskboard 纪律 6 规定同笔追加决策记录拍板节就做一页原理留档页，而留档页的形式是随候选同笔 commit 进 todo_hub 的 `dashi-taskboard/web/public/notes/`；别的项目的卡（候选树在 claude_skills 等仓）同样会追加自己仓的拍板节，候选里却没有这个目录」的场景下（CLAUDESKILLS-25、-28 各实撞一次，都只能在交付评论里说明跳过），面对「规则对一半的卡不可执行，每次都要 agent 临场解释为什么没做」的顾虑，选「触发条件收窄为看板仓（todo_hub）自己的卡；别的项目的卡追加拍板节不做留档页、不加『[Sarah] 看懂原理』项，也不必在交付评论里说明跳过」，否「留档页始终进看板仓、由 worker 另开一笔提交到 todo_hub」「留档页落本项目仓（如 `docs/notes/`），看板上只给文件路径」，以达「规则对每张会触发它的卡都可照做」，接受「别的项目的机制类拍板没有人话展开版，只有拍板节本身」。

否决理由：
- 另开一笔提交到 todo_hub：生产卡的发布 saga 只合并本卡候选分支，跨仓提交得由 worker 自己 commit/push，与「不自行 merge / push」纪律冲突，要专门开口子；自动派发会话还被禁止改别的仓。
- 落本项目仓只给路径：手机上打不开，而留档页的交付入口设计就是一条手机和电脑都能点的相对链接。
- 未采纳的变体：CLAUDESKILLS-28 评论提出把触发条件从「有没有追加拍板节」改成「拍的板有没有只看规则文本看不出边界的界面／流程行为」。Sarah 只拍了收窄到看板仓；换判据等于重开 todo_hub〈2026-08-27 留档页触发判据挂 decisions.md 门槛〉那节已否掉的「按改动性质裁量」，未拍不动。

出处：CLAUDESKILLS-26（Sarah 2026-09-15 评论「按 1 来做」）。

## 2026-09-16 抓文章不依赖第三方抓取服务，headless 不进公众号主路

状态：现行

在「公众号是用户约 60% 的信息输入，要把入库固定成 `article-ingest` 脚本流程，而 Hermes 旧流水线靠 Exa 代抓、声明的 headless 退路在 Lightsail 上起不来」的场景下，面对「抓取可靠性与『读什么不经别人服务器』两头都要」的顾虑，选「主路 curl + Chrome UA 取 HTML → defuddle（Obsidian Web Clipper 的提取引擎）转 Markdown；撞验证页等 60 秒重试一次，再换 sera 的家庭网络抓一次；都不行就报『抓不到 + 原因分类』」，否「Exa / Jina Reader / AnySearch 等第三方抓取服务做主路或退路」「headless 浏览器进公众号主路」「Hermes 旧的正则剥标签出纯文本」，以达「91% 的公众号链接拿到带标题层级、表格、图片的正文，且正文不经第三方」，接受「剩下的验证页和已删文章就是拿不到；知乎这类要登录或挡云 IP 的站不在主路里，另走 headless 路线」。

否决理由：
- Exa / Jina Reader / AnySearch：都是把正文经第三方服务器转一手。Jina 对公众号 8/8 撞验证页（服务本身活着，是微信把它当非浏览器请求拦下，和不带 UA 的 curl 撞同一堵墙）；Hermes 自己的记忆写着 Exa「对微信不 100% 稳」。三者都不比「换 sera 的网络再抓一次」可靠，还要把「读什么」送出去。
- headless 进公众号主路：微信验证页按「像不像浏览器 + IP 信誉」判，headless 对公众号没有增量，Hermes 的记录里反而更容易触发验证。headless 只留给 JS 渲染 / 要登录的站（Lightsail 环境已修好，见 `article-ingest/references/headless.md`）。
- 正则剥标签出纯文本：无标题层级、无图、无表格；五种生成办法对照里 defuddle 最好（TODOHUB-45 第二轮）。

出处：TODOHUB-45（69 条公众号链接实测、五种 Markdown 生成办法对照；Sarah 2026-09-16「行，那该做的做吧」）；实施 CLAUDESKILLS-40。

## 2026-09-17 taskboard SKILL.md 不教 agent 只读部分评论，命令只留在 fork-cli.md

状态：部分现行。正文不教只读部分评论的取舍保留，命令说明位置已被〈2026-09-23 taskboard skill 的命令参考与分区判据改由 taskctl help 出正文〉取代。

在「TODOHUB-374 给 taskctl 加了 `comment list --last N` 与 `comment get <评论 id>`，CLAUDESKILLS-43 随即在 SKILL.md 核心纪律 1 和 fork-cli.md 里写了『只需要最近几条时用它、接手开工前仍读全』」的场景下，面对「教它的规则正文在派发指令、CLAUDE.md、skill 各写一份，加起来未必比省下的评论 token 少，且是低信息量的噪声」的顾虑，选「SKILL.md 正文不提这两条命令；fork-cli.md 保留命令与选项说明，但不写劝用句」，否「SKILL.md 继续教、只收窄成『查别的卡用 --last、本卡读全』」「连 fork-cli.md 的命令说明一起删掉」，以达「每次触发 skill 都要读的正文不背这条规则」，接受「agent 不主动知道这两条命令，要用时从 fork-cli.md 查」。

否决理由：
- SKILL.md 继续教（哪怕收窄）：省下的评论本身是相关上下文，规则正文却每次都读；收窄还要多写「本卡读全」一句。
- 删 fork-cli.md 的命令说明：参考文档按需才读，不算噪声；命令已上线，没有说明就没人查得到。

出处：CLAUDESKILLS-44；看板仓同一判断见 todo_hub `docs/decisions/202609171520-partial-comment-read-not-in-prompts.md`（TODOHUB-374 第二轮，Sarah 2026-09-17）。

## 2026-09-17 常驻规则预算挂 neat-freak 收口检查，不进 COMMON

状态：现行

在「todo_hub 的 CLAUDE.md 一个月长到 2,622 行 / 17 万字符，根因之一是 neat-freak『知识放在哪里』表只写了 docs 装『系统如何工作』，项目没有架构文档时收口最顺手的落点就是规则文件」的场景下，面对「以后别的项目的规则文件同样无声长回去」的顾虑，选「neat-freak『知识放在哪里』写明常驻预算（一条常驻链 200 行 / 24,000 字符，口径与 todo_hub 夜测 `scripts/resident_rules_report.mjs` 相同）；收口改了规则文件就量，超了新增内容进 docs、规则只加路由，汇报给读数」，否「写进 `global/COMMON.md` 成全局规则」，以达「收口这个最常往规则文件里写东西的环节自己挡住膨胀」，接受「不经 neat-freak 直接改规则文件的会话不受检查，靠 todo_hub 夜测兜底报警」。

否决理由：
- 进 COMMON：同样的膨胀目前只在 todo_hub 发生过一次，COMMON 的新增门槛是有真实踩坑；等别的项目第二次出现再上提。

出处：TODOHUB-388（Sarah 批注）；实施 CLAUDESKILLS-45。

## 2026-09-19 taskboard skill 按轮次拆成路由 + references，自动轮规矩只认派发须知

状态：部分现行。按轮次路由和自动轮照须知做的原则保留。旧分册清单已由 CLAUDESKILLS-49、CLAUDESKILLS-112 和〈2026-12-24 taskboard 技能不再镜像看板的汇报格式〉取代。

在「`taskboard/SKILL.md` 长到 348 行、每轮都整份读，大半只对某一类轮次有用；CLAUDESKILLS-42 里 skill 写『挪 in_review』、派发须知写『不要挪』，两句同进一个会话」的场景下，面对「互不相干的轮次规矩摊在一个文件里，既占注意力又互相打架」的顾虑，选「方案 C：SKILL.md 只留每轮都用的内容和一张按 prompt 原文判定的路由表；人手交付、交付评论、讨论卡交回、完成收尾、原理留档页、自动轮补充各进一份 reference（一层深）；自动工作轮与预调研轮的规矩以须知原文为唯一源，skill 只写『照须知做』，须知缺的只在 reference 留一份并建卡提议补进须知」，否「最小修：只删和须知重复的段落、不拆文件」「只按轮次拆、skill 仍复述须知里的规矩」「原理留档页迁进 todo_hub 的 `docs/agent/`」，以达「每轮只读自己用得上的规矩，一条规矩只住一处」，接受「人手派会话若没按路由表去读 reference 会漏掉交付评论模板；须知补全前，自动轮仍要读一份 reference」。

否决理由：
- 最小修：打架消了，但人手交付、ACK、留档页仍每轮都进上下文。
- 拆但仍复述须知：复述就是下一次打架的来源（CLAUDESKILLS-42），路由判断也该交给已经确知轮次的派发器。
- 留档页迁进 todo_hub：规矩对 todo_hub 的人手会话同样要用，而人手会话不读 `docs/agent/` 的保证不比读 skill reference 强；本卡也不跨仓改。

出处：TODOHUB-424 预调研与 Sarah 批注（2026-09-19，description 取「调和版」、拆法取方案 C）；实施 CLAUDESKILLS-48。

## 2026-09-23 taskboard skill 的命令参考与分区判据改由 taskctl help 出正文

状态：部分现行。仅「不删 cli.md」已被〈2026-12-25 taskboard skill 不再带上游的 cli.md〉取代。

在「`references/fork-cli.md` 手抄本 fork 的命令与参数、SKILL.md 手抄分区判据表，看板每改一次命令或语义就要 Sarah 审一张 skill 对齐卡（claude_skills 55 张卡里 22 张是这类），落后时 agent 照旧文本犯错（CLAUDESKILLS-42、-51）；TODOHUB-492 已让 `taskctl help` / `help <资源> [动作]` / `help statuses` 从解析表和状态语义模块现生成、快层钉住」的场景下，面对「同一份语义在两个仓各写一遍、没有机制在 skill 漂移时报红」的顾虑，选「fork-cli.md 缩成指向 help 的一页，只留 help 打印不了的三句（cli.md 冲突以 help 为准、help 不对改 todo_hub、派发器实现细节的事实源）；SKILL.md 分区表换成 `taskctl help statuses` 加一段『球在谁手上』的 agent 视角读法；其余指向 fork-cli.md 的指针改指对应的 help 子命令」，否「删掉 fork-cli.md 整份文件」「连 `references/cli.md`（上游原文）一起删」「SKILL.md 保留分区表、只加测试或脚本比对」，以达「看板改命令或语义时只改 todo_hub 一处，skill 不再开对齐卡」，接受「agent 要多跑一条 help 才看得到判据和参数；离线（看板服务没跑）时 help 仍能跑，但 taskctl 本身不在 PATH 的机器上要走 SKILL.md 给的显式路径」。

否决理由：
- 删掉 fork-cli.md：cli.md 仍在，help 与 cli.md 冲突时谁为准这句 help 自己写不了（它不知道 skill 里有 cli.md），得有个地方放；原来指向 fork-cli.md 的路由也要有落点。
- 删 cli.md：它存在的唯一用途是对照上游 diff（见〈2026-09-01 fork 与上游的行为分歧写进 fork-cli.md〉），这个用途没变；help 覆盖了语法，不覆盖「上游改了什么」。
- 保留分区表加比对：比对要跨仓读 todo_hub 的模块，claude_skills 没有测试入口能挂；help 已经是同一份模块的现成打印，再抄一份只是多一个会漂的副本。

〈2026-09-17 taskboard SKILL.md 不教 agent 只读部分评论〉的核心取舍不变（SKILL.md 正文仍不提 `--last` / `comment get`），只是命令说明的位置从 fork-cli.md 换成 `taskctl help comment list` / `comment get`。

出处：2026-09-23 外部审计第 8 条（Sarah 认可「skill 只留路由与入口，规则正文由看板服务端出或测试钉住」）；前置 TODOHUB-492，实施 CLAUDESKILLS-55。

## 2026-10-12 普通调研材料用评论或 artifacts 网页，仓库提交只承载仓库改动

状态：交付规则现行，材料落点已被「2026-12-21 看板材料移出业务仓库」取代

在「普通调研报告被写进仓库，评论中的本地 Markdown 路径不能直接阅读，而看板已有无需 Git 发布的 artifacts 网页入口」的场景下，面对「为交付制造提交、临时工作树里的网页无法被固定工作区路由读到」的顾虑，选「短结论进评论，长文进项目映射的固定工作区并给相对链接；只有仓库改动才交付候选」，否「普通报告一律进 Git 或正式原理留档页」「改成写死公网链接」「每轮增加联网核验与迁移维护清单」，以达「从看板点开即可读，手动会话与派发会话口径一致」，接受「没有可用映射或写权限时，全文回退到评论」。

否决理由：
- 普通报告进 Git：已有 artifacts 静态网页入口，无须为阅读材料制造仓库改动或空提交；工程文档、决策记录和正式原理留档页仍按各自制度维护。
- 写死公网链接：现有相对链接随看板入口解析，从公网打开或复制链接地址即使用公网域名，无须改链接机制。
- 每轮联网核验与迁移维护清单：机制已可用，Sarah 明确不要求逐次检查，也不将低频维护说明塞进每轮上下文。

出处：TODOHUB-611 的 Sarah 批注及后续实施卡描述；权威文字为 todo_hub `dashi-taskboard/shared/advance-modes.mjs` 的 `MATERIAL_DELIVERY_RULE`，本仓由 CLAUDESKILLS-63 同步。三行回复格式独立镜像，不因材料规则变化改写。

## 2026-10-21 文章入库按内容分支，小红书先存文字

状态：内容分支现行；「图片只留缓存」已被下节「图片本地保留、正常文字路径由脚本串联」取代

在「小红书正文在图片里，普通网页提取会报无文字，而原站移动页能返回有序图片」的场景下，面对「兼容新来源不应带来过多维护成本」的顾虑，选「统一 article-ingest 入口，网页文字直接成稿、图片正文由 agent 逐页读图转写后复用草稿与受限写库；先只长期存文字」，否「本轮扩展永久图片附件写入」「为读图引入 OCR 服务、全面浏览器化或额外图片审查流程」，以达「用户分享链接即可按内容完成标准文字入库或得到具体缺页/访问失败说明」，接受「视觉转写仍需逐页复核，缓存和原帖失效后无法回看图片」。

否决理由：
- 永久存图会扩大 gate 接口、附件同步与备份的维护范围，Sarah 明确先做文字。
- 已有 27/17 页样本证明原站取源与 agent 读图可行，尚无必要引入 OCR 服务或重建浏览器主路。
- 检查只针对内容完整性与可辨认性，不额外维护一套图片审查机制。

出处：CLAUDESKILLS-65，Sarah 2026-10-21 评论「先做文字，按内容分支做……不要过度防御性增加我们自己的维护成本」。

## 2026-10-22 图片本地保留、正常文字路径由脚本串联

状态：本地留存现行；「图片下载后交 agent 接续」已被下节「小红书正常路径同样由脚本完成」取代

在「Sarah 接受文字归档由阅读时发现错误，但希望图片暂留 SeraCC / sera 本地，正常入库只调用脚本」的
场景下，选「调用机器的 `~/article_archive/` 按篇保留来源清单、图片、转写和草稿；`ingest` 串联
文字取源、查重、清理、校验和写库，异常交 agent；图片正文下载后交给模型读图」，否「本轮扩展
`_raw` 的 iCloud 附件接口」「每篇文字仍由 agent 扫草稿、串命令」「为无人读图新增模型接口或 OCR
服务」，以达「普通文字文章一次调用、原帖失效仍可本地回看样本图片」，接受「本地没有跨机同步或
备份保证；提取完整性没有逐篇人工检查保证；图片文字转写仍需模型，不属于脚本失败」。

否决理由：
- 图片留本地即可满足本轮需要；扩展受限写库入口、附件同步与备份带来额外维护范围。
- 固定取源和清理已有脚本，正常路径无需逐篇委托 agent 决策；残渣或漏提取不一定触发失败，
  由阅读反馈推动修正规则，不伪称成功退出就等于内容正确。
- 脚本调用识字或视觉模型在技术上可行，但需要模型接口、凭据和调用成本；本轮先复用客户端读图，
  不将「异常才交 agent」冒称为图片路径已经达到的状态。

出处：CLAUDESKILLS-65，Sarah 2026-10-22 评论关于本地留图、Markdown 已够用及脚本优先的意见；
一次调用编排为本轮可逆实现选择。

## 2026-10-22 小红书正常路径同样由脚本完成

状态：已被「2026-10-22 图片正文固定本地识字，不逐页启动通用 agent」取代

在「上一轮只串联微信，小红书仍在下载后等 agent 手工转写，Sarah 明确指出这不符合标准入库流程」的
场景下，面对「图片需要模型，但正常步骤不应依赖 agent 临场串联」的顾虑，选「统一 ingest 默认调用
本机已登录的 Codex CLI 逐页转写、合稿、写库；中断用 resume 保留已完成页和已有草稿」，否「把图片
转写继续当作正常的人工接续」「另建 OCR 服务或新增 API 凭据」，以达「用户发链接，正常文字与图片
正文都由一次脚本调用完成，异常才交 agent」，接受「图片路径依赖客户端登录、模型与额度，逐页调用
有时间与额度成本；自动自检不能保证零错字，阅读反馈仍是内容质量的修正入口」。

否决理由：
- 图片依赖模型不等于不能由脚本调用；前一轮以此停在下载后，没有满足 Sarah 的流程目标。
- 本机已有可读图的客户端和登录，无须为了同一能力再维护常驻识字服务或另一套 API 密钥。
- 不要求每篇再人工逐字审查；有明确不可辨认或调用失败才停在具体页，保留产物供修复。

出处：CLAUDESKILLS-65，Sarah 2026-10-22T05:15Z 评论「我主要是想要个标准的入库流程」。客户端
适配与断点续做为本轮可逆实现选择；沿用本地留图与只新建不覆盖的写库边界。

## 2026-10-22 图片正文固定本地识字，不逐页启动通用 agent

状态：固定本地识字现行；「最终入库零聊天调用、识字后直接合稿」已被「2026-10-22 图片归档以可读原文为准，写库前分批对照原图」取代

在「逐页 Codex 只是把 agent 调度藏进脚本，仍依赖推理、登录与额度」的场景下，选「统一 ingest 保留原取源与只新建写库，图片用固定本地 RapidOCR 专用中英文模型识字，失败按页修复」，否「逐页启动 Codex/Claude」「换聊天 API 冒充不用 AI」「为识字搭常驻服务」，以达「正常图片流程无通用大语言模型调用、无聊天账户依赖」，接受「首次安装 CPU 依赖；OCR 是 AI 专用模型，普通错字仍靠阅读反馈，不能可靠重建公式排版与图表关系」。

否决理由：
- Sarah 明确否定逐页 agent；自动串命令不等于固定能力沉淀。此前两节对 OCR 的否决不再适用，保留图片与写库边界。
- 采用带中英文模型的 RapidOCR 与 CPU ONNX Runtime，固定版本放隔离环境，无需中文 Windows 语言包或完整 Paddle 训练框架；首次下载依赖后识字离线运行。普通文字路径仍只需 Python 标准库与既有 defuddle。
- 空结果、严重低置信度或识到复杂公式标记时留图报页，不自动调聊天模型；置信度无法证明零错字，也不能保证自动发现所有图表缺失。

出处：CLAUDESKILLS-66 描述，Sarah 2026-10-22T06:26Z 对 CLAUDESKILLS-65 的打回；工具与阈值为本卡授权内的可逆实现选择。

## 2026-10-22 图片归档以可读原文为准，写库前分批对照原图

状态：现行

在「固定 OCR 能识字但不能证明段落、图表关系与公式完整，Sarah 明确质量优先、可以多消耗 token」
的场景下，选「固定 OCR 留初稿，按连续页分批对照原图、补救复杂内容并整理忠实 Markdown，通过
质量检查才写库」，否「只在低分时回退模型」「原始 OCR 直接合稿、靠她阅读发现全部错误」「恢复每页
启动一个通用 agent」，以达「一次调用完成可读档案，页级证据与中断续做可控」，接受「普通图片页也有
分批模型复核，最终入库不再零模型/零登录依赖；自动比对仍可能漏错，不能承诺零误差」。

否决理由：
- OCR 高置信度只描述识字，不说明图表边、顺序和段落已表达；仅异常页回退无法满足新增的留档质量要求。
- 减少 token 是手段，不能用降低可读性或把发现错误全部交给 Sarah 来换；正常流程由脚本组织，模型
  只返回对照结果与忠实正文，REF 仍为索引骨架。
- 每页独立启动会丢跨页上下文并增加启动开销；固定批次、前页上下文与成功页缓存即可，不增加多层审查/重试路由。
- 原文已经写入的草稿不能静默重生。新稿质量记录绑定原图与正文，补 REF 沿原字节；旧无记录草稿
  保留并拒绝自动写入，修订另开工作目录，不替用户覆盖旧档案。

出处：CLAUDESKILLS-66，Sarah 2026-10-22T08:08Z 的复杂图表自动补救要求及 08:10Z 的「最终目标
是可读的 md、留档质量优先」评论。六页批次与既有 Codex 登录为本轮授权内的可逆实现选择；微信原文字路径不扩范围。

## 2026-09-23 项目规则统一正文，保留 Claude 导入入口

状态：现行

在「同一项目交替使用 Claude、Codex、Cursor，两个规则正文已出现漂移」的场景下，面对
「Claude 后续又向自己的文件追加项目偏好」的顾虑，选「正文一律放 AGENTS.md，同目录
CLAUDE.md 只保留相对导入与可见守卫两行」，否「双份维护」「AGENTS.md 反向指回 CLAUDE.md」
和「现在删光 CLAUDE.md」，以达「换客户端仍读同一份约束」，接受「每个规则层级多一份两行入口，
仍需检查实际加载；用户级全局适配链保持各客户端原生形式」。

否决理由：
- 双写已经出现项目 push 规则漂移；Sarah 未要求按客户端保留不同约束，导入后继续追加正文会重建同一问题。
- 反向自然语言指针依赖 agent 再读取正文；显式导入能在 Claude 启动时展开，Codex 直接读取正文。
- 原生支持不等于各版本和模式完全一致；保留导入兼容已有使用方式，官方也明确它不会造成同一文件重复加载。
- 不把加载器的默认回退行为写成所有模式的硬限制；版本事实放平台 reference，项目约定保持稳定。

出处：CLAUDESKILLS-46，Sarah 2026-09-23 评论关于优先做两个样板、CLAUDE 只留指针和客户端不漂移
的意见，以及本卡转为直接交付后的验收标准。2026-10-23 实施时据当前官方文档校正加载模式前提；
跨仓迁移遵循当轮派发须知交给目标项目关联卡，不扩成全工作区迁移。

## 2026-11-25 Antigravity 接入采用 `managed_include` 单行内联与 `skills.json` 清单发现

状态：部分现行；其中「`~/.gemini/AGENTS.md` 用 `managed_include` 单行内联全局规则」已被〈2026-12-18 Antigravity 全局规则迁至 config/rules 按节分片，与机器私有 AGENTS.md 物理分家〉取代；「skills 由 `Sync`/`Doctor` 维护 `~/.gemini/config/skills.json` 中指向本仓的 `include_only` 条目」仍现行。

在「把 Antigravity 纳入 `claude_skills` 统一同步器，同时避免像 Codex 那样因拷贝正文而漂移、且兼容 Windows 实测约束」的场景下，面对「直接复用 `managed_block` 拷贝全文与逐 skill junction」的默认惯性，选「① `~/.gemini/AGENTS.md` 用 `managed_include` 标记块写入单行 `@[Global Common Rules](~/.claude/skills/global/COMMON.md)`，由 `Sync`/`Doctor` 管入口、由客户端运行时实时内联；② skills 由 `Sync`/`Doctor` 维护 `~/.gemini/config/skills.json` 中指向本仓的 `include_only` 条目（先挂除 `session-log` 外的 16 个 skill）」，否「`managed_block` 拷贝 11 KB 全文」「不进同步器、每台机器手工建 `~/.gemini/AGENTS.md`」「沿用逐 skill Windows junction 挂到 `~/.gemini/config/skills/`」，以达「新机器一次 `Sync`/`Doctor` 配齐、日常改 `COMMON.md` 永不漂移、Windows/Linux 零复制零权限依赖」，接受「同步器多维护 `managed_include` 与 `antigravity_skills_json` 两种轻量模式；`skills.json` 在各机写入解析后的绝对路径；Linux 侧对称实现待 Linux host 实机复验」。

否决理由：
- 逐 skill Windows junction：2026-11-25 在 Windows `agy 1.5.16` 实机探测证实，Antigravity 扫描 `~/.gemini/config/skills/` 和 `skills.json` 指向的 `~/.agents/skills/` 时均跳过 Windows 目录联接（junction），只加载真实目录；而 `~/.gemini/config/skills.json` 指向真实仓库目录并配 `include_only` 实测可直接加载，且可保留同文件内其他自定义条目。
- `managed_block` 拷贝全文：Codex 沿用拷贝是因为 Codex 至今不支持 `@import`；Antigravity 原生支持 `@[label](path)` 实时内联（实机验证 `~/` 在 Windows `agy 1.5.16` 正常展开），再拷贝全文会引入「改完 COMMON 忘跑同步就漂移」的人工自律依赖。
- 手工建入口不进同步器：虽然新机器不多，但失去 `Sync` 自动建入口和 `Doctor` 校验兜底；用 3 行标记块放单行内联指针即可兼得「自动建/检」与「实时不漂移」。
- 暂不挂 `session-log`：当前转写解析器仅支持 Cursor / Claude Code / Codex，避免误触发报错；待补 Antigravity transcript adapter 后再加入 targets。

出处：2026-11-25 Antigravity CLI 会话，Sarah 拍板统一接入方案、优先靠机制避免规则漂移并保留块外本机 `cpu005` 事实。

## 2026-11-26 按 Sarah 的具体任务请求授权建卡，由 agent 补齐验收

状态：已被〈2026-11-26 默认等待认领，待立项须命中例外〉取代

在「Sarah 已要求拆卡、单独做或后续做具体事情，却仍被要求手动从待立项拖卡」的场景下，面对
「任务请求未含字面『建卡』、实施细节或验收标准还不完整」的顾虑，选「按原话识别授权，agent
补齐自包含验收后直接建 todo；确需关键答案时先建讨论卡，真实前置通过 blocked-by 表达」，否
「只认字面建卡」「验收不清就 backlog 等 Sarah 补齐」「所有 agent 自发建卡一律获授权」，以达
「她提出任务后无需重复拖卡，agent 仍对边界与可独立验收负责」，接受「建卡 agent 要判断请求与
暂存意图、承担整理验收的工作；讨论卡结束后转实施仍遵守现行权限」。

否决理由：
- 字面口令与要求她亲自补验收，把建卡的整理责任转回用户，PROJ-36 拆出的两张卡已实撞。
- 暂存与前置等待不同：明确先记一下或未审阅的采集、访客及自发建议仍进 backlog；已授权任务
  等前置则进 todo 并在创建时挂关系，不虚构依赖与完成事实。
- 新卡能否开工不决定家族子卡的对接权限，也不决定讨论结束后的暂存规则；TODOHUB-766 与
  TODOHUB-726 各自继续决定，不借本卡扩大权限或迁移存量卡。

出处：CLAUDESKILLS-68 描述与授权；PROJ-36 原描述及 Sarah 2026-11-26T02:40Z 评论；
TODOHUB-776 负责看板侧状态说明与帮助，本仓只维护 taskboard 技能及直接相关引用。

## 2026-11-26 默认等待认领，待立项须命中例外

状态：现行

在「Sarah 希望任务经筛选后自动推进，主动工作中的后续仍因未明确授权被暂存」的场景下，面对
「是否该暂存、实施答案或验收尚未确定」的顾虑，选「默认 todo、拿不准也 todo；关键答案缺失
先 todo + discuss 交预调研，真实前置创建时挂 blocked-by；backlog 只收明确暂存和未审阅采集
通道」，否「满足授权条件才 todo」「agent 自发建议一律 backlog」「拿不准就等她拖卡」，以达
「她无需重复授权排队，agent 对边界、外部结果与自包含验收负责」，接受「更多后续会自动进入
调查或执行队列；讨论转实施、高风险、破坏性操作和外部代发仍守原权限边界」。

否决理由：
- 主动工作中发现的可执行后续与未审阅 inbox、访客建议属于不同来源，不能把前者全部归为采集
  建议来恢复旧默认；没有命中暂存例外就排队。
- 实施答案未知不等于不能开工调查；预调研验收事实、问题与选项，不虚构高风险事项的答案。
- 默认分流只用于新卡，不批量迁移存量卡，也不改变用户字段权限或将讨论排队当作实施授权。

出处：CLAUDESKILLS-69 描述与授权；Sarah 在 PROJ-36 的 2026-11-26T02:50Z 补充，已回写
TODOHUB-776；取代 CLAUDESKILLS-68 的保守默认，看板状态说明仍由 TODOHUB-776 维护。

## 2026-11-26 Antigravity 会话归档按会话 UUID 定位

状态：已被〈2026-12-24 会话搜索直读原始记录，收尾链解散〉取代

在「Antigravity 会话归档缺少可靠的开始与活跃时间」的场景下，选「由明确的会话 UUID 或路径
取得 transcript，用首末实质用户输入定时间并复用 UUID 归档。记录不可用时报错」，否「按
brain 目录修改时间选最近会话」「用执行归档的时间补缺」，以达「重复归档仍归同一会话且
保留原始活动时间」，接受「缺记录时需要先定位原始 transcript」。适配器补齐后，
`session-log` 纳入现有 Antigravity 技能清单。

出处：CLAUDESKILLS-71 验收标准；Windows `agy 1.5.17` transcript 实测。

## 2026-12-17 全局 COMMON.md 重写为合伙人宪章 Ethos 并以主库 2201-4 为母本

状态：部分现行；其中「沿用 `global/COMMON.md` 命名与手工剥离全部双链」已被〈2026-12-18 全局宪章更名为 global/ETHOS.md 并用确定性编译脚本保留 [[编号]] 索引〉取代；「单文件承载自包含 Ethos 正文加末尾跨端机械约定、以 Obsidian 主库 `1-Zettelkasten/2201-4 Ethos.md` 为人类编辑母本」仍现行。

在「结合 gstack 工作哲学与过去数月看板实战经验重写跨客户端常驻规则，同时一次收口常驻规则瘦身与 AI 执行成本函数改写」的场景下，面对「既要让所有本地与远端会话启动即对齐合伙人价值函数、不破坏四端既有同步链路，又要方便人类在 Obsidian 主库持续打磨且压住常驻行数预算」的顾虑，选「仍用单文件 `global/COMMON.md` 承载剥离双链后的自包含 `Ethos` 正文加末尾极简跨端机械约定，并以 Obsidian 主库 `1-Zettelkasten/2201-4 Ethos.md` 为人类编辑母本」，否「拆成 `ETHOS.md` + `COMMON.md` 双文件并改造四端同步器」「做成只挂双链指针的目录式 hub 卡」「保留旧版装机说明框定、决策包仪式、Claude 专属回退长文与强制先读 `git-workflow` 条款」，以达「四端加载链路与只读快照部署零改动平滑切换、每个新会话零跳转读懂完整价值函数与边界、总行数压在常驻预算内」，接受「主库母本与仓内投影形成显式双点同步（母本保留双链而不放跨端机械约定，修订后同步剥离双链更新 `global/COMMON.md`）」。

否决理由：
- `ETHOS.md` + `COMMON.md` 双文件拆分：`global/CLAUDE.md`、`skills.manifest.json` 的 `managed_rules`、四端规则投影以及远端经 SSH 直读 `global/COMMON.md` 的链路均已围绕单文件稳定运行；剩余机械约定压缩后仅十余行，为十余行拆双文件并改同步器纯属徒增活动部件（违反 `Less is More`）。
- 纯链接目录式 hub 卡：常驻宪章的读者包括零上下文起动的跨项目 agent 会话，不能假设或要求每个会话开局先跨机调工具去翻主库子卡；核心价值函数与原则必须就地自包含（`Self-Contain`）。
- 保留旧版装机框定、决策包、Claude 专属回退长文与强制读 `git-workflow` 条款：旧版按「新机器装机手册」框定冲淡了合伙人定位；固定格式的「决策包」在实践中低效且已被「摊开每个选项获得了什么、放弃了什么」取代；Claude 项目级 `CLAUDE.md` 回退细节已下沉至 `neat-freak/references/agent-paths.md`，Git 写操作已由 `git-workflow` 的 skill description 按需触发，留在常驻层只会挤占每轮上下文预算。

出处：CLAUDESKILLS-84（评论 18、19 Sarah 拍板第六稿首发上线版，实施子卡 CLAUDESKILLS-89 与 OBSIDIANPLAY-271）；合炉收口 CLAUDESKILLS-82（常驻规则瘦身清理）与 OBSIDIANPLAY-242（AI 执行成本塌缩与工期预期改写）。

## 2026-12-18 全局宪章更名为 global/ETHOS.md 并用确定性编译脚本保留 [[编号]] 索引

状态：现行

在「Ethos 迭代至第八稿并实测 Antigravity 单文件内联 24,000 字节硬上限会截断末尾两行、手工从 Obsidian 主库复制剥离双链易漂移且丢失出处线索」的场景下，面对「是否继续沿用历史文件名 `global/COMMON.md` 与人工同步，以及如何把主库双链浓缩进 24,000 字节内且做到四端无残留平滑切换」的顾虑，选「按 `All in` 将唯一仓内文件更名为 `global/ETHOS.md`（同步器通过 `legacy_names`/`legacy_paths` 原地升级 `global-common` 区块并安全清理旧受管 `claude-skills-common.mdc`），新增确定性脚本 `scripts/compile_ethos.py` 从主库母本提取正文、将行内代码外双链浓缩为极短 `[[编号]]` 索引、拼接去厂商点名的 5 条机械约定并硬拦 `< 24,000` UTF-8 字节门禁，同时把 `CLAUDE.md` 两行指针模板下沉至 `neat-freak/references/agent-paths.md`」，否「继续保留 `global/COMMON.md` 名字凑合」「手写 `[库:...]` 自定义前缀或彻底删光出处编号」「双文件名并存长期兼容」「仅靠文字提醒人工控制字数与剥离双链」，以达「文件名自解释、主库到仓内一条命令确定性编译与 `--check` 验真、Antigravity 展开后 23,171 字节四端零截断、旧机器一次 `Sync` 无残留平滑升级」，接受「依赖本仓路径的极少数外部脚本需跟进改读 `global/ETHOS.md`（Aster 远端 Claude 已在 TODOHUB-1086 预先兼容）」。

否决理由：
- 继续保留 `global/COMMON.md`：用户只有 Sarah 一人，按 Ethos `All in` 原则不需要为旧命名背负长期心智包袱；一次性改名加同步器 `legacy_names`/`legacy_paths` 原地升级只需一轮工程即可零残留切完。
- 彻底删光双链或加 `[库:...]` 前缀：完全删光会切断「等我说要结合库里想法聊时再去查」的出处锚点；加 `[库:...]` 前缀徒增字节且与 Obsidian/用户日常习惯的 `[[编号]]` 写法割裂。
- 长期保留 `COMMON.md` + `ETHOS.md` 双文件兼容：双文件会制造第二份真相与加载歧义，违反 `All in` 与 `Less is More`。
- 人工复制控制 24,000 字节：纯靠自律终会再次超限被静默截断（第六稿已实撞 `<truncated 640 bytes>`），挂进 `compile_ethos.py` 确定性脚本与 `--check` 门禁才能永久兜住。

出处：CLAUDESKILLS-84（第八稿拍板）、CLAUDESKILLS-91（实施与全链路升级）；前置远端兼容 TODOHUB-1086。

## 2026-12-18 Antigravity 全局规则迁至 config/rules 按节分片，与机器私有 AGENTS.md 物理分家

状态：现行

在「无影 `wuying` 的 `~/.gemini/AGENTS.md` 在受管块外存有 3,025 字节 `cpu005` 本机事实，与 `global/ETHOS.md`（23,849 CRLF 字节）同处一文件展开达近 27 KB 触发 Antigravity 单文件 24,000 字节硬截断，且本机 SeraCC 单文件余量也仅剩 65 字节（再写二十多个汉字即撞门禁）」的场景下，面对「既要彻底消除多机单文件截断与 65 字节悬崖、零丢失保留无影 `cpu005` 本机规则，又不拆碎仓内唯一事实源 `global/ETHOS.md`」的顾虑，选「利用 Antigravity App/CLI/IDE 三端共通的 `~/.gemini/config/rules/*.md` 模块规则槽位（`antigravity_rules_dir` 模式）：同步器按二级标题 `## ` 边界确定性将 `global/ETHOS.md` 切分为 `claude-skills-ethos-01.md`、`02.md`…（带 `trigger: always_on`、默认单分片打包上限 18,000 字节，共享 20,000 token 总规则预算），并通过 `legacy_block_paths` 从 `~/.gemini/AGENTS.md` 自动剥离历史受管块（保留 `cpu005` 等本机内容，纯受管空壳则删除），`compile_ethos.py` 门禁同步改为校验分片后每片 `< 24,000` 字节与总体积 `< 48,000` 字节」，否「仅把单行 `@[Global Ethos](...)` 挪到 `config/rules/claude-skills-ethos.md` 单文件」「在仓内 `global/` 提交多份切分后的规则文件供 `@[label](path)` 引用」「让公共 Ethos 继续占住 `~/.gemini/AGENTS.md` 而把无影 `cpu005` 本机事实迁走」，以达「公共 Ethos 与各机 `~/.gemini/AGENTS.md` 彻底物理分家、每片单文件余量从 65 字节扩至 7.8 KB–16.2 KB 且未来扩写自动增减分片、仓内仍只维护唯一一份 `global/ETHOS.md`」，接受「非快照独立 Git 检出（如无影）在 `git pull` 更新 `ETHOS.md` 后需与 Cursor/Codex 一样运行一次 `sync_skills` 刷新分片（由 `Doctor` 门禁巡检；本机 SeraCC 由 `deploy_skills.ps1` 自动执行 `Sync -Scope All` 零人工介入）」。

否决理由：
- 仅挪到 `config/rules/claude-skills-ethos.md` 单文件 `@[label](path)`：虽然解了无影 `cpu005` 的 3 KB 叠加，但 Antigravity 的 `@[label](path)` 只能整文件内联，单文件仍卡在 `23,849 / 24,000` 字节，主库母本多写两句仍会撞墙，违背 `Insanely Great` 靠结构消解整类问题的要求。
- 在仓内 `global/` 提交多份切分副本：为了迁就单一客户端的 24 KB 单文件限制而在 Git 仓内双写或拆碎 `global/ETHOS.md`，既破坏 Claude/Cursor/Codex/Aster 共用的单一事实源，又制造仓内重复文本（违反 `Less is More` 与 2026-12-17 决策）。
- 把无影 `cpu005` 迁出 `~/.gemini/AGENTS.md`：反客为主——`~/.gemini/AGENTS.md`（`user_global`）本来就是每台机器手写本机私有指令的最自然位置，受管工具理应像 Cursor 的 `claude-skills-ethos.mdc` 一样退居专用受管文件，不侵占用户的 `AGENTS.md`。

出处：CLAUDESKILLS-95（`agy 1.5.32` 实机验证 `~/.gemini/config/rules/*.md` 跨目录发现、YAML frontmatter 剥离计字节与多文件按字典序全文内联零截断）。

## 2026-12-21 看板材料移出业务仓库

状态：现行

卡片报告、网页对比和讨论草稿统一用看板项目的 `artifactsPath`，评论沿用相对链接。待办和项目问答用看板卡片及评论，正式工程图的源文件与成图进入项目 `docs/diagrams/`。否掉在代码仓库保留本地问答日志、inbox 和草稿的做法，避免看板与项目检出各自留一份记录。需要读写看板材料时依赖项目映射和看板服务，会话归档和交接仍用用户目录下各自的归档路径。

出处：TODOHUB-1317、CLAUDESKILLS-106。

## 2026-12-24 会话搜索直读原始记录，收尾链解散

状态：现行

在「Sarah 几次说『看下我和 Antigravity 聊过这个事情』，agent 都找不到，因为 session-search 只搜手写摘要，而摘要只覆盖约 13% 的对话」的场景下，面对「靠每场对话收尾时记得归档，直接聊的那些永远没人归」的顾虑，选「`session-search` 用一个薄脚本直接搜四家客户端的原始记录，删掉 `session-log`；`neat-freak` 和 `zettel-distill` 改成点名才跑；`leader`、`handoff`、`pickup`、`playground` 因近一个月各只用 2～5 次一并删除」，否「补齐归档覆盖率」「用 cass 或 agsearch」「自建索引」，以达「任何一场对话不用事先做什么就能找回」，接受「每次搜索要现扫约 6.5 GB、等 10 秒左右；客户端清掉的原始记录就找不回了，只能碰旧摘要」。

否决理由：
- 补齐归档覆盖率：归档只写不读（635 轮里 session-search 只出现 4 次），却是派发轮里读得最多的技能，补得越全浪费越大。
- cass（v0.12.0）：文档称支持 Antigravity 和 Windows，但它要建并长期维护自己的 SQLite 库和索引，远端机器还要另同步一份镜像，正是这次不想要的第二份数据；发布说明也写明没在 Windows 上跑过完整索引。只看了文档，没有实装。
- agsearch（0.2.0）：不认 Antigravity，只声明支持 macOS 和 Linux。
- 自建索引：现扫够快，索引要维护、会过期。

旧摘要 `~/_sxg/llm_session_log/` 原地保留，不删不迁。

出处：CLAUDESKILLS-111；讨论在 TODOHUB-1097，用量数据在 CLAUDESKILLS-86 评论。

## 2026-12-24 taskboard 技能不再镜像看板的汇报格式

状态：现行

在「看板改成用 `taskctl dispatch report` 收汇报，缺哪格当场报错，填法写在 `taskctl help dispatch report`」的场景下，面对「Sarah 在桌面自己开的对话读不到看板须知，技能里不写格式会不会做得不一样」的顾虑，选「技能只写用哪条命令、验收标准两层各写什么，填法一律现查 help；交付评论模板 `references/delivery-comment.md` 整份删掉」，否「把新的五格写法再抄一份进技能」「保留模板，只换成新标题」，以达「看板改格式时技能不用跟着改，两种会话交出来的东西一样」，接受「agent 交付前要多查一次 help」。

否决理由：
- 再抄一份：原来那段逐字镜像靠人工比对，看板每改一次就要开一张同步卡；命令自己会报错，抄件只会过期。
- 只换标题：模板大半在讲三行头和记录层怎么排，这些现在由看板排版。仍有用的「删改了哪些旧用例」（TODOHUB-250）和「同一链接用同一个名字」（CLAUDESKILLS-64）并进「交汇报」一节，用例增删条数的计数命令不留，点名和理由才是她要看的。

「2026-10-12 普通调研材料用评论或 artifacts 网页」的做法不变，正文以技能「材料交付」一节为准：todo_hub 的 `MATERIAL_DELIVERY_RULE` 已没有代码引用，不再逐字对照。

出处：CLAUDESKILLS-109；格式定稿在 TODOHUB-1514，实施在 TODOHUB-1528。

## 2026-12-24 leader 的有用内容进看板须知，不留替代技能

状态：现行

在「leader 技能负责把一句话想法拆成给 agent 的任务书，看板的带队统筹改成负责人卡守章程、拆派子卡之后，两者干的是同一件事」的场景下，面对「删掉技能会不会连它攒下的几条好规矩一起丢」的顾虑，选「把她的话分成目标、手段、约束；硬约束和建议分开写；基线不许退并点名禁止作弊姿势——这三条写进 todo_hub `dashi-taskboard/shared/contracts/stage-notices.ts` 的带队统筹须知，taskboard 技能只指过去」，否「在 taskboard 技能里再抄一份」「新建技能顶替 leader」「保留明卷暗卷」，以达「看板派的和她自己开的带队会话读的是同一份规矩」，接受「她自己开的带队会话要多读一次看板仓的源文件」。

否决理由：
- 再抄一份：须知改一次，技能就过期一次。家族规矩这次就是这样落后的。
- 新技能：入口还是重复，她仍要记得什么时候叫哪一个。
- 明卷暗卷（留几条执行者看不见的抽查）：Sarah 明确不要。

出处：CLAUDESKILLS-110；须知在 TODOHUB-1531，讨论在 TODOHUB-1508。技能文件本身由 CLAUDESKILLS-111 删除。

## 2026-12-25 公众号公式用占位词带过 defuddle，丢一处就停

状态：现行

在「微信把公式渲染成 SVG，LaTeX 只写在节点的 `data-formula` 属性里，defuddle 转 Markdown 时整个丢掉，脚本却照报 `written`」的场景下，面对「既要补回公式，又不能动没有公式的文章」的顾虑，选「转换前把最外层公式节点换成唯一的占位词，defuddle 转完再换回 `$…$` / `$$…$$`；有占位词没出现在结果里就报 `convert_failed`」，否「转换前直接把 `$LaTeX$` 写进 HTML」「转换后按空位回填」「缺公式只记警告照样写库」，以达「公式逐字等于原页，没有公式的文章走原路、结果不变」，接受「正文外若有带 `data-formula` 的节点被 defuddle 剪掉，这篇会停下等人看」。

否决理由：
- 直接写 LaTeX：Markdown 转换会转义反斜杠、下划线和星号，公式里的 `\\`、`_` 会变样，还要再猜着还原。
- 按空位回填：转换后已看不出哪里缺了公式，只能靠前后文匹配。
- 只记警告：入库后正常路径不再逐篇检查，这次就是 `written` 之后才发现句子缺一块。

只处理公众号正文页（`article`）；`data-formula` 是微信编辑器的写法，普通网页和小红书不走这一步。

出处：CLAUDESKILLS-117；丢公式的文章在 OBSIDIANPLAY-302。

## 2026-12-25 taskboard skill 不再带上游的 cli.md

状态：现行

在「`taskboard/references/cli.md` 是上游命令参考的原文镜像，里面有的命令照着跑会报错（如 `attachment upload --task`），对读命令默认回哪些字段也只字未提」的场景下，面对「说明要逐句可照做，又要留住对照上游的基线」的顾虑，选「删掉 cli.md，命令只查 `taskctl help`，基线用 todo_hub Git 历史里的同一份」，否「照现在的输出改 cli.md」「留着不动，只在 fork-cli.md 声明以 help 为准」，以达「agent 只读得到一份命令说明，看板改输出时本仓不用跟」，接受「对照上游要去 todo_hub 取：`git show b9f0e3c6:skills/manage-taskboard/references/cli.md`」。

否决理由：
- 改 cli.md：等于在本仓再抄一份 help，看板下次改命令又会落后。
- 留着不动：〈2026-09-23 taskboard skill 的命令参考与分区判据改由 taskctl help 出正文〉留它的唯一理由是对照上游，而 todo_hub 并入了上游完整历史，其中有逐字节相同的一份（blob `128b8ca`）。

出处：CLAUDESKILLS-119。上述 2026-09-23 一节除「不删 cli.md」外仍然有效。

## 2026-12-28 公众号代码表格在转 Markdown 前提取，行号留在块外

状态：现行

公众号把源码排进等宽表格时，defuddle 会压平缩进，有时还会合并整段。选在原网页中同时核对「查看完整代码」提示、单行等宽表格和行号结构，按 `<br>` 读出源码，等正文清理结束再恢复代码块。保留文件名，跳号按实际区间列在块外。接受其他没有这些特征的版式仍走普通转换。

- 否掉从成稿猜缩进。空格已经丢失，无法判断循环或条件分支在哪里结束。正文清理也会压缩连续空行，所以源码最后还原。
- 否掉把所有等宽表格都转成代码。同一篇可能同时有数值表、公式和代码。
- 否掉把行号写进源码或一律丢弃。前者妨碍复制，后者使正文对具体行的解释失去参照。

出处：CLAUDESKILLS-120，来源 OBSIDIANPLAY-343。

## 2026-12-29 REF 与 _raw 文件名改为按 UTF-8 字节安全放宽并写入 title 元数据

状态：现行

在「`article-ingest` 初版把 `REF` 标题硬截到 24 字符、`_raw` 截到 40 字符，库内 234 张自动入库 REF 卡有 84 张（36%）被截断且找不到后半句，而 `vault_ops.py find --name` 与文件列表只比对文件名」的场景下，面对「既要搜得到完整标题、又要避开 Linux/WSL/iCloud 255 UTF-8 字节单文件名硬上限、又不给正常文章堆冗余元数据」的顾虑，选「方案 A：按 UTF-8 字节安全截断（标题段 ≤ 180 字节 ≈ 60 汉字、作者段 ≤ 72 字节、整段文件名 ≤ 240 字节），只清理文件系统与 Obsidian 链接敏感字符并保留中文标点与空格；`_raw` 与 `REF` frontmatter 始终写入完整 `title:`，仅当 `REF` 标题因超字节上限实际被截断时才补 `aliases:`；`validate()` 同步拦截超 240 字节的文件名」，否「方案 B（保留 24 字短文件名仅补 `title:` + `aliases:`）」「按字符数 `[:100]` 放宽」「继续把所有中文标点与空格拍扁成 `-`」，以达「覆盖现存全部 234 篇（最长 58 字 / 144 字节）零截断、离开 Obsidian 也能按文件名自解释与检索、极端超长标题仍可安全落盘不报 `ENAMETOOLONG`」，接受「极少数 40–58 字长标题在 Obsidian 侧栏/Graph 中折行，且新旧卡文件名长度暂时并存（存量 84 张旧卡本轮不动）」。

否决理由：
- 方案 B（保留 24 字短名 + `title:`/`aliases:`）：`vault_ops.py find --name` 与目录清单不读 frontmatter，离开 Obsidian 仍是断句残片；在 Obsidian 里通过 `[[` 选 alias 补全会插入 `[[REF-短名|完整标题]]`，原始源码反而比直接用完整文件名更长。
- 按字符数 `[:100]` 截断：UTF-8 下 100 个汉字是 300 字节，叠加 `REF-`、作者名与 `.md` 会突破 Linux ext4 / WSL / iCloud 255 字节硬上限并报 `ENAMETOOLONG`。
- 拍扁中文标点与空格为 `-`：正常中文逗号、书名号、引号和空格对跨平台文件系统与 Obsidian 双链均安全，全部替换成连字符会降低可读性；只清理 `\ / : * ? " < > |`、`[ ] # ^`、控制字符与首尾空格/点/连字符即可。

出处：CLAUDESKILLS-122，来源 OBSIDIANPLAY-340（2026-12-29 Sarah 评论拍板「好。按a做。」）。

## 2026-12-29 公众号排版分式只替换分数本身

状态：现行

公众号用上下两行和下边框排分式时，转成 Markdown 后分数线会消失。选在单格表格中识别垂直居中的行内块，要求恰有上下两行且仅上行带下边框，转换后按原位写回 `(分子) ÷ (分母)`，保留原有上下标。接受不符合这种结构的排版仍走普通转换。

- 仅凭字体或下边框会误判。同一作者的非分式也用相同字体，数据表也有下边框。
- 整格重写需要重新解释同格其他公式和换行。只保护分式就能保留原有编号和相邻内容，也无需把中文和下标猜译成 LaTeX。

出处：CLAUDESKILLS-123，来源 OBSIDIANPLAY-353。

## 2026-12-29 提卡按已有思路接枝，主库规范由 vault-ops 维护

状态：现行

预划的学科号段跟不上笔记的实际生长。`zettel-distill` 优先沿已有主干接枝，无处可接时从 `2301` 起顺延开新根，放弃按号码猜学科。提案要把相关旧卡和关联理由一起带给用户，保留翻找时发现邻近想法的机会。

- 不把每次引用都变成整理任务。只有确需独立指向或归入本结论的散卡才建议升号或下沉，成树的卡和多处共用的论据留在原位，避免改号牵动其他引用。
- 主库笔记规范由本机 `vault-ops` 维护。旧指南已归档，`zettel-distill` 和 `article-ingest` 写入前都不再远程读取旧指南。规范变更随技能快照发布，文章入库仍经原有受限入口查重和写入。

出处：OBSIDIANPLAY-348（a6、a7），CLAUDESKILLS-125。

## 2026-12-29 看板中台时代技能断舍离：退役 git-workflow 与野生孤儿、清退业务仓 _sxg，taskboard 瘦身单列再议

状态：现行

在「看板已成为日常执行中台、工作树开收与合并上线均由派发器托管，而新内核近 4 天 317 场派发轮仍有 51.7%（改代码轮 58.2%、Codex 83%）误读 196 行的 `git-workflow`，同时 `~/.codex/skills/` 残留脱离统一同步的过期技能、各项目根目录仍散落 `_sxg/` 旧尾巴」的场景下，面对「如何彻底砍掉自动轮无谓陪读、清掉会误写冻结旧库的野生孤儿与业务仓 `_sxg/` 尾巴，又不伤及自动轮中途建后续卡等真实需求」的顾虑，选「① 彻底退役 `git-workflow`（写入 `retired_skills` 自动摘除四端旧链接，不在看板阶段须知追补『只暂存本卡改动路径、不用 git add -A』半句，将 GitHub HTTPS 代理防断流 `http.extraHeader = Connection: close` 下沉进 `sync_skills` 的 `Doctor` 自检提示与 `docs/sync-design.md`）；② 删掉 `~/.codex/skills/` 下的野生孤儿 `run-sun2-research` 与 `chatgpt-web-usage`（保留 `~/.codex/chatgpt_web_usage/usage.sqlite3` 历史账本），保留零自动误触发的低频工具 `hv-analysis`、`mmd-explain` 与 Antigravity 支线插件 `side-quest`，并将 `neat-freak` 494 字英文简介压成中文短索引；③ 将 `obsidian-playground/scripts/cctodo_scan.py` 状态目录迁至 `~/.taskboard/data/cctodo_scan/`，封存各项目 `_sxg/` 存量文件至 `~/_sxg/zzz_legacy_project_sxg/` 并补齐本仓 `.gitignore`，清理 `vault-ops` 废弃包装壳 `obsidian_utf8_bridge.ps1` 并收拢 `vault_ops.py` 重复手写的 WSL 执行传输层；④ `taskboard/` 整个目录与看板跨卡 `@链接` 须知本轮暂缓不动，留待下一轮专门讨论瘦身粒度」，否「保留 40 行极简版 `git-workflow` 小抄」「往看板直接交付须知加『不用 git add -A』半句」「本轮一并按『只在主对话建卡』收窄 `taskboard` 触发器」「把 `hv-analysis` 与 `mmd-explain` 一并归档删除」「保留各业务仓 `_sxg/` 只补 `.gitignore`」，以达「`git-workflow` 在自动轮的误读率物理归零、过期孤儿与业务仓活 `_sxg/` 写口一次清退，同时给 `taskboard` 瘦身留出兼顾自动轮中途建后续卡的讨论空间」，接受「手开聊天改未写规则的陌生新仓时不再自动追问分支规范写进 `AGENTS.md`（`global/ETHOS.md` 安全底线照常生效）；`taskboard` 在自动轮的误读需待下一轮瘦身定稿后再压降」。

否决理由：
- 保留 40 行极简版 `git-workflow`：过去 60 天改代码会话里看板派发触达 `git-workflow` 与手开聊天之比为 180 : 1（1,087 次 vs 6 次），且代理防断流归 `Doctor` 脚本检查远比靠模型读文档可靠；留着极简版仍会被看到「提交 commit」的老实模型点开。
- 往看板直接交付须知追补「只暂存本卡改动路径、不用 `git add -A`」：看板每轮已在物理隔离的专属工作树运行，Sarah 明确拍板该半句亦无必要，不往常驻阶段须知塞赘语。
- 本轮直接按「只在主对话建卡」收窄 `taskboard`：Sarah 在侧边聊天指出自动工作轮中途也会建后续卡，到时仍需技能里的建卡与验收规矩，且技能正文与须知/`taskctl help` 的重复段值得一起梳理，故本轮 `taskboard/` 全目录与 `todo_hub` 跨卡 `@链接` 须知原样保留、单列下一轮讨论。
- 归档删除 `hv-analysis` 与 `mmd-explain`：`hv-analysis` 已开 `disable-model-invocation: true`（在 Claude 与 Antigravity 零常驻开销、零自动误触发），`mmd-explain` 兜底双平台无头渲染中文流程图变方框，平时零打扰、要用时省事。
- 保留业务仓 `_sxg/` 只补 `.gitignore`：草稿网页已随 TODOHUB-1317 迁入看板数据目录，只剩 `cctodo_scan` 一处活写口，一步迁完即可让业务代码仓告别 `_sxg/`。

出处：CLAUDESKILLS-86（2026-12-29 Sarah 批注拍板与侧边聊天暂缓 `taskboard` 指示）；WSL 包装壳清理交接自 CLAUDESKILLS-97。

## 2026-12-29 公众号没有 LaTeX 原文时从 MathJax 图还原公式

状态：现行

在公众号只保留 MathJax SVG 的场景下，为保住公式的位置和运算关系，选在转 Markdown 前按 `data-mml-node` 还原嵌套结构，从 `data-c` 和文字节点取字符，沿用微信公式的占位和回填流程，否决按绘制顺序拼字符、从截图识字。遇到无法还原的结构就停止出稿，接受新结构需要补解析规则。已有 `data-formula` 时仍以原文为准。

- 绘制顺序表达不了分子和分母、上下标的归属，还会多带一个根号。中文单位有时只在 SVG 文字节点里。
- 截图识字会引入误读，页面已提供结构和字符，文字入库可以继续只用 Python 标准库和原有转换器。

出处：CLAUDESKILLS-127、OBSIDIANPLAY-358，沿用 CLAUDESKILLS-117 的公式占位方案。

## 2026-12-30 本机私有技能随看板版本交接

状态：现行

工作轮只能改候选树，私有源又在仓外。选用提交说明固定本机交接单的摘要，由既有发布器验证暂存副本、实际入口和客户端后接手可编辑源，否决只叠加快照和扫描草稿目录自动应用补丁。代价是同批只接一单，其他私有源同时变化时须重新核对整组指纹。

- 看板自检按可编辑源重算预期版本，只更新快照会让下次自检重新发布旧内容。
- 草稿存在不代表已核准发布。交接必须同时匹配本批提交、交接单、补丁和发布前后的完整内容。

出处：CLAUDESKILLS-129。

## 2026-12-31 公众号按正文容器转换，出稿前对照原文

状态：现行

公众号已给出正文边界。只把唯一且闭合的 `#js_content` 交给固定版本 defuddle 的 Node 接口，关闭通用删图、打分与选择器清理，保留 Markdown 排版。入口脚本自带调用代码，随同一个脚本在本机和远端执行。普通网页继续使用原 CLI 自动选正文。

- 否决只升级版本、洗掉行高或调整尺寸阈值。图片可能因其他样式消失，整组图文也可能因关键词被删。仅关开关仍挡不住排版阶段吞掉标题、行内图片或代码行。
- 按出现位置保护每张图和高亮代码，沿用公式、分式与代码表保护。核对每个占位和图间文字的顺序，允许空白和转义变化。只比总数或地址集合会漏掉重复图、错位图注和纯文字缺段。
- 保留小图、重复图和初始隐藏的根，过滤明确隐藏的子树、非正文标签及只有微信固定类名的空图槽。核验通过后按已知文末结构剪尾。代价是可能留下装饰，未知结构或无法核对的转换会停止出稿。存量修复只在原文能定位时插入，保留人工修改和已经剪掉的推广。

出处：CLAUDESKILLS-133、OBSIDIANPLAY-366。

## 2026-12-31 文章入库先确认 Linux 再用 SSH 执行命令

状态：现行

同一个 `ssh:<别名>` 可以指向 Windows 或 Linux。用 `winexec` 确认 Windows，用 SFTP 只读获取
`/proc/sys/kernel/ostype` 确认 Linux。否决向未知主机发送 `uname` 试探、从工具报错推断系统或在代码里列机器名。
这样 Linux 抓取不依赖 `winexec`，Windows 在第一次探测时也不会收到裸 SSH 命令。代价是远端 Linux
需要允许 SFTP 读取内核标识，同一进程只需确认一次。

- 看到拒绝信息时命令已经发出。工具缺失、启动异常、找不到 PowerShell 都不能证明对端是 Linux。
- 查重可能先于抓取运行，远端 gate 发送脚本前也要确认 Linux。

出处：CLAUDESKILLS-135、CLAUDESKILLS-87。
