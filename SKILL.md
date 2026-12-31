---
name: codebuddy-supervisor
description: 把本地编码任务交给 CodeBuddy 执行、豆包只做监督的协作流程。豆包是 Router：对齐需求、审核方案与测试点、拆有序步骤、定每步超时、串行派发、复核异常；CodeBuddy 是唯一 Worker：出方案、写代码、跑测试，内部自行决定并行。进度落 .cbs/{task-id}/progress.json，脚本阻塞轮询。用户说"用 CBS / codebuddy-supervisor"、"派 CodeBuddy 干活"、"监督 CodeBuddy 执行"或要求委派本地编码任务时使用。
---

# CodeBuddy Supervisor（Router–Worker 协作）

## 1. 角色

| 角色 | 是谁 | 做 | 不做 |
|---|---|---|---|
| **Router** | 豆包 | 拆有序步骤并给每步定超时；提取约束与测试点；必要时澄清；审核该步方案与测试点；给并发边界；阻塞等待并打屏进度；每步验收后决定下一步或打回；异常介入 | 重写需求；替 Worker 设计方案；指定子 Worker 数量或并行方式；通读全部日志；逐条复核测试；直接对接子 Worker |
| **主 Worker** | CodeBuddy 主 session | 出方案、列测试点、决定并发并派子 Worker、汇总进度、统一写状态文件、实现与相关自测、写最终结论 | 让子 Worker 绕过自己直接对接 Router |
| **子 Worker** | 主 Worker 派生的 session | 执行独立子任务，向主 Worker 汇报一句话 | 写状态文件；直接回复 Router 或用户 |
| **轮询脚本** | `scripts/progress_poll.sh` | 读状态文件、捞未读事件、按时间排序、原子标已读、检测终态 | 理解与总结 |
| **选档脚本** | `scripts/best_model.sh` | 实时白名单 + 本地倍率表，输出单价最低的可用档（倍率最低） | 判断模型能力、记历史选择 |
| 用户 | — | 发原始需求；歧义、分歧、连续失败时做最终判断 | 定时追问进度——进度由 Router 轮询、打屏、汇报 |

与领域 skill 的分工：领域 skill 定「做什么、验收标准」；CBS 定「怎么派发、怎么等、怎么记状态、怎么验收格式」。自带完整 Worker 编排的 skill 只复用 CBS 的选档、任务目录、进度契约与等待脚本，不重复套 18 步。

### 1.1 五条铁律

后面各节都是这五条的展开，冲突时以本节为准。

1. **Router 拆步、串行派**：一次只派一步，上一步验收通过才派下一步；实现步预估 ≤10 分钟，验证 / 构建 / 迁移步上限 15 分钟（见第 12 节）。
2. **Worker 内部并行归 Worker**：Router 只划"哪些文件不能并行改"的边界，不指定 session 数和切法。
3. **一个任务一个状态文件**：`.cbs/{task-id}/progress.json`。
4. **等待靠脚本、进度必须打屏**：用 `--final-only --timeout <min(剩余,290)>` 阻塞到终态 / 停滞 / 超时，禁止 `sleep` 空转、禁止拆成短轮询；脚本输出要抄进当轮回复正文，用户才看得见。
5. **子 Worker 不直连 Router**：只向主 Worker 汇报，由主 Worker 统一写状态文件。

## 2. 任务目录（相对当前目录）

- 任务根 = `./.cbs/`，一任务一目录：`./.cbs/{task-id}/`；`$PWD/.cbs/` 下另有全任务共用的 `ledger.tsv` 与 `limited.txt`。

| 文件 | 谁写 | 作用 | 什么时候写 |
|---|---|---|---|
| `progress.json` | 主 Worker | 唯一状态文件与事件流（见第 3 节） | 方案确认后建；阶段切换 / 子任务完成 / 测试变化 / 失败 / 结束各追加 |
| `task.log` | `codebuddy` 启动重定向 | 标准输出日志 | 派发启动时 |
| `task.err` | `codebuddy` 启动重定向 | 标准错误日志 | 派发启动时 |
| `task.done` | Router 启动命令 | 记 `rc=` 退出码，终态兜底依据 | 进程结束后 |
| `plan.md` | 主 Worker | 重步骤开工前的方案闸门：≤1 页，四段——要改哪些文件、改法思路、测试点、风险（见 12.1） | 重步骤开工先写、不写代码；Router 审过之后才 resume |
| `handoff.md` | 主 Worker | 给下一个 session 的交接（六段契约见 4.1） | `state` 置 `success`/`failed` 前覆盖写，≤40 行 |
| `ledger.tsv` | `scripts/ledger.sh` | 全任务共用派发账本（8 列，见 4.4） | `start` 派发后、`end` 收结果时各追加一行 |
| `limited.txt` | Router | 撞 429 / 限额的档 id 清单，选档时自动剔除（见第 11 节） | 某档撞限额后追加一行（去重） |

