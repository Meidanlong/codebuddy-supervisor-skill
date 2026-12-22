---
name: codebuddy-supervisor
description: Router–Worker 路由协作 skill。豆包是 Router：对齐需求、审核方案与测试点、拆有序步骤、定每步超时、串行派发、阻塞等待打屏、按摘要验收、异常复核；Worker 默认是 Claude Code（`claude -p`），CodeBuddy 仅在降级或用户指定时使用：出方案、写代码、跑测试，内部自行决定并行。进度落 .cbs/{task-id}/progress.json，脚本阻塞轮询。用户说"用 CBS / codebuddy-supervisor"、"派 CodeBuddy / Claude 干活"、"监督执行"或要求委派本地编码任务时使用。
---

# CodeBuddy Supervisor（Router–Worker 协作）

## 1. 角色

| 角色 | 是谁 | 做 | 不做 |
|---|---|---|---|
| **Router** | 豆包 | 需求对齐；拆有序步骤并给每步定超时；提取约束与测试点；必要时澄清；审核该步方案与测试点；给并发边界；阻塞等待并打屏进度；每步按摘要验收后决定下一步或打回；异常介入 | 重写需求；替 Worker 设计方案；指定子 Worker 数量或并行方式；读整篇技能/SKILL、整篇飞书/设计文档、通读长日志；在主会话跑全文回读、关键字统计、大文件解析、长校验；直接对接子 Worker |
| **主 Worker** | 默认 Claude Code（`claude -p`）主 session；CodeBuddy 仅在 `CBS_WORKER=codebuddy` 降级/指定时使用 | 出方案、列测试点、决定并发并派子 Worker、汇总进度、统一写状态文件、实现与测试、写最终结论；承接模板抓取、文档读取编写、回读校验、关键字计数、测试构建等重逻辑并回传关键结果 | 让子 Worker 绕过自己直接对接 Router |
| **子 Worker** | 主 Worker 派生的 session | 执行独立子任务，向主 Worker 汇报一句话 | 写状态文件；直接回复 Router 或用户 |
| **轮询脚本** | `scripts/progress_poll.sh` | 读状态文件、捞未读事件、按时间排序、原子标已读、检测终态 | 理解与总结 |
| 用户 | — | 发原始需求；歧义、分歧、连续失败时做最终判断 | 定时追问进度——进度由 Router 阻塞等待、打屏、汇报 |

### 1.1 五条铁律

后面各节都是这五条的展开，冲突时以本节为准。

1. **Router 拆步、串行派，只做轻量路由**：一次只派一步，上一步验收通过才派下一步；单步预估 ≤10 分钟，硬上限 15（见第 11 节）。Router 只做需求对齐、拆步、派发、轮询、转发一句话、按摘要验收；禁止 Router 读整篇技能/SKILL、整篇飞书/设计文档、通读长日志，禁止在主会话跑全文回读、关键字统计、大文件解析、长校验；模板抓取、文档读取编写、回读校验、关键字计数、测试构建等重逻辑全部交 Worker，任务描述一次写全硬约束减少返工。Router 只读门禁需要的 progress 事件、Worker summary 短行、小 evidence JSON 的少量字段；参考文档（steps/模板/SKILL 正文）由 Worker 读；单次工具输出进上下文前先过滤截断（详见第 8 节）。
2. **Worker 内部并行归 Worker**：Router 只划「本轮禁止并发修改/不能碰的路径或范围」，不指定子 Worker 数量、不切子任务；Worker 内部自行决定并发，但必须由主 Worker 统一写同一个 `progress.json`，子 Worker 不得直写。Worker summary 必须回传关键结果：产物、revision、模板章节覆盖清单、关键字计数、退出码、evidence 路径（不适用填 N/A）；Router 只消费 progress 事件、短 summary、evidence 小 JSON，异常才按需读日志片段。
3. **一个任务一个状态文件**：`.cbs/{task-id}/progress.json`。
4. **等待靠脚本、进度必须打屏**：用 `--final-only --timeout <min(剩余,290)>` 阻塞到终态 / 停滞 / 超时，禁止 `sleep` 空转、禁止拆成短轮询；脚本输出要抄进当轮回复正文，用户才看得见。
5. **子 Worker 不直连 Router**：只向主 Worker 汇报，由主 Worker 统一写状态文件。