- `{task-id}` 由 Router 派发时生成：`$(date +%Y%m%d-%H%M%S)-{slug}`（如 `20261221-113500-fix-login`）。它是单次任务级的、每次唯一；`--session-id`（业务方向名）是跨任务复用的，两者别混。
- `--session-id` 由 Router 定：取业务方向名（如 `pet-video`），不带时间戳、不等于 `{task-id}`。复用还是新起也由 Router 定：打回同一步重跑 → 复用（Worker 要记得刚改了什么）；同方向连续步 → 复用（省重新读代码）；换到无关模块 → 换新名；历史过长不换名，按 4.5 续命（压缩 → 复述），压不动才换。同一任务内不中途改名。
- 任务描述里给**绝对路径** `$PWD/.cbs/{task-id}/progress.json`；Worker 只维护这一个状态文件（`plan.md` / `handoff.md` 见上表）。
- 多任务并行各写各的 `progress.json` 和 `handoff.md`；同一仓库同时改代码先用 `git worktree` 隔离目录；只读任务或不同子项目可直接并行。
- 一次轮询全部任务：`progress_poll.sh --dir "$PWD/.cbs"`，输出带 `[{task-id}]` 前缀。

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
| `evidence` | 可选对象，**summary 事件必填**，Router 靠它机读验收：`{"artifacts":["产物路径"],"revision":"<commit 或文件 sha>","exit_code":0,"fail_items":[],"usage":{"input":N,"output":N,"cache_read":N},"session_advice":"reuse|new"}`；六个键缺一不可（`usage` 含 `input` / `output` / `cache_read`） |

### 3.2 写入规则（Worker 遵守）

1. 主 Worker 统一写；子 Worker 只汇报一句话。确需多写就加文件锁，锁只覆盖「读 → 追加 / 标记 → 写回」，不包模型推理。
2. 事件只放一句话结论；完整测试输出和堆栈写独立文件，JSON 只留 `log_path`。
3. 高频内部过程不写，只记阶段切换、子任务完成、测试数量变化、失败、结束。
4. summary 事件必须带 `evidence`（结构见 3.1），六个必填键缺一不可；缺任一视为回执不完整，Router 按第 7 节打回补字段，不读日志猜。

## 4. 任务交接（HANDOFF）

每步结束再补两样给下一个 session 和 Router：`handoff.md`（六段契约见 4.1）与 `ledger.tsv`（8 列账本见 4.4）。

### 4.1 触发时机与写法

- 每步 `state` 置 `success` / `failed` **前**，主 Worker 必须写本任务目录下的 `handoff.md`。
- **覆盖写，不是追加**；**≤40 行**；只写结论与路径，禁止贴代码、禁止复制整段日志。
- 固定六段，缺一不可；段内无内容写「无」，不许删段：

| 段 | 内容 |
|---|---|
| `## 仓库` | 绝对路径 / worktree / 分支 / HEAD |
| `## 改动` | 只列被动过的文件：路径 + 一句话，禁止贴代码 |
| `## 口径` | 本步确认的规则 + 依据链接 |
| `## 否掉` | 试过但否决的方案及原因 |
| `## 下一步` | 要做什么 + 禁止碰的目录 |
| `## 验证` | 一条命令 + 期望输出 |

### 4.2 开工前置三句（写进任务描述模板，见 12.3）

1. 开工先读本任务目录的 `handoff.md`，只按它列出的路径打开文件；
2. 禁止全仓 `grep -r`、禁止大范围 `git log` 考古；
3. `handoff.md` 缺项就在 `progress.json` 写一条 `type=error` 事件说明缺什么，不要自己补。

### 4.3 成本对照

一次冷启动读全仓 ≈ 几十万 token（按当前付费档倍率估算，一次约十几积分，随倍率变动）；读一份 `handoff.md` ≈ 2k token（积分随当前档倍率变动，远低于重读全仓）。同一仓库被多次付费派发重复冷启动读全仓是主要浪费，交接文件就是把「重读全仓」换成「读一份交接」。