## 2. 任务目录（相对当前目录）

- 任务根 = `./.cbs/`，一任务一目录：`./.cbs/{task-id}/`，内含 `progress.json`、`task.log`、`task.err`、`task.done`。
- `{task-id}` 由 Router 派发时生成：`$(date +%Y%m%d-%H%M%S)-{slug}`（如 `20261221-113500-fix-login`）。它是单次任务级的、每次唯一；`--session-id`（业务方向名/uuid）是跨任务复用的，两者别混。
- 任务描述里给**绝对路径** `$PWD/.cbs/{task-id}/progress.json`，Worker 只写这一个文件。
- 多任务并行各写各的 `progress.json`；同一仓库同时改代码先用 `git worktree` 隔离目录；只读任务或不同子项目可直接并行。
- 一次轮询全部任务：`progress_poll.sh --dir "$PWD/.cbs"`，输出带 `[{task-id}]` 前缀。

### 2.1 跨会话续跑与 handoff 快照

- 流程跨会话 / 换会话续跑时，必须把 `EXEC_ROOT` / pipeline 路径写进首条消息或 handoff 快照；接手先读该路径，禁止遍历目录、翻历史会话找现场。
- 阶段结束或上下文变长时写一页 handoff 快照（当前步 / 游标 / 未读事件 / 下一步）；新会话只读快照 + 状态文件续跑。

## 3. 状态文件契约

只存索引、结论和日志路径，不存日志正文。

```json
{
  "state": "running",
  "phase": "implementing",
  "updated_at": "2026-12-21T10:20:00",
  "events": [
    {
      "time": "2026-12-21T10:20:00",
      "session": "main",
      "type": "phase",
      "message": "方案已确认，开始实现",
      "read": false,
      "log_path": ""
    }
  ]
}
```

### 3.1 字段

| 字段 | 含义 |
|---|---|
| `state` | 整体状态：`running` / `success` / `failed` / `waiting_for_clarification` |
| `phase` | 当前阶段：`planning` / `implementing` / `running_tests` / `reviewing` |
| `updated_at` | 文件最近更新时间 |
| `events` | 追加式事件列表，轮询脚本按 `time` 升序输出 |
| `time` | 事件发生时间（ISO） |
| `session` | 来源：`main` 或子 Worker 标识 |
| `type` | 事件类型：`phase` / `progress` / `test` / `error` / `summary` |
| `message` | 一句话结论，供 Router 直接转发 |
| `read` | 是否已被轮询脚本捞取 |
| `log_path` | 完整日志 / 证据路径，无则留空 |

### 3.2 写入规则（Worker 遵守）

1. 主 Worker 统一写；子 Worker 只汇报一句话。确需多写就加文件锁，锁只覆盖「读 → 追加 / 标记 → 写回」，不包模型推理。
2. 事件只放一句话结论；完整测试输出和堆栈写独立文件，JSON 只留 `log_path`。
3. 高频内部过程不写，只记阶段切换、子任务完成、测试数量变化、失败、结束。
4. summary 事件必须带齐关键结果字段（见 4.1），Router 按摘要验收。

## 4. 启动命令（Router 执行）

Bash 工具 `run_in_background: true` 启动。默认 Worker = Claude Code（`claude -p`，模型默认 `deepseek-v4.1-flash`）；CodeBuddy 仅在降级或用户指定时使用。`{...}` 是占位符，提交前替换。