### 4.4 派发账本（ledger.sh）

`$PWD/.cbs/ledger.tsv` 所有任务共用一份，一行一次派发阶段，TSV 字段固定 8 列：时间、task-id、阶段(start/end)、模型、倍率、session、结果、一句话。`.cbs` 目录不存在时脚本自动创建；字段里的 tab 或换行会被替换成空格。

```bash
scripts/ledger.sh start --task "$TASK_ID" --model "$MODEL" --rate "$RATE" --session "{业务方向名}"
scripts/ledger.sh end   --task "$TASK_ID" --result success --note "第 N 步验收通过"
```

- `$MODEL` / `$RATE` 来自本次 `best_model.sh` 同一行（见第 5 节）；用户点名以点名为准。
- Router 派发成功、拿到 task-id / 模型 / 倍率 / session 后立即 `start`；读到终态或判超时后 `end`（`--result` 取 `success` / `failed` / `timeout`）。
- 账本只记派发与结果，不替代 `progress.json` 的运行时事件流。

### 4.5 两层压缩与 session 续命（默认不换 session）

**先定档，再决定压不压**：同一工作任务的延续或迭代，默认沿用原 session，不新开。先看它落在哪一档（看该 session 累计 `usage.input`）：

| 档 | 判据 | 动作 |
|---|---|---|
| **空档** | 累计 < 60k，或该 session 才跑过 1 步 | 连压都不用，直接复用原 session |
| **中档** | 60k ~ `min(120k, 窗口×0.6)` | 满足下面五条判定就在步间压一次，再复用 |
| **满档** | 超 `min(120k, 窗口×0.6)`，或判为压不动 | 按本节末「换新 session 的合法条件」换新 |

没到中档就压，等于给自己加前缀税；到了满档还硬压，等于把钱花在压不回来的摘要上。改到新目录不等于换工作任务 —— 同一任务延续仍沿用原 session。

压缩分两层，别混：

- **第一层 Worker 自压**：`--autocompact auto` 按当前模型窗口自己压，属保命机制，不改配置；它压过也不通知 Router，Router 不要以为没压过。
- **第二层 Router 主动压**：不是等顶窗口，而是判断「上下文里低价值内容占比上来了」就主动压一次，目标是在结果不变的前提下省 token。只在步与步之间压。

**Router 主动压的五条判定（全满足才压）**：

1. **处在里程碑节点**：一步已验收收尾、或一个子目标达成、或阶段切换。非里程碑不动手 —— 人也不会随时按压缩，压缩是节点动作不是日常动作。
2. 后面还有 ≥2 步（只剩最后一步不压：没收益还添风险）；
3. 上一步 `evidence.usage.input` ≥ 60k（该值为多轮累计，只作「本步上下文增量」的粗代理），或该步工具输出 ≥8 轮、跑过长日志 / 全量测试；
4. 下一步不依赖上一步的过程细节 —— **打回同一步重跑一律不压**（Worker 要靠上下文记得刚改了什么）；
5. 已记 `cb_summary` 基线（见判据）。

**频次与成本**：

- 同一 session 两次压缩之间至少隔 2 步，一步内不重复压；攒够再压，不按步压。
- 成本不在压缩动作本身（实测 `api_ms=0`、不额外调模型），而在摘要作为前缀被后续每轮重复计费 —— **摘要越大，后续每轮越贵**。
- 收益 ≈ 上一步上下文增量 × 后续剩余步数；成本 ≈ 摘要长度 × 后续轮次 + 一次复述。
- 出现下面任一情况就不压，交给 `--autocompact auto` 兜底：剩余步数只有 1；摘要长度接近原上下文（压完反而更贵）；上一步就是轻步（上下文增量 < 60k）。

**压之前先看时机**：上一步已收尾（`handoff.md` 齐、`state` 为终态），且 `codebuddy ps` 显示无活跃 session；有活跃进程先 `codebuddy kill`，同目录禁止双写。

**三步顺序不能反**：

1. 先确认/覆盖写 `handoff.md`（六段见 4.1），并把约束与剩余待办写进 `progress.json`；
2. 记基线并压缩：`JSONL="$HOME/.codebuddy/projects/<cwd 斜杠转横线>/<session-id>.jsonl"`，先 `grep -c cb_summary "$JSONL"` 记数，再发 `codebuddy -p "/compact" --model "$MODEL" --port 0 --dangerously-skip-permissions --session-id {业务方向名}`；
3. 下一张卡前置加一条：先读 `handoff.md` 与 `progress.json`，**复述关键约束与待办 ≤5 行**，复述无误再动代码（避免挤占 300 秒轻步）。