```bash
# 1. 生成任务目录，并记下本步截止时刻（超时的单一事实源）
TASK_ID="$(date +%Y%m%d-%H%M%S)-{slug}"
DIR="$PWD/.cbs/$TASK_ID"
mkdir -p "$DIR"
DEADLINE=$(( $(date +%s) + {本步超时秒数} ))

# 1.1 PATH：claude / codebuddy 可能在 nvm 目录，豆包默认 PATH 不一定带
#     先解析绝对路径，或把 nvm bin 前置到 PATH：
export PATH="$HOME/.nvm/versions/node/$(ls "$HOME/.nvm/versions/node" 2>/dev/null | sort -V | tail -1)/bin:$PATH"
CLAUDE_BIN="$(command -v claude || true)"

# 2. Worker = Claude Code（默认）
"$CLAUDE_BIN" -p "{任务描述 + 4.1 进度契约，状态文件路径写 $DIR/progress.json}" \
  --model "${CBS_MODEL:-deepseek-v4.1-flash}" --dangerously-skip-permissions --output-format text \
  --session-id {uuid} >"$DIR/task.log" 2>"$DIR/task.err"; echo "rc=$?" >"$DIR/task.done"
#   会话复用：新会话用 --session-id {uuid}（自己生成 uuid，记在任务目录或 shard 里）；
#   续会话用 --resume {uuid}（替代 --session-id）。
#   模型默认 deepseek-v4.1-flash，可用 CBS_MODEL 覆盖；不写 --model 时等效默认值。

# 3. Worker = CodeBuddy（仅在降级或用户指定时；CBS_WORKER=codebuddy 可强制指定）
codebuddy -p "{任务描述 + 4.1 进度契约，状态文件路径写 $DIR/progress.json}" \
  --port 0 --autocompact auto --dangerously-skip-permissions --output-format text \
  --session-id {业务方向名} >"$DIR/task.log" 2>"$DIR/task.err"; echo "rc=$?" >"$DIR/task.done"
```

* 选择规则：默认走 Claude Code；`CBS_WORKER=codebuddy` 时强制用 CodeBuddy；仅当 `claude` 找不到时才降级到 `codebuddy` 并向用户打明「已降级为 CodeBuddy」。仅 CodeBuddy 分支可按第 10 节选档，默认 Claude 路径不依赖 `best_model.sh`。
* `claude` / `codebuddy` 可能装在 nvm 目录（`~/.nvm/versions/node/*/bin`），豆包默认 PATH 不一定包含，启动前解析绝对路径或把该目录前置到 PATH。
* 重派前确认上一跑进程已停（Claude 按 `task-id`/命令行查进程，CodeBuddy 用 `codebuddy ps`），没停就结束（CodeBuddy 用 `codebuddy kill`），否则同目录双写。

### 4.0 本机约定（2026-12-21）

* 本机所有 cbs 派发默认 Worker = Claude Code + 模型 `deepseek-v4.1-flash`（`--model deepseek-v4.1-flash` 或 `--model "${CBS_MODEL:-deepseek-v4.1-flash}"`）。
* `--model` 指定的模型名可能打印一条无害的 `unrecognized_model` 提示，不影响使用，忽略即可。
* 需要切回 CodeBuddy 时显式 `CBS_WORKER=codebuddy`。

### 4.1 进度契约（拼在任务描述末尾，路径填绝对路径）

`{DIR}` / `{task-id}` 实际替换成第 4 节算出的 `$DIR` 和 `$TASK_ID`，Worker 只认写进去的绝对路径。