**判据**：`--output-format text` 下 `/compact` 的 stdout 为空、`rc=0`，不能拿 stdout 判成败；只认 jsonl 里 `cb_summary` 计数是否 +1。jsonl 是只追加、不删的，压过多次文件依然很大，**文件大小不作判据**。

**边界**：摘要只压对话过程，压不动粘贴的原文、日志、diff，且有损；关键约束只认文件，不认摘要。阈值相对窗口取 `min(120k, 当前档窗口×0.6)` —— 模型每次实时选档，窗口随之变。

**换新 session 的合法条件（满足任一）**：压完 `cb_summary` 未 +1、压了也没变化；摘要长度仍 ≥ 窗口×0.4（前缀税已经压不回来）；Worker 复述漏关键约束；换到无关模块。这四条之外一律续用原 session。

**换 session 不等于重新探索**：新 session 的首卡必须附本任务的 `handoff.md`（六段）、`progress.json` 与关键 `log_path`，并只允许打开这些路径；禁止全仓 `grep -r`、禁止 `git log` 考古、禁止重读仓库来「重建理解」。历史细节按需从 `log_path` 取，不预先灌进上下文 —— 复用已有结论，不重建同一份上下文。

## 5. 启动命令（Router 执行）

Bash 工具 `run_in_background: true` 启动。Worker 唯一引擎是 CodeBuddy。`{...}` 是占位符，提交前替换。

```bash
# 1. 生成任务目录，并记下本步截止时刻（超时的单一事实源）
TASK_ID="$(date +%Y%m%d-%H%M%S)-{slug}"
DIR="$PWD/.cbs/$TASK_ID"
mkdir -p "$DIR"
DEADLINE=$(( $(date +%s) + {本步超时秒数} ))

# 2. 选档（详见第 11 节）：实时取输出首档，限额档由 .cbs/limited.txt 自动剔除
MODEL_LINE="$(scripts/best_model.sh)"
MODEL="$(printf '%s' "$MODEL_LINE" | awk '{print $1}')"
RATE="$(printf '%s' "$MODEL_LINE" | awk '{print $2}')"

# 3. 记账（详见 4.4）并启动
scripts/ledger.sh start --task "$TASK_ID" --model "$MODEL" --rate "$RATE" --session "{业务方向名}"
codebuddy -p "{任务描述 + 5.1 进度契约，状态文件路径写 $DIR/progress.json}" \
  --model "$MODEL" \
  --port 0 --autocompact auto --dangerously-skip-permissions --output-format text \
  --session-id {业务方向名} >"$DIR/task.log" 2>"$DIR/task.err"
echo "rc=$?" >"$DIR/task.done"
```

重派前先 `codebuddy ps` 确认上一跑已停，没停就 `codebuddy kill`，否则同目录双写。

**派发打屏（写死）**：每次派发必须在回复正文打一行，含 `task-id`、模型名、倍率、`session-id`、预计时长，例如：

`第 N 步已派出 | task-id=<task-id> | model=<档id> | rate=<倍率> | session-id=<业务方向名> | 预计时长 <X> 分钟`

用户明确点名某档时，在该行末尾加「用户点名」。

### 5.1 进度契约（拼在任务描述末尾，路径填绝对路径）

`{DIR}` / `{task-id}` 实际替换成第 5 节算出的 `$DIR` 和 `$TASK_ID`，Worker 只认写进去的绝对路径。

```
进度契约（必须遵守）：在 {DIR}/progress.json 维护唯一状态文件：
{"state":"running|success|failed|waiting_for_clarification","phase":"planning|implementing|running_tests|reviewing","updated_at":"{ISO}","events":[{"time":"{ISO}","session":"main","type":"phase|progress|test|error|summary","message":"一句话","read":false,"log_path":"","evidence":{"artifacts":["产物路径"],"revision":"<commit 或文件 sha>","exit_code":0,"fail_items":[],"usage":{"input":N,"output":N,"cache_read":N},"session_advice":"reuse|new"}}]}
1. 方案确认后写第一条 phase 事件；阶段切换、子任务完成、测试变化、失败、结束各追加一条。
2. 子 Worker 只向主 Worker 汇报一句话，主 Worker 统一写入；完整输出写独立文件，log_path 填路径。
3. 高频内部动作不写；结束追加 summary 事件，state 置 success 或 failed。
4. summary 事件必填 evidence（六个必填键见 3.1）；Router 只认字段验收，缺字段按第 7 节打回补字段。
```

## 6. 工作流（18 步）

1. **用户 → Router**：收到原始需求，Router 原话完整保留。
2. **Router 提约束**：从原话轻量提取关键约束与必须覆盖的测试点，不重写需求。
3. **Router 判歧义**：有关键歧义就向用户澄清，没有就往下走。
4. **Router 拆步**：切成有序步骤，一步一个可独立验收的产出，按依赖排先后；实现步预估 ≤10 分钟（600 秒），验证 / 构建 / 迁移步预估 ≤15 分钟（900 秒，必须独立一步、独立一张卡），只读扫描 / 小文档改动等轻步 300 秒（见 12.2）；超了再切。步骤清单只在 Router 手里，不发给 Worker。
5. **Router 派第 N 步**：派发前按第 11 节实时选档（限额档由 `.cbs/limited.txt` 自动剔除），再按第 5 节建目录、记截止时刻 `DEADLINE`、记账并拼契约（含 12.3 开工前置三句）；任务描述写明「本次只做第 N 步：<内容>，本步超时 X 秒，不要动其它步骤」，后台启动，按第 5 节打屏。没选档不派发，一次只派一步。
6. **主 Worker 出方案**：重步骤（见 12.1）先只写本任务目录的 `plan.md`（≤1 页、四段：要改哪些文件 / 改法思路 / 测试点 / 风险），**不写代码**；写一条 `phase` 事件后把 `state` 置 `waiting_for_clarification` 停住等审。轻步骤直接给方案 + 测试点清单 + 内部打算（单 / 多 session）+ 风险，只回结论，不贴代码不长篇解释。
7. **Router 审方案**：重步骤读 `plan.md` 审（对照原话和步骤清单查偏离与漏项，测试点是否覆盖正常 / 异常 / 边界，并发边界是否合理）；同意就让 Worker resume（见第 8 步）。轻步骤按原流程审结论。两种都只指缺口不重新设计；同一问题最多往返一次，仍不一致交用户。
8. **主 Worker 初始化状态 / resume**：建（或续写）`progress.json`，写首条 `phase` 事件，`read=false`；重步骤等 Router 审过 `plan.md` 后，追加一条 `phase` 事件并把 `state` 从 `waiting_for_clarification` 改回 `running`，**改回 `running` 后才动代码**。
9. **主 Worker 决定并发**：强依赖串行；模块边界清楚、接口稳、可独立测试则并发。派几个、怎么切由它定，Router 不指定数量、不写子 Worker 的 prompt。
10. **子 Worker 汇报**：完成子任务后向主 Worker 报一句话。
11. **主 Worker 汇总写入**：把子 Worker 进度和自身阶段进展追加进 `events`（`read=false`），必要时更新 `state` / `phase` / `updated_at`。
12. **Router 阻塞等**：`progress_poll.sh --file "$DIR/progress.json" --final-only --timeout <min(剩余, 290)>`，阻塞到终态 / 停滞 / 该次 timeout（口径见第 10 节）；累计到 `DEADLINE` 按 12.4 处置。
13. **Router 打屏**：把这一轮拿到的事件按时间戳列成时间线写进当轮回复正文（用时、每步做了什么、结果），不重新总结、不改写原话；普通进度不读日志。脚本输出只在工具结果里，不抄进正文等于没打屏；拿到就必须打屏，不许静默接着调下一个工具。
14. **Worker 实现与相关自测**：实现步只跑与改动相关的单测或编译，禁全量测试；失败自行定位修复，关键结论继续写入 `progress.json`。
15. **主 Worker 收尾本步**：先覆盖写 `handoff.md`（≤40 行、固定六段，见 4.1），再追加带 `evidence`（六个必填键齐全，见 3.1）的 summary 事件，`state` 置 `success` 或 `failed`，附日志路径。
16. **Router 收结果**：读到终态（或 `STALE` / `TIMEOUT`）判清成功、失败还是卡住，跑 `ledger.sh end --task "$TASK_ID" --result <success|failed|timeout> --note "<一句话>"` 记入账本。
17. **Router 验收本步**：通过 → 回本流程第 5 步派下一步；不通过 → 打回同一步，缺口一次说透；超时或停滞 → 让 Worker 缩小范围或再切细，不整任务重派。全部步骤通过才算任务结束。
18. **Router 收尾**：成功概括完成内容；失败说明失败点与日志路径；证据不足要求补证；需求歧义再澄清；停滞或事件矛盾读相关日志片段复核。正常通过不逐条核对测试。