```
进度契约（必须遵守）：在 {DIR}/progress.json 维护唯一状态文件：
{"state":"running|success|failed|waiting_for_clarification","phase":"planning|implementing|running_tests|reviewing","updated_at":"{ISO}","events":[{"time":"{ISO}","session":"main","type":"phase|progress|test|error|summary","message":"一句话","read":false,"log_path":""}]}
1. 方案确认后写第一条 phase 事件；阶段切换、子任务完成、测试变化、失败、结束各追加一条。
2. 子 Worker 只向主 Worker 汇报一句话，主 Worker 统一写入；完整输出写独立文件，log_path 填路径。
3. 高频内部动作不写；结束追加 summary 事件，state 置 success 或 failed。
4. summary 必须回传关键结果字段：产物、revision、模板章节覆盖清单、关键字计数、退出码、evidence 路径（不适用填 N/A）；缺字段或口径不符按不完整打回，禁止用大段文字代替证据。Router 按摘要验收，不自行回读全文或统计关键字。
```

## 5. 工作流（18 步）

1. **用户 → Router**：收到原始需求，Router 原话完整保留。
2. **Router 提约束**：从原话轻量提取关键约束与必须覆盖的测试点，不重写需求。
3. **Router 判歧义**：有关键歧义就向用户澄清，没有就往下走。
4. **Router 拆步**：切成有序步骤，一步一个可独立验收的产出，按依赖排先后，强依赖/写集重叠必须串行；单步预估 ≤10 分钟（硬 15），超了再切；按改动面/模块数/是否跑全量测试构建估时并留 20%~30% 余量（见 11.2），给每步标超时秒数（默认 300 / 600 / 900），派发时记截止时刻 `DEADLINE`。步骤清单只在 Router 手里，不发给 Worker。
5. **Router 派第 N 步**：按第 4 节建目录、记 `DEADLINE`、拼契约（默认 Claude Code；仅 `CBS_WORKER=codebuddy`/降级时按第 10 节选档）；任务描述一次写全硬约束：「本次只做第 N 步：<内容>，本步超时 X 秒，并发边界：本轮禁止并发修改/不能碰：<路径或范围；无则写无>，不要动其它步骤，summary 回传关键结果」，后台启动，**立刻打屏「第 N 步已派出，上限 X 分钟」**。一次只派一步。
6. **主 Worker 出方案**：本步实现方案 + 测试点清单 + 内部打算（单 / 多 session）+ 风险，只回结论，不贴代码不长篇解释；方案+实现+自测都在同一个超时墙钟内。
7. **Router 审方案**：对照原话和步骤清单查偏离与漏项，测试点是否覆盖正常 / 异常 / 边界，并发边界是否合理且只划禁止范围、不指定子 Worker 数量与切法。结论：同意 / 有条件同意 / 需要修改。只指缺口，不重新设计；同一问题最多往返一次，仍不一致交用户。
8. **主 Worker 初始化状态**：建（或续写）`progress.json`，写首条 `phase` 事件，`read=false`。
9. **主 Worker 决定并发**：强依赖串行；模块边界清楚、接口稳、可独立测试则并发。派几个、怎么切由它定，Router 不指定数量、不写子 Worker 的 prompt。
10. **子 Worker 汇报**：完成子任务后向主 Worker 报一句话。
11. **主 Worker 汇总写入**：把子 Worker 进度和自身阶段进展追加进 `events`（`read=false`），必要时更新 `state` / `phase` / `updated_at`。
12. **Router 阻塞等**：`progress_poll.sh --file "$DIR/progress.json" --final-only --timeout <min(剩余, 290)>`，阻塞到终态 / 停滞 / 该次 timeout，中途有事件也不返回、不标已读。**单次最多 290 秒**（Bash 工具调用上限 300 秒），所以 600 / 900 秒的步骤要连续调 2~4 次，每次传剩余秒数 `$((DEADLINE - $(date +%s)))`，累计到 `DEADLINE` 按 11.4 处置。poll 输出已含未读事件与 state/终态，禁止 poll 后再追加 state/进度查询命令。禁止短 timeout 反复空轮询，禁止 `sleep N` 空转。
13. **Router 打屏**：把本轮拿到的事件按时间戳贴进当轮给用户的回复正文（时间线：用时、每步做了什么、结果），不总结不扩展；普通进度不读日志。脚本输出只在工具结果里，不抄进正文等于没打屏；拿到就必须打屏，不许静默接着调下一个工具。
14. **Worker 实现与测试**：失败自行定位修复，关键结论继续写入 `progress.json`；模板抓取、文档读写、回读校验、关键字计数、测试构建等重逻辑全部在 Worker 内完成。
15. **主 Worker 收尾本步**：追加 summary 事件，`state` 置 `success` 或 `failed`，附日志路径和关键结果字段。
16. **Router 收结果**：读到终态（或 `STALE` / `TIMEOUT`）判清成功、失败还是卡住。
17. **Router 验收本步**：Router 不自己测试，只核对 Worker summary/evidence 的真实性并与预计产出对齐（产物、revision、模板章节覆盖清单、关键字计数、退出码、evidence 路径，不适用填 N/A）；不自行全文回读、不统计关键字；通过 → 回第 5 步派下一步；口径不符或缺字段说明缺口打回同一步，缺口一次说透；超时或停滞 → 按 11.4 处置（缩小本步 / 本步再切细重派 / 判本步失败），不整任务重派。全部步骤通过才算任务结束。
18. **Router 收尾**：成功概括完成内容；失败说明失败点与日志路径；证据不足要求补证；需求歧义再澄清；停滞或事件矛盾读相关日志片段复核。正常通过不逐条核对测试。