## 7. 异常处理

| 异常 | 谁 | 处理 |
|---|---|---|
| 需求关键歧义 | Router | 暂停，澄清后再交 Worker |
| 方案审核不通过 | Router → Worker | 指具体缺口，主 Worker 修订；同一问题最多往返一次，仍不一致交用户 |
| Worker 未出 plan.md 就改代码 | Router | 立即叫停，要求先补 `plan.md` 并停住等审；补审前不许继续改 |
| 测试失败 | Worker | 自行定位修复；Router 只在最终或反复失败时读日志片段复核 |
| 模型限额 / 限流（429） | Router | 把该档追加进 `$PWD/.cbs/limited.txt`（去重）后重跑选档（见第 11 节）；全部档不可用则停下告知用户等额度重置 |
| 用户说看不到进度 | Router | 先查是否漏抄 poll 输出（见第 10 节），补抄后继续 |
| 某步超时 / 停滞 | Router | 读状态和日志尾部定位，查上一跑是否还活着；处置动作见 12.4 |
| 回执缺 evidence | Router | 打回同一步补字段（见 3.1），不去读日志猜；同一问题最多往返一次 |
| 某步验收不通过 | Router | 打回同一步，缺口一次说透；同一问题最多往返一次，仍不过交用户 |
| 长时间无新事件 | Router | 输出 `STALE=` 后读状态判卡点 |
| 事件矛盾 | Router | 读对应 `log_path` 复核 |
| 多写者冲突 | Worker | 主 Worker 统一写；必须多写时加文件锁，锁只覆盖读 → 追加 / 标记 → 写回 |
| 进程已结束但未到终态 | Router | 兜底以 `task.done` 的 `rc=` 和 `task.log` 尾部为准 |
| session 上下文过长 | Router | 按 4.5 续命：先落 `handoff.md` 与 `progress.json` → 发 `/compact` → 要求复述；压不动才换新 session |

## 8. 人工介入边界

只有四种情况找用户：需求歧义需澄清、方案或判断持续分歧、连续失败无法自修复、最终结果需确认。

进度不用用户追问：Router 轮询脚本捞事件，把结果打屏汇报给用户，其余由 Worker 自动推进。

## 9. Token 控制

| 行为 | 谁 | token 影响 | 做法 |
|---|---|---|---|
| 阻塞等待 | 轮询脚本 | 几乎不耗 | 脚本承担，Router 不空转 |
| 收尾一次性捞未读 | 轮询脚本 | 极少 | 只传一句话事件 |
| 转发普通进度 | Router | 少 | 原样转发，不总结不读日志 |
| 读日志片段 | Router | 较低 | 仅失败、停滞、矛盾、结束时读，按本表「Router 读数截断」执行 |
| 反复理解上下文 | Router | 较高 | 靠 `progress.json` 已确认结论复用 |
| Router 读数截断 | Router | 高 | 看任何工具输出、日志、文件前先截断，最多 30 行或 2KB；不读整篇 SKILL、设计文档、diff、全量测试日志；要看结论只取尾部与关键行 |

### 9.1 禁止运行期热改脚本

`.cbs` 目录与 `scripts` 目录下的脚本、契约、模板，禁止在任务执行中间手改；要改就走分支提交再重新派发；正在跑的批次继续用派出时的版本。

## 10. 轮询脚本

```bash
scripts/progress_poll.sh --final-only --timeout 290 --stale 300   # 每步的标准用法
scripts/progress_poll.sh --file "$PWD/.cbs/{task-id}/progress.json" --final-only --timeout 290
```