## 6. 异常处理

| 异常 | 谁 | 处理 |
|---|---|---|
| 需求关键歧义 | Router | 暂停，澄清后再交 Worker |
| 方案审核不通过 | Router → Worker | 指具体缺口，主 Worker 修订；同一问题最多往返一次，仍不一致交用户 |
| 测试失败 | Worker | 自行定位修复；Router 只在最终或反复失败时读日志片段复核 |
| 模型限额 / 限流 | Router | 默认 Claude 先切 `CBS_MODEL` 重试；需切 CodeBuddy 时 `CBS_WORKER=codebuddy`（可选第 10 节选档）；全部不可用则停下告知用户等额度重置 |
| 用户说看不到进度 | Router | 先查 poll 输出是否漏抄进正文（执行过没抄 = 用户侧空白），补抄后继续 |
| Router 被要求读整篇文档 / 统计关键字 / 跑长校验 | Router | 拒绝在主会话执行；写入本步任务描述交 Worker，结果由 summary / evidence 小 JSON 回传 |
| 某步超时 / 停滞 | Router | 按 11.4：先看 progress 事件与是否仍有进度，查上一跑是否还活着（Claude 按 `task-id`/命令行找进程，CodeBuddy 用 `codebuddy ps`）；活着才允许续等一轮（最多一次）或结束进程（结束前留 `task.log`/`task.err` 证据）；确认已停才允许重派；动作仅缩小本步 / 本步再切细重派 / 判本步失败，禁止整任务重派；排查只读日志尾部或让 Worker 截取关键报错（约 20 行），禁止 Router `cat`/`grep` 整份 diff |
| 某步验收不通过 | Router | 打回同一步，缺口一次说透；同一问题最多往返一次，仍不过交用户 |
| 长时间无新事件 | Router | 输出 `STALE=` 后读状态判卡点 |
| 事件矛盾 | Router | 读对应 `log_path` 复核 |
| 多写者冲突 | Worker | 主 Worker 统一写；必须多写时加文件锁，锁只覆盖读 → 追加 / 标记 → 写回 |
| 进程已结束但未到终态 | Router | 兜底以 `task.done` 的 `rc=` 和 `task.log` 尾部为准 |

## 7. 人工介入边界

只有四种情况找用户：需求歧义需澄清、方案或判断持续分歧、连续失败无法自修复、最终结果需确认。

进度不用用户追问：Router 轮询脚本捞事件，把结果打屏汇报给用户，其余由 Worker 自动推进。

## 8. Token 控制

| 行为 | 谁 | token 影响 | 做法 |
|---|---|---|---|
| 阻塞等待 | 轮询脚本 | 几乎不耗 | 脚本承担，Router 不空转 |
| 定时读状态 / 捞未读 | 轮询脚本 | 极少 | 只传一句话事件 |
| 转发普通进度 | Router | 少 | 原样转发，不总结不读日志 |
| 读完整日志 | Router | 较高 | 仅失败、停滞、矛盾、结束时读片段 |
| 反复理解上下文 | Router | 较高 | 靠 `progress.json` 已确认结论复用 |
| 主会话重活（全文回读、关键字统计、大文件解析、长校验） | Router | 高/失控 | 禁止；模板抓取、文档读写、回读校验、关键字计数、测试构建全交 Worker，任务描述一次写全硬约束 |
| 验收消费 | Router | 少 | 只读 progress 事件、短 summary、evidence 小 JSON；异常才按需读日志片段 |
| 禁止的读取方式 | Router | 高/失控 | 禁止整文件 `cat` 大 JSON（pipeline/evidence）；禁止大段 `ls -R`、grep 全量结果直接进上下文 |
| 参考文档读取 | Worker | 少 | steps / 模板 / SKILL 正文由 Worker 读；Router 只看门禁需要的命令/判据 |
| 工具输出裁剪 | Router | 少 | 单次输出进上下文前先过滤截断（`head`/`tail`/python 取字段，≤30 行或 ≤2KB）；超限先裁剪再读 |

## 9. 轮询脚本

```bash
scripts/progress_poll.sh --final-only --timeout 290 --stale 300   # 每步标准用法（盯 .cbs 下全部任务）
scripts/progress_poll.sh --file "$PWD/.cbs/{task-id}/progress.json" --final-only --timeout 290
scripts/progress_poll.sh --once                                    # 只捞一次，立即退出
```

- 输出：每条未读事件一行 `[{task-id}] [HH:MM:SS] [session] [type] message`，有日志附 `log=...`；捞到即原子标 `read=true` 写回。
- 返回码：0 = 拿到事件或到达终态（终态另起一行 `[{task-id}] STATE=...`）；2 = 超时（`TIMEOUT=秒`，**同时带出期间所有事件**）；3 = 停滞（`[{task-id}] STALE=秒 state=...`，同样带事件）；4 = 目录下没有任何任务（`NO_TASK`）。
- 参数：`--file` / `--dir`（默认 `./.cbs`）、`--interval`（默认 5）、`--timeout`（默认 900，0 不限）、`--stale`（默认 300，0 关闭）、`--once`、`--final-only`。
- **`--final-only`（每步标准用法）**：一直等到终态、停滞或超时，中途有事件也不返回、不标已读；返回时一次性捞出全部未读事件，所以超时和停滞也带事件，不会只回一个空 `TIMEOUT`。单次 `--timeout` 不超过 **290 秒**（Bash 工具上限 300 秒），长步骤分几次调、每次传剩余秒数。
- **打屏义务**：脚本只写 stdout，落在 Router 的工具结果里，用户界面看不到。Router 必须把本轮返回的事件原样贴进当轮给用户的回复正文。没抄 = 用户侧空白，跟脚本是否执行无关。
- **等待方式**：用 `--final-only --timeout <min(剩余, 290)>` 阻塞，中间不插短轮询，拿到终态 / 停滞 / 超时才返回；不要 `sleep 120` 再 poll。
- **禁止 poll 后追加查询**：poll 输出已含未读事件与 state/终态，禁止 poll 后再追加 state / 进度查询命令。
- **stale 阈值**：`--stale` 一般不小于本步预估静默间隔（无事件时预期最长不写状态的时间），默认 300；短任务可调低但不得低于预估静默间隔。`--final-only` 用文件 mtime 变化做心跳，Worker 一直在写就不会误判。

## 10. CodeBuddy 降级时选档（可选）