- 输出：每条未读事件一行 `[{task-id}] [HH:MM:SS] [session] [type] message`，有日志附 `log=...`；捞到即原子标 `read=true` 写回。
- 返回码：0 = 拿到事件或到达终态（终态另起一行 `[{task-id}] STATE=...`）；2 = 超时（`TIMEOUT=秒`，**同时带出期间所有事件**）；3 = 停滞（`[{task-id}] STALE=秒 state=...`，同样带事件）；4 = 目录下没有任何任务（`NO_TASK`）。
- 参数：`--file` / `--dir`（默认 `./.cbs`）、`--interval`（默认 5）、`--timeout`（脚本默认 900，0 不限；Router 每步调用必须显式传 ≤290，见下）、`--stale`（默认 300，0 关闭）、`--once`、`--final-only`。
- **`--final-only`（每步标准用法）**：一直等到终态、停滞或超时，中途有事件也不返回、不标已读；返回时一次性捞出全部未读事件，超时和停滞也带事件。单次 `--timeout` 不超过 **290 秒**（Bash 工具上限 300 秒），长步骤分几次调、每次传剩余秒数。Router 每步必须带 `--final-only`；不加会退化成有事件就返回的短轮询，禁止。
- **打屏义务**：脚本只写 stdout，落在 Router 的工具结果里，用户界面看不到。Router 必须把原文抄进当轮回复正文。没抄 = 用户侧空白，跟脚本是否执行无关。

## 11. 选档脚本

**唯一选档口径**：每次派发都实时跑 `scripts/best_model.sh` 取输出首档，即「**当前可用的最低单价档（倍率最低）**」。不按能力挑、不按性价比挑、不许缓存上次结果、不许写死任何模型名或倍率；唯一例外是用户明确点名某档时以点名为准，并在派发打屏那行注明「用户点名」。倍率只代表计费成本、不代表能力，对外汇报统一用「单价最低的可用档」这个词，禁止把它表述成按性价比或能力最优来选。

不跑就用 codebuddy 内置兜底档 default（全表倍率最高），禁止。

```bash
scripts/best_model.sh                                  # 输出首档 "<档id> <倍率>"，派发只认这一行
scripts/best_model.sh --list                           # 全量，按倍率升序（排障用）
scripts/best_model.sh --exclude <档id1>,<档id2>        # 临时剔除，可重复给
CB_MODEL_EXCLUDE="<档id1>,<档id2>" scripts/best_model.sh
scripts/best_model.sh --exclude-file <path>            # 从文件读剔除清单
CB_MODEL_EXCLUDE_FILE=<path> scripts/best_model.sh     # 环境变量等价写法
```

- 限额文件化：`$PWD/.cbs/limited.txt` 存在时自动读取，一行一个档 id，`#` 开头为注释、空行忽略；与 `--exclude` / `CB_MODEL_EXCLUDE` 命中的档合并剔除。某档撞 429 / 限额后，Router 把该档追加进 `$PWD/.cbs/limited.txt`（去重，别重复追加），再重跑选档；不靠记忆传 `--exclude`：
  `grep -qxF "$MODEL" .cbs/limited.txt || echo "$MODEL" >> .cbs/limited.txt`
- 取数：候选集来自 `codebuddy --help` 中 `--model` 行的 `Currently supported:(...)`，每次实时探测；倍率来自 `~/.codebuddy/local_storage/entry_*.info` 的 `models[].credits`（形如 `"x<倍率> credits"`）。离线自测可用 `CB_MODEL_WHITELIST` 覆盖候选集。
- 排序：剔除黑名单（含 limited.txt）→ 倍率升序 → 同倍率按 CLI 原顺序 → 读不到倍率的排最后。
- 接进派发：`MODEL_LINE="$(scripts/best_model.sh)"`，`$MODEL` / `$RATE` 取同一行的两列，再 `--model "$MODEL"`。
- 退出码：0 正常；1 取不到实时白名单（不回退缓存，直接停）；2 参数错误；3 过滤后无可用档（不派发，告知用户等额度重置）。
- 派发打屏与记账见第 5 节、4.4。

## 12. 步骤拆分与超时

一句话：**Router 拆步、定超时、串行派；主 Worker 管内部并行。**

### 12.1 怎么拆

- 一步 = 一个可独立验收的产出（改动可见、相关单测或编译通过，或独立验证步的全量测试通过），不是"一个文件"，也不是"一个想法"。
- 按依赖排先后，后一步用前一步的产物；写集重叠的步骤必须串行。
- 实现步预估 ≤10 分钟，验证 / 构建 / 迁移步预估 ≤15 分钟（秒数与允许动作见 12.2）。估不准就按"最小可验证切片"切，切完还大就再切。
- 步骤清单只存在 Router 对话里，不进 `progress.json`，不整串发给 Worker。

**重步骤与轻步骤**（决定要不要走 `plan.md` 闸门，满足任一即算重步骤）：

| 类型 | 判定 | `plan.md` 闸门 |
|---|---|---|
| **重步骤** | 涉及设计取舍、跨多文件编码、文档或 MR 生成、预估超过 10 分钟 | 必须先只写 `plan.md` 停住等审；Router 审过才 resume |
| **轻步骤** | 单文件小改、纯配置调参 | 不走闸门，直接实施 |