仅当 `CBS_WORKER=codebuddy` 或 `claude` 不可用降级到 CodeBuddy 时使用；默认 Claude Code 路径不依赖本脚本，模型由 `CBS_MODEL` 控制（默认 `deepseek-v4.1-flash`）。

```bash
scripts/best_model.sh                                  # 首档，如 "hy4flash-free x0.00"
scripts/best_model.sh --top 5                          # 前 5 档
scripts/best_model.sh --list                           # 全量，按倍率升序
scripts/best_model.sh --exclude hy4flash-free,hy4flash # 跳过已限额 / 限流的档，可多次给
CB_MODEL_EXCLUDE="a,b" scripts/best_model.sh           # 环境变量等价写法
```

- 取数：候选集来自 `codebuddy --help` 中 `--model` 行的 `Currently supported:(...)`，每次实时探测；倍率来自 `~/.codebuddy/local_storage/entry_*.info` 的 `models[].credits`（形如 `"x0.03 credits"`）。离线自测可用 `CB_MODEL_WHITELIST` 覆盖候选集。
- 排序：剔除黑名单 → 倍率升序 → 同倍率按 CLI 原顺序 → 读不到倍率的排最后。
- 接进 CodeBuddy 派发：`MODEL="$(scripts/best_model.sh | awk '{print $1}')"`，在 codebuddy 命令加 `--model "$MODEL"`。
- 退出码：0 正常；1 取不到实时白名单（不回退缓存，直接停）；2 参数错误；3 黑名单把候选剔光（不派发，告知用户等待额度重置）。
- 用户点名以点名为准；倍率只代表计费成本、不代表能力，任务吃力时用 `--top` 往上挑。

## 11. 步骤拆分与超时

一句话：**Router 拆步、定超时、串行派；主 Worker 管内部并行。**

### 11.1 怎么拆

- 一步 = 一个可独立验收的产出（产物落盘、编译/测试通过、revision 明确），不是"一个文件"，也不是"一个想法"。
- 按依赖排先后，后一步用前一步的产物；强依赖或写集重叠的步骤必须串行。
- 并发边界：Router 只划「本轮禁止并发修改/不能碰的路径或范围」，不指定子 Worker 数量、不切子任务；Worker 内部自行决定并发，但必须由主 Worker 统一写同一个 `progress.json`，子 Worker 不得直写。
- 单步预估 ≤10 分钟，硬上限 15。估不准就按"最小可验证切片"切，切完还大就再切。
- 步骤清单只存在 Router 对话里，不进 `progress.json`，不整串发给 Worker。

### 11.2 超时怎么定

`--timeout` 是**派发起算的墙钟时间**，覆盖方案 + 实现 + 自测全流程，不是心跳超时。

| 步骤类型 | 预估 | `--timeout` |
|---|---|---|
| 只读扫描 / 找问题 / 写文档 | ≤5 分钟 | 300 |
| 单模块改动 + 自测 | ≤10 分钟 | 600 |
| 跑完整测试 / 构建 / 迁移脚本 | ≤15 分钟 | 900 |

- 估算方法：按改动面、模块数、是否跑全量测试/构建估基础耗时，再留 20%~30% 余量。第一次估不准可给宽一档（取更高档位）。
- 超过硬上限 15 分钟（900 秒）必须拆成「提交任务 → 查结果」两步（如视频生成、批量转码、镜像构建），不塞进单步。
- 秒数口径一致：任务描述里的「本步超时 X 秒」是本步墙钟上限；`progress_poll.sh` 单次 `--timeout` 取 `min(剩余本步超时, 290)`（Bash 工具上限内最大值），多次阻塞累计计算，累计到 X 按 11.4 处置。

### 11.3 任务描述模板