### 12.2 超时怎么定

| 类别 | 步骤类型 | 预估 | 本步超时秒数（写进任务描述） | 允许动作 / 禁止动作 |
|---|---|---|---|---|
| **实现步** | 单模块改动 + 相关自测 | ≤10 分钟 | **600** | 只跑与改动相关的单测或编译，控制在 1~2 分钟内；**禁全量测试、禁回归、禁 install_verify** |
| **验证步 / 构建步 / 迁移步** | 全量测试 / 构建 / 迁移脚本 | ≤15 分钟 | **900** | 必须**独立一步、独立一张卡**；跑全量测试、回归、install_verify、构建或迁移 |

只读扫描 / 找问题 / 小文档改动等轻步给 300 秒，同样不跑全量测试、构建或迁移。

**什么时候才拆验证步**（满足任一才拆；小改中改不拆，避免每步都变成「实现+测试」）：

1. 实现预估超 15 分钟；
2. 全量测试或 install_verify 本身超 3 分钟；
3. 跨模块多文件大改；
4. 需要回归验证。

**验证步失败或超时怎么办**：另开一个只修失败项的修复步（按实现步 600 秒，只跑相关单测），修复不塞回验证步；修完再独立开验证步复验。

- 秒数口径：任务描述里的「本步超时 X 秒」是本步墙钟上限，不是 `progress_poll.sh` 的单次 `--timeout`；`progress_poll.sh` 单次 `--timeout` 取 `min(剩余本步超时, 290)`（Bash 工具上限内最大值），多次阻塞累计到 `DEADLINE` 按 12.4 处置。
- 真长任务（视频生成、批量转码、镜像构建）不塞进 15 分钟：拆成"提交任务 → 查结果"两步，第二步作为独立验证 / 构建步给 900 秒上限，超过则继续拆成多次查结果。

### 12.3 任务描述模板

**任务卡篇幅硬上限**：任务描述 ≤30 行且 ≤2KB，只写要做什么、超时、必读路径、3~5 条硬约束、回执格式、验收字段；实现细节写进文件名与路径让 Worker 自己读，不把细则塞进卡里。

```
本次只做第 {N} 步：{这一步要达成的产出}
本步超时 {X} 秒（实现步 600 / 验证步 900 / 轻步 300）。
实现步禁全量测试、禁回归、禁 install_verify，只跑与改动相关的单测或编译（1~2 分钟内）；全量测试放独立验证步。
开工前置三句（见 4.2）：
1. 开工先读本任务目录的 handoff.md，只按它列出的路径打开文件；
2. 禁止全仓 grep -r、禁止大范围 git log 考古；
3. handoff.md 缺项就在 progress.json 写一条 type=error 事件说明缺什么，不要自己补。
重步骤先只写 plan.md 停住等审（见 12.1 / 第 6 节第 6~8 步），审核通过再实施；轻步骤直接实施。
不要动其它步骤；state 置 success/failed 前必须覆盖写 handoff.md（≤40 行，六段见 4.1），再追加 summary 事件并把 state 置 success/failed。

回执格式（逐条 PASS/FAIL + evidence，Router 验收只认这些字段）：
- 逐条列出回执项 A1 / A2 / ... 的 PASS 或 FAIL，带行号；
- summary 事件必须带 evidence：artifacts / revision / exit_code / fail_items / usage{input,output,cache_read} / session_advice（结构见 3.1、样例见 5.1，缺字段按第 7 节打回）。
{进度契约，见 5.1}
```

### 12.4 超时或停滞时

- `TIMEOUT`（退出码 2）/ `STALE`（退出码 3）先读 `progress.json` 和日志尾部判卡点，**再查上一跑进程死没死**（`codebuddy ps`，或按 `task-id` 找进程）。
- 还活着：二选一 —— 延长一轮（最多再等一个超时周期），或 `codebuddy kill <id>`（`task.log` / `task.err` 留作证据）。**确认上一跑停了才允许重派**，否则同目录双写、状态互相覆盖。
- 已结束：按 `task.done` 的 `rc=` 和日志尾部定性，再决定动作。
- 动作只有三种：要求 Worker 缩小本步范围、本步再切细重派、本步判失败计入结论。不整任务重派，不原地死等。
- 验证步失败或超时：按 12.2 另开只修失败项的修复步，修复不塞回验证步。