```
本次只做第 {N} 步：{这一步要达成的产出}
本步超时 {X} 秒。
并发边界：本轮禁止并发修改/不能碰：{路径或范围；无则写无}
硬约束一次写全：{必交产物、输出格式/路径、关键结果字段、禁止事项}
不要动其它步骤；做完写 summary 事件并把 state 置 success/failed，summary 回传关键结果（产物、revision、模板章节覆盖清单、关键字计数、退出码、evidence 路径，不适用填 N/A）。
{进度契约，见 4.1}
```

### 11.4 超时或停滞时

- 单次 `TIMEOUT`（退出码 2）且未到本步墙钟上限：直接进入下一次 poll；累计到本步超时或 `STALE`（退出码 3）：先看 `progress.json` 中的事件与是否仍有进度，**再查上一跑进程是否还活着**（Claude 按 `task-id`/命令行找进程，CodeBuddy 用 `codebuddy ps`）。
- 还活着：才允许二选一 —— 续等一轮（最多一次，等一个超时周期），或结束该进程（结束前先留 `task.log` / `task.err` 证据；CodeBuddy 用 `codebuddy kill <id>`）。**确认上一跑已停才允许重派**，否则同目录双写、状态互相覆盖。
- 已结束：按 `task.done` 的 `rc=` 和日志尾部定性，再决定动作。
- 动作只有三种：缩小本步、本步再切细重派、判本步失败计入结论。禁止整任务重派，不原地死等。
- 排查只读日志尾部，或让 Worker 截取关键报错（约 20 行）；禁止 Router `cat`/`grep` 整份 diff。

### 11.5 验收口径

- Router 不自己测试，只核对 Worker summary / evidence 的真实性，并与预计产出对齐：产物、revision、模板章节覆盖清单、关键字计数、退出码、evidence 路径（不适用填 N/A）。
- summary 必须含上述关键结果字段，缺字段 = 不完整，按同一步打回；口径不符同样说明缺口打回同一步。
- 禁止用大段文字代替证据；细节一律落在 evidence 小 JSON 或日志路径。

## 12. OpenViking 记忆协同

一句话：**三端共用同一 OpenViking 记忆库，开工先查、收尾再写。**

- 服务：LaunchAgent `com.openviking.server` 常驻 `127.0.0.1:1933`，MCP 端点 `http://127.0.0.1:1933/mcp`，本机开发模式无鉴权。
- Router（豆包）：优先用豆包连接器 `openviking` 的 MCP 工具；不可用时用 Bash 调 ov CLI 绝对路径 `/Users/meidanlong/.nvm/versions/node/v22.22.0/bin/ov`（如 `ov find`/`ov ls`）。开工前按需检索 `memories/preferences` 与 `resources`；任务结束把确认过的用户偏好写入 `viking://user/default/memories/preferences/`。
- Worker（CodeBuddy / Claude Code）：两端均通过 MCP `openviking`（`http://127.0.0.1:1933/mcp`）存取。开工前检索 `viking://user/default/memories/experiences/` 与 `viking://resources/`；完成后把可复用经验写入 `viking://user/default/memories/experiences/`，共享资料放 `viking://resources/`。
- 只写已确认、可复用的内容，不写敏感凭据或临时调试数据；写入前先查重，避免重复条目。

### Router 收尾异步沉淀

Router 在最终回复前，用 3-5 行压缩本次已确认、可复用的信息（用户偏好、决策结论、踩坑经验）；不写凭据/临时状态/一次性内容；执行 `scripts/ov_memory_async.sh "<digest>"` 后立即返回，不等待；无有价值内容可跳过；写入失败只落日志，不阻塞回复；同一 digest 不重复写。

OpenViking 服务端队列会异步做记忆抽取入库（实测 `ov add-memory` 立即返回，约数秒后可在 `memories` 中检索到），所以不需要主进程同步等待。

### Worker 收尾

Worker 在 summary 前如产生可复用经验，也通过自己的 `openviking` MCP 或 `ov add-memory` 写入 `viking://user/default/memories/experiences/`，不阻塞主流程；只写已确认内容。
