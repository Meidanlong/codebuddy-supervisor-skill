---
name: harness-supervisor
description: 把本地编码任务交给当前 Harness 的 Worker 执行、Router 只做监督的协作流程。Router = 你当前正在使用的 Harness 平台的编排端：对齐需求、审核方案与测试点、拆有序步骤、定每步超时、串行派发、复核异常；当前 Harness 的 Worker 是唯一执行者：出方案、写代码、跑测试，内部自行决定并行。进度落 <项目根>/.harness-supervisor/state/{task-id}/progress.json，脚本阻塞轮询。用户说"用 hns / harness-supervisor"、"派 Worker 干活"、"监督 Worker 执行"或要求委派本地编码任务时使用。
---

# 驾驭 Harness（harness-supervisor，简称 hns · Router–Worker 协作）

简称 hns。

本 skill 一套流程全机器通用；仓库只保留通用流程、契约与模板。平台适配、命令调研结果、经验 sink 实现、本机数据与凭据只存在于 `local/`（已在 `.gitignore`），换平台或换存储不改流程。

**目录**

1. 角色与铁律
2. 任务目录与文件
3. 状态文件契约
4. 交接与账本
5. session 与上下文
6. Harness 适配层
7. 派发与进度契约
8. 工作流 18 步
9. 步骤拆分与超时
10. 异常处理
11. 人工介入边界
12. Token 控制
13. 自我提升（本地经验沉淀）
14. 脚本

## 1. 角色与铁律

| 角色 | 是谁 | 做 | 不做 |
|---|---|---|---|
| **Router** | 当前 Harness 平台的编排端 | 拆有序步骤并给每步定超时；提取约束与测试点；必要时澄清；审核该步方案与测试点；给并发边界；阻塞等待并打屏进度；每步验收后决定下一步或打回；异常介入 | 重写需求；替 Worker 设计方案、写码、跑测试；指定子 Worker 数量或并行方式；通读全部日志；逐条复核测试；直接对接子 Worker |
| **主 Worker** | 当前 Harness 的主 session | 出方案、列测试点、决定并发并派子 Worker、汇总进度、统一写状态文件、实现与相关自测、写最终结论 | 让子 Worker 绕过自己直接对接 Router |
| **子 Worker** | 主 Worker 派生的 session | 执行独立子任务，向主 Worker 汇报一句话 | 写状态文件；直接回复 Router 或用户 |
| **轮询脚本** | `scripts/progress-poll.sh` | 读状态文件、捞未读事件、按时间排序、原子标已读、检测终态 | 理解与总结 |
| **Harness** | `bash harness.sh` | 派发、选档、查会话文件、查进程、杀进程、压缩的唯一入口 | 判断模型能力、记历史选择 |
| 用户 | — | 发原始需求；歧义、分歧、连续失败时做最终判断 | 定时追问进度——进度由 Router 轮询、打屏、汇报 |

脚注：各角色对应当前 Harness 平台；换平台即换对应角色，规则不变。

与领域 skill 的分工：领域 skill 定「做什么、验收标准」；hns 定「怎么派发、怎么等、怎么记状态、怎么验收格式」。自带完整 Worker 编排的 skill 只复用 hns 的选档、任务目录、进度契约与等待脚本，不重复套 18 步。

### 1.1 六条铁律

后面各节都是这六条的展开，冲突时以本节为准。

1. **Router 拆步、串行派**：一次只派一步，上一步验收通过才派下一步；实现步预估 ≤10 分钟，验证 / 构建 / 迁移步上限 15 分钟（秒数与允许动作见第 9 节）。
2. **Worker 内部并行归 Worker**：Router 只划"哪些文件不能并行改"的边界，不指定 session 数和切法。
3. **一个任务一个状态文件**：`<项目根>/.harness-supervisor/state/{task-id}/progress.json`。
4. **等待靠脚本、进度必须打屏**：用 `--final-only --timeout <min(剩余,290)>` 阻塞到终态 / 停滞 / 超时，禁止 `sleep` 空转、禁止拆成短轮询；脚本输出要抄进当轮回复正文，用户才看得见（见第 7 节）。
5. **子 Worker 不直连 Router**：只向主 Worker 汇报，由主 Worker 统一写状态文件。
6. **一次规划到底，不许留尾巴**：用户提出的要求必须先**整条枚举成步骤全集**，一次规划到"原始要求的每一项都有落地证据"，收尾的验证步、提交、推送、文档同步都要算进全集，不许做到一半就交付、不许把剩余项写成"下一轮再说"。唯一允许中停的情况是有必须用户拍板的决策点（口径冲突、破坏性操作、不可逆动作）：此时把其余步骤全部推完，只在那一个点上停，并一次说清停它的原因与代价。回复里出现"还剩 N 项没做"即视为本任务未完成，不得宣称已落地。
7. **验收要完全验证**：验收不看"单测绿 / health UP / 接口 200"，只看一张逐条断言表——把用户原话拆成的每一条写成可执行命令，在真实数据与真实环境上跑出 PASS/FAIL，`must` 全绿才算通过。契约见 [references/verification-contract.md](references/verification-contract.md)，执行用 `scripts/verify-matrix.sh`。凡是带分支的规则（等级、配额、权限、计费、状态机、灰度）必须做数据级验证；抽样不算覆盖；`must` 不许降级成 `nice` 来放行；只在回复里说"已验证"而不附这张表，按未验证处理。

### 1.2 对外交付与禁止事项

- Router 是唯一对外交付角色，只转述 Worker 已验收的结论；禁止伪造结果、禁止替 Worker 补写未验证的细节。
- 方案未定稿不派大规模卡：重步骤的 `plan.md` 未审过前，只停在方案态，不许开工（见第 2 节、第 7 节）。
- 完成判定按第 1.1 节第 6 条：拿用户原始要求逐条对表，每条都要指到已完成的步骤与证据；对不齐就是没做完，先说差什么、为什么差，不许用"已落地 X 条"的说法把残缺交付包装成阶段性成果。
- 完成判定还要按第 1.1 节第 7 条：每条要求的证据必须是 `verify.tsv` 里对应的断言 + `verify.md` 里的 PASS 行。单测数量、接口状态码、部署成功的截图都不算证据；`must` 有失败就不得宣称完成。

## 2. 任务目录与文件

任务根 = `<项目根>/.harness-supervisor/state/`，一任务一目录：`<项目根>/.harness-supervisor/state/{task-id}/`；`<项目根>/.harness-supervisor/` 下另有全任务共用的 `ledger.tsv`；撞限额的档记在本机层 `local/limited.tsv`（账号级、带时间戳，见第 6 节）。

| 文件 | 谁写 | 谁读 | 作用与时机 |
|---|---|---|---|
| `prompt.md` | Router | Worker | 本步任务卡正文（≤30 行且 ≤2KB，见第 7 节）；派发时写 |
| `spec.md` | Router 或 Worker | Worker | 本步规格与验收输入；开工前置 |
| `progress.json` | 主 Worker | Router、轮询脚本、Worker | 唯一状态文件与事件流（见第 3 节）；方案确认后建，阶段切换 / 子任务完成 / 测试变化 / 失败 / 结束各追加 |
| `task.log` | `bash harness.sh run` 重定向 | Router（用 `bash harness.sh result --out <file> --lines 20` 读尾部） | 标准输出日志；派发启动时落盘 |
| `task.err` | `bash harness.sh run` 重定向 | Router（用 `bash harness.sh result --out <file> --lines 20` 读尾部） | 标准错误日志；派发启动时落盘 |
| `task.done` | `bash harness.sh run` | Router | 记 `rc=` 退出码，终态兜底依据；进程结束后写 |
| `plan.md` | 主 Worker | Router | 重步骤开工前的方案闸门：≤1 页，四段——要改哪些文件、改法思路、测试点、风险；重步骤开工先写、不写代码，Router 审过才 resume |
| `handoff.md` | 主 Worker | 下一个 session | 给下一个 session 的交接（六段见第 4 节）；`state` 置 `success`/`failed` 前覆盖写，≤40 行 |
| `ledger.tsv` | `scripts/ledger.sh` | Router | 全任务共用派发账本（8 列，见第 4 节）；`start` 派发后、`end` 收结果时各追加一行 |
| `verify.tsv` | Router | Worker、`scripts/verify-matrix.sh` | 完全验证断言矩阵（TAB 四列：级别 / 断言 / 命令 / 期望，见 [references/verification-contract.md](references/verification-contract.md)）；完全验证步开工前写 |
| `verify.md` | `scripts/verify-matrix.sh` | Router | 完全验证结果表；必须进 summary 事件的 `evidence.artifacts` |
| `verify-logs/` | `scripts/verify-matrix.sh` | Router（仅 must 失败时读） | 失败条目原始输出，按序号命名，不整篇贴进 JSON |
| `<skill>/local/limited.tsv` | Router 写，选档脚本读 | `bash harness.sh limit --model <档id> [--until <epoch>]` 记，`--list` 查 | 撞限额的档，一行 `<档id><TAB><ts>[<TAB><until_epoch>]`；有 until 按 until 判，无 until 按 ts+TTL 判，until 已过即恢复选档。账号级（不是项目级）；TTL 单一真相在 `local/local-settings.conf`，见第 6 节 |

- `{task-id}` 由 Router 派发时生成：`$(date +%Y%m%d-%H%M%S)-{slug}`（如 `20261221-113500-fix-login`）。它是单次任务级的、每次唯一；`--session-id`（业务方向名）是跨任务复用的，两者别混。
- `--session-id` 由 Router 定：取业务方向名（如 `pet-video`），不带时间戳、不等于 `{task-id}`。复用还是新起也由 Router 定：打回同一步重跑 → 复用（Worker 要记得刚改了什么）；同方向连续步 → 复用（省重新读代码）；换到无关模块 → 换新名；历史过长不换名，按第 5 节判定。同一任务内不中途改名。
- 任务描述里给**绝对路径** `<项目根>/.harness-supervisor/state/{task-id}/progress.json`；Worker 只维护这一个状态文件；`plan.md`（重步骤方案闸门，≤1 页四段）与 `handoff.md`（给下一个 session 的交接，≤40 行六段）由主 Worker 另写。
- 多任务并行各写各的 `progress.json` 和 `handoff.md`；同一仓库同时改代码先用 `git worktree` 隔离目录；只读任务或不同子项目可直接并行。
- 一次轮询全部任务：`scripts/progress-poll.sh --dir "<项目根>/.harness-supervisor/state/"`，输出带 `[{task-id}]` 前缀。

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
      "log_path": "",
      "evidence": {
        "artifacts": ["产物路径"],
        "revision": "<commit 或文件 sha>",
        "exit_code": 0,
        "fail_items": [],
        "usage": {"input": 0, "output": 0, "cache_read": 0},
        "session_advice": "reuse"
      }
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
| `evidence` | 可选对象，**summary 事件必填**；六个必填键与结构见 [references/task-card.md](references/task-card.md) |

### 3.2 写入规则（Worker 遵守）

1. 主 Worker 统一写；子 Worker 只汇报一句话。确需多写就加文件锁，锁只覆盖「读 → 追加 / 标记 → 写回」，不包模型推理。
2. 事件只放一句话结论；完整测试输出和堆栈写独立文件，JSON 只留 `log_path`。
3. 高频内部过程不写，只记阶段切换、子任务完成、测试数量变化、失败、结束。
4. summary 事件必须带 `evidence`，六个必填键见 [references/task-card.md](references/task-card.md)；缺任一视为回执不完整，Router 打回补字段，不读日志猜。

### 3.3 终态判定

- `state` 为 `success` / `failed` / `waiting_for_clarification` 即终态，轮询脚本另起一行输出 `[{task-id}] STATE=...`。
- `TIMEOUT`（退出码 2）、`STALE`（退出码 3）不是终态，按第 7 节处置；`NO_TASK`（退出码 4）表示目录下没有任何任务。

## 4. 交接与账本

### 4.1 handoff.md（给下一个 session 恢复）

每步 `state` 置 `success` / `failed` **前**，主 Worker 必须覆盖写本任务目录下的 `handoff.md`：不是追加、**≤40 行**、只写结论与路径、禁止贴代码或复制整段日志。下一个 session 只靠它恢复，不重扫全仓。固定六段，缺一不可；段内无内容写「无」，不许删段：

| 段 | 内容 |
|---|---|
| `## 仓库` | 绝对路径 / worktree / 分支 / HEAD |
| `## 改动` | 只列被动过的文件：路径 + 一句话，禁止贴代码 |
| `## 口径` | 本步确认的规则 + 依据链接 |
| `## 否掉` | 试过但否决的方案及原因 |
| `## 下一步` | 要做什么 + 禁止碰的目录 |
| `## 验证` | 一条命令 + 期望输出 |

一次冷启动读全仓 ≈ 几十万 token（按当前付费档倍率估算，一次约十几积分，随倍率变动）；读一份 `handoff.md` ≈ 2k token（积分随当前档倍率变动，远低于重读全仓）。交接文件就是把「重读全仓」换成「读一份交接」。

### 4.2 开工前置三句（写进任务描述模板，见第 7 节）

1. 开工先读本任务目录的 `handoff.md`，只按它列出的路径打开文件；
2. 禁止全仓 `grep -r`、禁止大范围 `git log` 考古；
3. `handoff.md` 缺项就在 `progress.json` 写一条 `type=error` 事件说明缺什么，不要自己补。

### 4.3 ledger.tsv（派发账本）

`<项目根>/.harness-supervisor/ledger.tsv` 所有任务共用一份，一行一次派发阶段，TSV 字段固定 8 列：时间、task-id、阶段(start/end)、模型、倍率、session、结果、一句话。`<项目根>/.harness-supervisor/` 目录不存在时脚本自动创建；字段里的 tab 或换行会被替换成空格。

```bash
scripts/ledger.sh start --task "$TASK_ID" --model "$MODEL" --rate "$RATE" --session "{业务方向名}"
scripts/ledger.sh end   --task "$TASK_ID" --result success --note "第 N 步验收通过"
```

- `$MODEL` / `$RATE` 来自本次 `bash harness.sh model` 同一行（见第 6 节）；用户点名以点名为准。
- Router 派发成功、拿到 task-id / 模型 / 倍率 / session 后立即 `start`；读到终态或判超时后 `end`（`--result` 取 `success` / `failed` / `timeout`）。
- 账本只记派发与结果，不替代 `progress.json` 的运行时事件流。

## 5. session 与上下文

### 5.1 默认复用与三档判据

同一工作任务的延续或迭代，默认沿用原 session，不新开。按可观测状态分三档，不看累计 token 绝对值：

| 档 | 状态判据 | 动作 |
|---|---|---|
| **空档** | 该 session 还没跑过步、或没用过几轮 | 直接复用，无额外动作 |
| **常规** | 引擎自动压缩仍能把上下文维持在可用范围 | 继续复用，压缩由引擎按自身阈值决定，Router 不干预 |
| **满档** | 出现 5.2 任一条可观测事实 | 才换新 session |

改到新目录不等于换工作任务 —— 同一任务延续仍沿用原 session；打回同一步重跑一律复用原 session（Worker 要靠上下文记得刚改了什么）。

### 5.2 换 session 的四条合法条件（满足任一）

即「引擎已经尽力之后仍然不行」的可观测事实：

1. 引擎自动压缩后，下一次调用仍立刻触发压缩（连续两次调用都压）；
2. 引擎摘要已占据上下文的大头、且该 session 每轮都在重复带前缀；
3. Worker 复述漏关键约束；
4. 换到无关模块。

这四条之外一律续用原 session。

### 5.3 换 session 不等于重新探索

新 session 的首卡必须附本任务的 `handoff.md`（六段）、`progress.json` 与关键 `log_path`，并只允许打开这些路径；禁止全仓 `grep -r`、禁止 `git log` 考古、禁止重读仓库来「重建理解」。历史细节按需从 `log_path` 取，不预先灌进上下文 —— 复用已有结论，不重建同一份上下文。

### 5.4 压缩交给引擎

压缩交给 Harness / 模型自己判断（引擎默认阈值自动压缩），Router 不主动触发压缩；session 只按三档判据与四条合法条件决定复用还是换，不因上下文长而主动压缩。长日志一律落 `task.log` / `task.err` 文件，Router 用 `bash harness.sh result --out <file> --lines 20` 只读截断后的尾部（最多 30 行或 2KB），且长日志不作为验收标准，由 Worker 自行实现。

## 6. Harness 适配层

三层结构：**流程**（本 SKILL.md，平台无关）→ **契约与模板**（`references/platform-contract.md`、`references/experience-contract.md`、`assets/`，仓库内）→ **本机实现与配置**（`local/platforms/<id>/`、`local/experience-sinks/<id>/`、`local/local-settings.conf`，全部 gitignored）。仓库不内置任何具体 harness 平台；平台上由 `PLATFORM` 决定。全部交互一律调 `bash harness.sh <子命令>`，全篇禁止直连平台命令；脚本一律以 `bash` 调用，避免 exec 位丢失导致 Permission denied。

加载链：

1. 从环境变量或 `local/local-settings.conf` 读取 `PLATFORM`（环境变量可临时覆盖；未配置则报错提示先初始化，不预设平台）
2. source `local/platforms/<id>/platform.sh` → 提供该平台默认值与可选钩子
3. 若存在 `local/local-settings.conf` → source 覆盖同名变量
4. 解析 CLI 路径并执行子命令

**初始化（Agent 自主调研，不询问用户）**：**第一步先定 `PLATFORM`**——以该机既定用途为准（同一用户不同机器可以不同平台，例如一台用 codebuddy、一台用 Claude Code 走内网网关）；判断顺序是该机既有配置（`~/.claude/settings.json` 里的 `ANTHROPIC_BASE_URL`、shell 里的网关变量、已存在的工具配置目录），再才是 PATH。PATH 里能跑某个 CLI 不等于本机平台就是它，按这个错的平台建完全部交付物要推倒重来。平台定了**先读 `references/platforms/<id>.md`** 再动手，照它写平台实现；没有这份文件就按该 CLI 的 `--help` 自己调研，调研完按同一骨架回写成 `references/platforms/<id>.md`（只写命令规则，不写路径、网关、档位实值）。四件交付物缺一不可：

1. `local/platforms/<id>/platform.sh`（照 `assets/platform-example.sh`）：全部变量；平台支持会话落盘/压缩时必须实现 `platform_session_file` / `platform_compact` 两个钩子——漏了对应子命令会降级或报「未实现钩子」。
2. `local/platforms/<id>/model-picker.sh` 并把 `<ID>_MODEL_PICKER` 指到它；不写 picker 就必须设 `<ID>_MODEL_FALLBACK`，两头都空等于选档不可用。
3. `local/experience-sinks/<id>/experience-sink.sh`（照 `assets/experience-sink-example.sh`）：不建则 `experience` 直接报错，这条最容易漏。
4. `scripts/init-local-settings.sh --platform <id>` 写入 `local/local-settings.conf`（`PLATFORM` + `<ID>_BIN`）。

验证不通过不算初始化完成，八项全过才算：`info`（`bin=` 为绝对路径）、`model`（出档）、`limit --list`、`experience info`、`session-file`、`compact`、`result`、一次真实短派发（返回预期内容且 `rc=0`）。探测失败或命令不可用就如实报告，不编造。

**CLI 路径不写死**：平台适配层只声明「命令叫什么、怎么运行」，装在哪由 `scripts/resolve-command.sh` 在本机自己解析（本机配置路径 → nvm 最高版本 → PATH → 常见安装目录，可用 `HARNESS_BIN_SEARCH_DIRS` 追加目录），解析结果显示在 `info` 的 `bin=` 行；本机配置里的路径失效会自动重探、不阻断，显式 `--bin` 无效则报错退出 2。

**平台固定**：`PLATFORM` 一旦在本机 `local/local-settings.conf` 写定，即为本机长期默认，Router 每次开工直接按它跑，**禁止再向用户询问「用哪个平台」**。只有用户明确说要换平台时才改本机配置，改完继续，不动流程文件、不再确认。

八项能力 `info` / `run` / `model` / `session-file` / `ps` / `kill` / `compact` / `experience` 与新增 `limit` / `result`，子命令参数、变量契约（`PLATFORM`、`<ID>_BIN`、`<ID>_RUN_TEMPLATE`、`<ID>_MODEL_PICKER`、`<ID>_MODEL_BLACKLIST`、`<ID>_MODEL_FALLBACK`、`<ID>_MODEL_LIMIT_TTL`、`<ID>_PROCESS_MATCH`、`<ID>_KILL_COMMAND`、`EXPERIENCE_SINK`）、占位符与如何自接平台，见 [references/platform-contract.md](references/platform-contract.md)；本机可覆写项见 [references/local-settings.md](references/local-settings.md)。`info` 与 `run` 必须检查 `<ID>_BIN`，取不到即非 0 退出；命令细节只在契约文件，流程文件不写平台命令原文。

### 6.1 十个子命令（八项能力 + limit + result）

| 子命令 | 必须做的事 | 输出 |
|---|---|---|
| `info` | 检查 CLI，打印 `default=none` `platform=` `overrides=` `bin=`（解析出的 CLI 绝对路径） | 四行 |
| `run` | 按参数拼出一次非交互派发并启动，stdout/stderr 重定向到指定文件 | 无（前台执行，由外层 Bash `run_in_background: true` 托管） |
| `model` | 输出当前可用的最低单价档 `<档id> <倍率>` | 一行 |
| `limit` | 记 / 查撞限额的档：`--model <档id> [--until <epoch>]` 记一条（不带 `--until` 写两列 `<档id><TAB><ts>`，带 `--until` 写三列 `<档id><TAB><ts><TAB><until_epoch>`；同档覆盖、顺手清过期但不截断已有三列），`--list` 每行显示 `effective <剩余秒>s left` 或 `expired` | 文本 |
| `session-file` | 输出该 session 的会话落盘文件绝对路径 | 一行路径 |
| `ps` | 列出运行中的会话 | 文本 |
| `kill` | 终止指定会话 | 文本 |
| `compact` | 说明自动压缩机制并退出 0 | 文本 |
| `experience` | `add` 写一条本机经验、`info` 打印 sink 与落盘位置、`find` 按需检索已有经验 | 文本 |
| `result` | `--out <file> [--lines N]`，只输出日志尾部（默认 20 行） | 文本 |

`run` 的必选参数：`--prompt-file` `--session` `--out` `--err`；可选：`--model`（不传时 `--model {model}` 整段省略）、`--extra`、`--dry-run`。任何子命令失败必须非 0 退出，并把原因写 stderr。

### 6.2 选档口径（模型阶梯）

**唯一选档口径**：每次派发都实时跑 `bash harness.sh model` 取输出首档，即「**当前可用的最低单价档（倍率最低）**」。按倍率升序排列；不按能力挑、不按性价比挑、不许缓存上次结果、不许写死任何模型名或倍率；唯一例外是用户明确点名某档时以点名为准，并在派发打屏那行注明「用户点名」。倍率只代表计费成本、不代表能力，对外汇报统一用「单价最低的可用档」这个词，禁止把它表述成按性价比或能力最优来选。不跑就用内置兜底档 default（全表倍率最高），禁止。

```bash
bash harness.sh model                                  # 输出首档 "<档id> <倍率>"，派发只认这一行
bash harness.sh model --list                           # 全量，按倍率升序（排障用）
bash harness.sh model --exclude <档id1>,<档id2>        # 临时剔除，可重复给
bash harness.sh model --exclude-file <path>            # 从文件读剔除清单
```

- 限额记录（带时间戳，到期自动恢复）：撞 429 / 限额只说明这一档「此刻」不可用，额度是时间性的，所以不许永久拉黑。限额的判定与记录按下面四条执行：
  - 限额到期时刻由 Router 在上下文里读懂平台返回内容后判定，作为 --until <epoch> 传给 limit；脚本一律不解析 429、不用正则匹配任何平台返回文本——各平台返回格式不同，脚本化解析会误判。返回里给了恢复时间就用它当 until，没给就按 <ID>_MODEL_LIMIT_TTL（默认 1800 秒）。
  - limited.tsv 记录格式改为 <档id>\t<ts>[\t<until_epoch>]：有 until 就按 until 判，无 until 按 ts+TTL 判；until 已过即恢复选档。TTL 单一真相在 local/local-settings.conf，picker 与 limit 都读它，不再依赖父进程 export。
  - blacklist 是"没达到开发标准"的静态剔除，与限额无关，可为空；限额只用带时间戳的记录绕开，禁止久置黑名单。
  - 对外汇报或写交接时，必须说明"到期自动恢复、仍限额就再记一次再取下一档"这个循环。
  某档撞限额后一律用子命令记一条，不要手拼文件、不要靠记忆传 `--exclude`：
  `bash harness.sh limit --model "$MODEL" --until <epoch>`（Router 读懂恢复时间时传 `--until` 写三列；没给恢复时间则不传 `--until`，写两列 `<档id><TAB><epoch 秒>`；同档覆盖、顺手清过期但不截断已有三列）
  记录落在**本机层** `<skill>/local/limited.tsv`（账号级，跨项目共用、gitignored），不是项目根：限流是账号级的，每个项目各存一份既不会共享也不会有人清理。
  选档时自动读该文件，有 until 就按 until 与 now 比，无 until 按 `<ID>_MODEL_LIMIT_TTL` 内剔除（默认 1800 秒，TTL 单一真相在 `local/local-settings.conf`）；until 已过、超过 TTL 的记录、以及只有档 id 没有时间戳的老式记录，一律视为已恢复、自动参与选档，不需要任何人记得去清。`bash harness.sh limit --list` 每行显示 `effective <剩余秒>s left` 或 `expired`，判定与选档同一套。
  若限额记录把候选全剔空，选档脚本忽略限额记录、按倍率重试（stderr 说明命中了哪些档），绝不因为限额卡死任务。
- 取数：候选集、倍率与可用环境变量由本机平台适配实时探测（具体探测方式写在本机 `local/platforms/<id>/model-picker.sh`，不属于通用流程）。排序：先剔明确剔除（`--exclude` / `--exclude-file` / 静态 blacklist）→ 再剔 TTL / until 内的限额记录 → 倍率升序 → 同倍率按 CLI 原顺序 → 读不到倍率的排最后。
- 退出码：0 正常；1 取不到实时白名单（不回退缓存，直接停）；2 参数/CLI 错误；3 **明确剔除**后无可用档（不派发，问用户）。限额记录剔空不返回 3，而是忽略记录重试。脚本不解析 429、不正则匹配任何平台返回文本，到期时刻只由 Router 经 `--until` 传入。
- 接进派发：`MODEL_LINE="$(bash harness.sh model)"`，`$MODEL` / `$RATE` 取同一行的两列；派发打屏与记账见第 7 节、第 4 节。

### 6.3 兼容与新增

新增一个平台不改流程、不提交仓库：按 `assets/platform-example.sh` 在 `local/platforms/<id>/` 创建平台适配与选档脚本，本机配置写 `local/local-settings.conf`；细节见 [references/platform-contract.md](references/platform-contract.md)。

## 7. 派发与进度契约

### 7.1 派发命令形态

Bash 工具 `run_in_background: true` 包住整条 `bash harness.sh run` 命令（外层托管进程，适配层自己前台执行、不 fork 后台）。`{...}` 是占位符，提交前替换。

```bash
# 1. 生成任务目录，并记下本步截止时刻（超时的单一事实源）
TASK_ID="$(date +%Y%m%d-%H%M%S)-{slug}"
DIR="<项目根>/.harness-supervisor/state/$TASK_ID"
mkdir -p "$DIR"
DEADLINE=$(( $(date +%s) + {本步超时秒数} ))

# 2. 选档（见第 6 节）：实时取输出首档，TTL 内的限额档由本机 local/limited.tsv 自动剔除
MODEL_LINE="$(bash harness.sh model)"
MODEL="$(printf '%s' "$MODEL_LINE" | awk '{print $1}')"
RATE="$(printf '%s' "$MODEL_LINE" | awk '{print $2}')"

# 3. 记账（见第 4 节）并启动
scripts/ledger.sh start --task "$TASK_ID" --model "$MODEL" --rate "$RATE" --session "{业务方向名}"
bash harness.sh run --prompt-file "$DIR/prompt.md" --model "$MODEL" \
  --session "{业务方向名}" --out "$DIR/task.log" --err "$DIR/task.err"
```

重派前先 `bash harness.sh ps` 确认上一跑已停，没停就 `bash harness.sh kill <id>`，否则同目录双写。`bash harness.sh session-file --session <业务方向名>` 给出该 session 的会话落盘文件绝对路径。

### 7.2 三拍打屏

脚本输出只落在 Router 的工具结果里，用户界面看不到；Router 必须把原文抄进当轮回复正文，没抄 = 用户侧空白，跟脚本是否执行无关。三拍缺一不可：

1. **派发拍**：派发后立刻在回复正文打一行，含 `task-id`、模型名、倍率、`session-id`、预计时长，例如
   `第 N 步已派出 | task-id=<task-id> | model=<档id> | rate=<倍率> | session-id=<业务方向名> | 预计时长 <X> 分钟`
   用户明确点名某档时在该行末尾加「用户点名」。
2. **进度拍**：每轮 `scripts/progress-poll.sh` 拿到的事件按时间戳列成时间线写进当轮回复正文（用时、每步做了什么、结果），不重新总结、不改写原话；拿到就必须打屏，不许静默接着调下一个工具；普通进度不读日志。
3. **收尾拍**：成功概括完成内容；失败说明失败点与日志路径；证据不足要求补证；并跑 `scripts/ledger.sh end --task "$TASK_ID" --result <success|failed|timeout> --note "<一句话>"` 记入账本（见第 4 节）。

### 7.3 超时、返回码与步骤分档

| 类别 | 步骤类型 | 预估 | 本步超时秒数（写进任务描述） | 允许动作 / 禁止动作 |
|---|---|---|---|---|
| **实现步** | 单模块改动 + 相关自测 | ≤10 分钟 | **600** | 只跑与改动相关的单测或编译，控制在 1~2 分钟内；**禁全量测试、禁回归、禁 install_verify** |
| **验证步 / 构建步 / 迁移步** | 全量测试 / 构建 / 迁移脚本 | ≤15 分钟 | **900** | 必须**独立一步、独立一张卡**；跑全量测试、回归、install_verify、构建或迁移 |
| **完全验证步** | 逐条断言跑真实数据与真实环境（`scripts/verify-matrix.sh`） | ≤15 分钟 | **900** | 必须**独立一步、独立一张卡**，排在交付前；只执行 `verify.tsv` 里的断言并回报实况，禁止 Worker 自行增删断言、禁止只跑抽样、禁止与实现混在同一步 |

只读扫描 / 找问题 / 小文档改动等轻步给 300 秒，同样不跑全量测试、构建或迁移。什么时候才拆验证步（满足任一才拆；小改中改不拆，避免每步都变成「实现+测试」）：① 实现预估超 15 分钟；② 全量测试或 install_verify 本身超 3 分钟；③ 跨模块多文件大改；④ 需要回归验证。验证步失败或超时，另开一个只修失败项的修复步（按实现步 600 秒，只跑相关单测），修复不塞回验证步；修完再独立开验证步复验。

- 秒数口径：任务描述里的「本步超时 X 秒」是本步墙钟上限，不是 `scripts/progress-poll.sh` 的单次 `--timeout`；单次 `--timeout` 取 `min(剩余本步超时, 290)`（Bash 工具上限 300 秒内最大值），多次阻塞累计到 `DEADLINE`。真长任务（视频生成、批量转码、镜像构建）拆成"提交任务 → 查结果"两步，第二步作为独立验证 / 构建步给 900 秒上限，超过则继续拆成多次查结果。
- 标准等待：`scripts/progress-poll.sh --file "$DIR/progress.json" --final-only --timeout <min(剩余, 290)>`，阻塞到终态 / 停滞 / 该次 timeout，中途有事件也不返回、不标已读；Router 每步必须带 `--final-only`，禁止 `sleep` 空转与短轮询。
- 返回码：`0` = 拿到事件或到达终态（`STATE=` 行，见第 3 节）；`2` = `TIMEOUT=秒`（同时带出期间所有事件）；`3` = `STALE=秒 state=...`（同样带事件）；`4` = `NO_TASK`（目录下没有任何任务）。`TIMEOUT` / `STALE` 先读 `progress.json`，用 `bash harness.sh result --out <file> --lines 20` 看日志尾部判卡点，再 `bash harness.sh ps` 查上一跑死没死：活着就延长一轮（最多再等一个超时周期）或 `bash harness.sh kill <id>`，确认停了才允许重派；已结束按 `task.done` 的 `rc=` 和 `bash harness.sh result --out <file> --lines 20` 的日志尾部定性。动作只有三种：缩小本步范围、本步再切细重派、本步判失败计入结论；不整任务重派，不原地死等。
- **限流只在文本里、不在退出码**：模型限额 / 限流（429）只体现在任务文本输出里，不体现在退出码；Router 在上下文里读懂平台返回内容判定到期时刻（给了恢复时间就用作 `--until <epoch>`，没给就按 `<ID>_MODEL_LIMIT_TTL`，默认 1800 秒），用 `bash harness.sh limit --model "$MODEL" [--until <epoch>]` 记一条后重跑选档（见第 6 节）。脚本一律不解析 429、不用正则匹配任何平台返回文本。限额是时间性的：到期自动恢复、仍限额就再记一次再取下一档，直到取到可用档，不需要谁去解封，禁止久置 blacklist。真到全部档都不可用，选档脚本会自动忽略限额记录再试一轮；仍取不到才停下告知用户。
- **禁止运行期热改脚本**：`<项目根>/.harness-supervisor/` 目录与 `scripts` 目录下的脚本、契约、模板，禁止在任务执行中间手改；要改就走分支提交再重新派发；正在跑的批次继续用派出时的版本。

### 7.4 任务卡与进度契约

任务卡模板、evidence 六键与验收写法见 [references/task-card.md](references/task-card.md)，本节不再重复。

## 8. 工作流 18 步

| 步 | 交给谁 | 做什么 / 产物 | 闸门 |
|---|---|---|---|
| 1 | 用户 → Router | 收到原始需求，Router 原话完整保留 | — |
| 2 | Router | 从原话轻量提取关键约束与必须覆盖的测试点，不重写需求 | 不改写需求 |
| 3 | Router | 有关键歧义就向用户澄清，没有就往下走。澄清一次性问齐（问题 ≤3 个），非关键歧义按默认值走并在任务卡注明假设；平台、目录、命名、档位等已固化项一律不问 | 歧义澄清后才继续 |
| 4 | Router | 切成有序步骤，一步一个可独立验收的产出，按依赖排先后；实现步预估 ≤10 分钟（600 秒），验证 / 构建 / 迁移步 ≤15 分钟（900 秒，必须独立一步、独立一张卡），只读扫描 / 小文档改动等轻步 300 秒（见第 9 节）；超了再切。同时把用户原话逐条拆成断言全集写进本任务目录的 `verify.tsv`（一条需求至少一条断言，"每个/全部/各级"必须展开，带分支的规则要有数据级断言，见 [references/verification-contract.md](references/verification-contract.md)），并在步骤清单末尾排一个完全验证步。步骤清单只在 Router 手里，不发给 Worker | 步骤清单与断言矩阵都不进 `progress.json`；断言矩阵没成稿不开工 |
| 5 | Router | 派发前按第 6 节实时选档（TTL 内的限额档由本机 `local/limited.tsv` 自动剔除），再按第 7 节建目录、记截止时刻 `DEADLINE`、`ledger.sh start` 记账、拼任务卡（含开工前置三句，见第 9 节）；任务描述写明「本次只做第 N 步：<内容>，本步超时 X 秒，不要动其它步骤」，后台启动，按第 7 节三拍打屏。产物：`prompt.md` | 没选档不派发，一次只派一步 |
| 6 | 主 Worker | 重步骤（见第 9 节）先只写本任务目录的 `plan.md`（≤1 页、四段：要改哪些文件 / 改法思路 / 测试点 / 风险），**不写代码**；写一条 `phase` 事件后把 `state` 置 `waiting_for_clarification` 停住等审。轻步骤直接给方案 + 测试点清单 + 内部打算（单 / 多 session）+ 风险，只回结论，不贴代码不长篇解释。产物：`plan.md`（重步骤） | 重步骤不写代码，停住等审 |
| 7 | Router | 重步骤读 `plan.md` 审（对照原话和步骤清单查偏离与漏项，测试点是否覆盖正常 / 异常 / 边界，并发边界是否合理）；同意就让 Worker resume。轻步骤按原流程审结论。两种都只指缺口不重新设计；同一问题最多往返一次，仍不一致交用户 | 审过才 resume；同一问题最多往返一次 |
| 8 | 主 Worker | 建（或续写）`progress.json`，写首条 `phase` 事件，`read=false`；重步骤等 Router 审过 `plan.md` 后，追加一条 `phase` 事件并把 `state` 从 `waiting_for_clarification` 改回 `running`，**改回 `running` 后才动代码** | 改回 `running` 才动代码 |
| 9 | 主 Worker | 决定并发：强依赖串行；模块边界清楚、接口稳、可独立测试则并发。派几个、怎么切由它定 | Router 不指定数量、不写子 Worker 的 prompt |
| 10 | 子 Worker | 完成子任务后向主 Worker 报一句话 | 不写状态文件、不直连 Router |
| 11 | 主 Worker | 把子 Worker 进度和自身阶段进展追加进 `events`（`read=false`），必要时更新 `state` / `phase` / `updated_at` | 只放一句话结论 |
| 12 | Router | `scripts/progress-poll.sh --file "$DIR/progress.json" --final-only --timeout <min(剩余, 290)>`，阻塞到终态 / 停滞 / 该次 timeout（口径见第 7 节）；累计到 `DEADLINE` 按第 10 节处置 | 单次 ≤290 秒 |
| 13 | Router | 把这一轮拿到的事件按时间戳列成时间线写进当轮回复正文（用时、每步做了什么、结果），不重新总结、不改写原话；普通进度不读日志 | 拿到就必须打屏，不许静默接着调下一个工具 |
| 14 | 主 Worker | 实现与相关自测：实现步只跑与改动相关的单测或编译（1~2 分钟内），禁全量测试；失败自行定位修复，关键结论继续写入 `progress.json` | 实现步禁全量测试 / 回归 / install_verify |
| 15 | 主 Worker | 收尾本步：先覆盖写 `handoff.md`（≤40 行、固定六段，见第 4 节），再追加带 `evidence`（六个必填键齐全，见第 3 节与 [references/task-card.md](references/task-card.md)）的 summary 事件，`state` 置 `success` 或 `failed`，附日志路径；完全验证步的 `evidence.artifacts` 必带 `verify.md` 与失败日志目录 | 缺 evidence 按第 10 节打回；完全验证步没交 `verify.md` 视为没验 |
| 16 | Router | 收结果：读到终态（或 `STALE` / `TIMEOUT`）判清成功、失败还是卡住，跑 `scripts/ledger.sh end --task "$TASK_ID" --result <success\|failed\|timeout> --note "<一句话>"` 记入账本（见第 4 节） | — |
| 17 | Router | 验收本步：通过 → 继续派下一步；不通过 → 打回同一步，缺口一次说透；超时或停滞 → 让 Worker 缩小范围或再切细，不整任务重派；若本步是用户 skill 流程中的人审节点，先按第 11.1 节做加强审核，合格后再交用户确认并验证人审结果 | 全部步骤通过才算任务结束；交付前必须拿到 must 全绿的 `verify.md`（第 1.1 节第 7 条）；人审节点未经加强审核不得交用户 |
| 18 | Router | 收尾：成功概括完成内容；失败说明失败点与日志路径；证据不足要求补证；需求歧义再澄清；停滞或事件矛盾读相关日志片段复核 | 正常通过不逐条核对测试 |

## 9. 步骤拆分与超时

一句话：**Router 拆步、定超时、串行派；主 Worker 管内部并行。**

### 9.1 怎么拆

- 一步 = 一个可独立验收的产出（改动可见、相关单测或编译通过，或独立验证步的全量测试通过），不是"一个文件"，也不是"一个想法"。
- 按依赖排先后，后一步用前一步的产物；写集重叠的步骤必须串行。
- 实现步预估 ≤10 分钟（600 秒，只跑相关单测或编译 1~2 分钟，禁全量测试），验证 / 构建 / 迁移步预估 ≤15 分钟（900 秒，独立一步、独立一张卡）；只读扫描 / 小文档改动等轻步 300 秒。估不准就按"最小可验证切片"切，切完还大就再切。
- 步骤清单只存在 Router 对话里，不进 `progress.json`，不整串发给 Worker。

**重步骤与轻步骤**（决定要不要走 `plan.md` 闸门，满足任一即算重步骤）：

| 类型 | 判定 | `plan.md` 闸门 |
|---|---|---|
| **重步骤** | 涉及设计取舍、跨多文件编码、文档或 MR 生成、预估超过 10 分钟 | 必须先只写 `plan.md` 停住等审；Router 审过才 resume |
| **轻步骤** | 单文件小改、纯配置调参 | 不走闸门，直接实施 |

### 9.2 超时怎么定

| 类别 | 步骤类型 | 预估 | 本步超时秒数（写进任务描述） | 允许动作 / 禁止动作 |
|---|---|---|---|---|
| **实现步** | 单模块改动 + 相关自测 | ≤10 分钟 | **600** | 只跑与改动相关的单测或编译，控制在 1~2 分钟内；**禁全量测试、禁回归、禁 install_verify** |
| **验证步 / 构建步 / 迁移步** | 全量测试 / 构建 / 迁移脚本 | ≤15 分钟 | **900** | 必须**独立一步、独立一张卡**；跑全量测试、回归、install_verify、构建或迁移 |
| **完全验证步** | 逐条断言跑真实数据与真实环境（`scripts/verify-matrix.sh`） | ≤15 分钟 | **900** | 必须**独立一步、独立一张卡**，排在交付前；只执行 `verify.tsv` 里的断言并回报实况，禁止 Worker 自行增删断言、禁止只跑抽样、禁止与实现混在同一步 |

只读扫描 / 找问题 / 小文档改动等轻步给 300 秒，同样不跑全量测试、构建或迁移。

**什么时候才拆验证步**（满足任一才拆；小改中改不拆，避免每步都变成「实现+测试」）：

1. 实现预估超 15 分钟；
2. 全量测试或 install_verify 本身超 3 分钟；
3. 跨模块多文件大改；
4. 需要回归验证。

**验证步失败或超时怎么办**：另开一个只修失败项的修复步（按实现步 600 秒，只跑相关单测），修复不塞回验证步；修完再独立开验证步复验。

- 秒数口径：任务描述里的「本步超时 X 秒」是本步墙钟上限，不是 `scripts/progress-poll.sh` 的单次 `--timeout`；`scripts/progress-poll.sh` 单次 `--timeout` 取 `min(剩余本步超时, 290)`（Bash 工具上限内最大值），多次阻塞累计到 `DEADLINE` 按第 10 节处置。
- 真长任务（视频生成、批量转码、镜像构建）不塞进 15 分钟：拆成"提交任务 → 查结果"两步，第二步作为独立验证 / 构建步给 900 秒上限，超过则继续拆成多次查结果。

### 9.3 任务描述模板

任务卡篇幅硬上限、模板与验收字段见 [references/task-card.md](references/task-card.md)，本节不再重复。

## 10. 异常处理

| 异常 | 谁 | 处理 |
|---|---|---|
| 需求关键歧义 | Router | 暂停，澄清后再交 Worker |
| 方案审核不通过 | Router → Worker | 指具体缺口，主 Worker 修订；同一问题最多往返一次，仍不一致交用户 |
| Worker 未出 plan.md 就改代码 | Router | 立即叫停，要求先补 `plan.md` 并停住等审；补审前不许继续改 |
| 测试失败 | Worker | 自行定位修复；Router 只在最终或反复失败时读日志片段复核 |
| 模型限额 / 限流（429） | Router | Router 读懂返回内容判定到期时刻，用 `bash harness.sh limit --model "$MODEL" [--until <epoch>]` 记一条（有恢复时间写三列，没给按 `<ID>_MODEL_LIMIT_TTL` 写两列）后重跑选档（见第 6 节）；脚本不解析 429、不正则匹配平台返回文本；到期自动恢复、仍限额就再记一次再取下一档，不必人工清理，禁止久置 blacklist；全部档都不可用时才停下告知用户 |
| 用户说看不到进度 | Router | 先查是否漏抄 poll 输出（见第 7 节），补抄后继续 |
| 某步超时 / 停滞 | Router | 读状态和 `bash harness.sh result --out <file> --lines 20` 定位，查上一跑是否还活着；还活着就延长一轮或 `bash harness.sh kill <id>`，确认停了才重派，动作仅缩小本步 / 再切细重派 / 判本步失败 |
| 回执缺 evidence | Router | 打回同一步补字段（见第 3 节），不去读日志猜；同一问题最多往返一次 |
| 完全验证 `must` 失败 | Router | 判该步不通过，按第 9 节开只修失败项的修复步；修完**整表复跑**，不只重跑失败那条；禁止把 `must` 改成 `nice` 或删断言来放行；确属口径本身要改，先找用户拍板再动矩阵 |
| 某步验收不通过 | Router | 打回同一步，缺口一次说透；同一问题最多往返一次，仍不过交用户 |
| 长时间无新事件 | Router | 输出 `STALE=` 后读状态判卡点 |
| 事件矛盾 | Router | 读对应 `log_path` 复核 |
| 多写者冲突 | Worker | 主 Worker 统一写；必须多写时加文件锁，锁只覆盖读 → 追加 / 标记 → 写回 |
| 进程已结束但未到终态 | Router | 兜底以 `task.done` 的 `rc=` 和 `task.log` 尾部为准 |
| session 上下文过长 | Router | 压缩交给引擎，Router 不主动触发；按第 5 节三档与四条合法条件判定是否换 session |
| 验证步失败或超时 | Router | 按第 9 节另开只修失败项的修复步，修复不塞回验证步 |

### 10.1 超时或停滞时

- `TIMEOUT`（退出码 2）/ `STALE`（退出码 3）先读 `progress.json`，用 `bash harness.sh result --out <file> --lines 20` 看日志尾部判卡点，**再查上一跑进程死没死**（`bash harness.sh ps`，或按 `task-id` 找进程）。
- 还活着：二选一 —— 延长一轮（最多再等一个超时周期），或 `bash harness.sh kill <id>`（`task.log` / `task.err` 留作证据）。**确认上一跑停了才允许重派**，否则同目录双写、状态互相覆盖。
- 已结束：按 `task.done` 的 `rc=` 和 `bash harness.sh result --out <file> --lines 20` 的日志尾部定性，再决定动作。
- 动作只有三种：要求 Worker 缩小本步范围、本步再切细重派、本步判失败计入结论。不整任务重派，不原地死等。
- 验证步失败或超时：按第 9 节另开只修失败项的修复步，修复不塞回验证步。

## 11. 人工介入边界

只有四种情况找用户：需求歧义需澄清、方案或判断持续分歧、连续失败无法自修复、最终结果需确认。

其余一律自行决定：拆步与超时、选档、session 复用或换、并发边界、是否拆验证步、打回同一步与超时处置，均由 Router / Worker 按第 5 节、第 9 节、第 10 节自行推进。

进度不用用户追问：Router 轮询脚本捞事件，把结果打屏汇报给用户，其余由 Worker 自动推进。

### 11.1 用户 skill 流程中的人审节点（加强审核）

每次 Worker 返回 Router 都要验收；当本步是用户 skill 流程定义的人审节点时，Router 不能只做常规验收或直接转发 Worker 结论，必须先做**比普通步骤更仔细的加强审核**，确认质量足够再交用户人审：

- **审核依据**：对照原始需求、用户 skill 的审核标准与检查清单、本步任务卡的验收口径逐项核验，不凭 Worker 口头总结放行。
- **审核内容**：产物是否完整且与当前版本一致、证据是否真实可复现、关键结论是否有支撑、遗留缺口/风险/待确认项是否说清、给用户的待审材料是否清楚列出决策点。
- **不合格先打回**：材料不足、证据缺失、结论与事实不符或关键问题未闭环时，Router 先按第 10 节打回 Worker 补证或修订并重新审核，不得把半成品丢给用户。
- **合格后交用户**：只有加强审核通过后，Router 才把待审材料、审核结论、风险与建议决策点提交用户确认，并记录用户的人审结论；驳回或带条件通过时把条件和驳回项写回任务约束，派 Worker 修订后重新走加强审核。
- **不得绕过**：不能自动假定人审通过、不能代签，也不能因为前面节点已通过而降低后续人审节点的审核标准；多个人审节点逐个加强审核并记录结果。

## 12. Token 控制

| 行为 | 谁 | token 影响 | 做法 |
|---|---|---|---|
| 阻塞等待 | 轮询脚本 | 几乎不耗 | 脚本承担，Router 不空转 |
| 收尾一次性捞未读 | 轮询脚本 | 极少 | 只传一句话事件 |
| 转发普通进度 | Router | 少 | 原样转发，不总结不读日志 |
| 读日志片段 | Router | 较低 | 仅失败、停滞、矛盾、结束时用 `bash harness.sh result --out <file> --lines 20` 读，读前截断，最多 30 行或 2KB，只取尾部与关键行 |
| 反复理解上下文 | Router | 较高 | 靠 `progress.json` 已确认结论复用 |
| Router 读数截断 | Router | 高 | 看任何工具输出、日志、文件前先截断，最多 30 行或 2KB；不读整篇 SKILL、设计文档、diff、全量测试日志；要看结论只取尾部与关键行 |

- **只收证据不收全量日志**：长日志一律落 `task.log` / `task.err` 文件，Router 用 `bash harness.sh result --out <file> --lines 20` 只读截断后的尾部，长日志不作为验收标准（见第 5 节）。
- **模型阶梯取最低价档**：`bash harness.sh model` 实时取当前可用的最低单价档（倍率最低），不按能力挑、不缓存、不写死（见第 6 节）。
- **session 复用收益**：换一次 session 等于重读一遍仓库，默认复用同一 session；三档判据与换 session 四条合法条件见第 5 节。
- **压缩交给引擎**：引擎默认阈值自动压缩，Router 不主动触发压缩（见第 6 节）。

### 12.1 禁止运行期热改脚本

`<项目根>/.harness-supervisor/` 目录与 `scripts` 目录下的脚本、契约、模板，禁止在任务执行中间手改；要改就走分支提交再重新派发；正在跑的批次继续用派出时的版本。

## 13. 自我提升（本地经验沉淀）

### 13.1 触发与边界

定位：沉淀「这一单怎么干成的」里**能指导后续开发的本机经验**，不是记录所有问题解决过程。任务收尾后**独立异步**执行，不阻塞派发、不占主流程；单次最多 3 条，宁少不滥。

### 13.2 写什么不收什么

只收三类：判据（怎么提前识别这类坑）、做法（下次可直接照做的步骤）、反例（实际踩错的具体样子）。不收：一次性事实、某任务的分支 / commit / 端口 / 成本、已进飞书文档的工程结论。

### 13.3 存放与异步

位置：`<skill 目录>/local/experience/`，已在 `.gitignore`，不进仓库；一条一个 md，文件名即场景。异步执行，不影响当次派发与主流程状态。

### 13.4 可插拔 sink

走 Harness 层的 `experience` 能力；sink 由 `EXPERIENCE_SINK` 决定，实现放本机 `local/experience-sinks/<id>/`（gitignored，不提交仓库），未配置时按 `local-files` 名称加载本机同名 sink；仓库只保留契约和 `assets/experience-sink-example.sh` 模板。Agent 初始化时探测本机已有经验存储（如 OpenViking）并接入本地 sink，不可用时跳过不阻塞，没有可用存储则用模板生成 `local-files` sink。写入以外还可用 `bash harness.sh experience find --query <关键词>` 按需检索既有经验。契约见 [references/experience-contract.md](references/experience-contract.md)。

## 14. 脚本

`scripts/` 下每个脚本一句话用途与调用形态；平台与本机配置契约见 `references/platform-contract.md`、`references/local-settings.md`；提交前必须跑 `scripts/pre-commit-scan.sh`，命中即停。

| 脚本 | 用途 | 调用形态 |
|---|---|---|
| `harness.sh` | 唯一入口（读取 `local` 平台适配 → `local/local-settings.conf` 覆盖 → 解析 CLI 路径 → 子命令分发）；`limit` 写本机限额记录 `local/limited.tsv`（`<档id>\t<ts>[\t<until_epoch>]`，TTL 单一真相在 `local/local-settings.conf`，不解析 429，到期时刻只由 Router 经 `--until` 传入） | `bash harness.sh info`；`bash harness.sh limit --model "$MODEL" [--until <epoch>]`；`bash harness.sh limit --list`；`bash harness.sh run --prompt-file "$DIR/prompt.md" --session "<业务方向名>" --out "$DIR/task.log" --err "$DIR/task.err"`；`bash harness.sh result --out <file> --lines 20` |
| `scripts/progress-poll.sh` | 读 `progress.json`（单个文件或整个 `<项目根>/.harness-supervisor/state/` 目录）、捞未读事件并原子标已读、检测终态 | `scripts/progress-poll.sh --final-only --timeout 290 --stale 300`；`scripts/progress-poll.sh --file "<项目根>/.harness-supervisor/state/{task-id}/progress.json" --final-only --timeout 290` |
| `scripts/ledger.sh` | 向 `<项目根>/.harness-supervisor/ledger.tsv` 追加派发阶段记录（8 列） | `scripts/ledger.sh start --task "$TASK_ID" --model "$MODEL" --rate "$RATE" --session "{业务方向名}"`；`scripts/ledger.sh end --task "$TASK_ID" --result success --note "第 N 步验收通过"` |
| `scripts/verify-matrix.sh` | 完全验证：按 `verify.tsv` 逐条跑可执行断言（子串 / 正则 / 负向 `!` 三种期望），出 PASS/FAIL 表并落盘证据；`must` 全绿才退 0，有失败退 1，格式错退 2 | `bash scripts/verify-matrix.sh --matrix "$DIR/verify.tsv" --out "$DIR/verify.md" --logs "$DIR/verify-logs" [--only must] [--timeout-per 60]` |
| `scripts/pre-commit-scan.sh` | 提交前敏感信息扫描（真实 token 形态 / 内网域名 / 绝对 home 路径），命中即停 | `scripts/pre-commit-scan.sh` |
| `scripts/resolve-command.sh` | CLI 路径解析（本机配置路径 → nvm 最高版本 → PATH → 常见安装目录），找不到退 2 | `bash harness.sh info` 内部调用；也可单跑 `bash scripts/resolve-command.sh --name <CLI名>` |
| `scripts/init-local-settings.sh` | 按初始化探测结果生成 `local/local-settings.conf` 初版（必须传 `--platform`，不预设平台），探测本机 CLI 路径写进 `<ID>_BIN`，可选写 `--experience-sink` | `bash scripts/init-local-settings.sh --platform <id> [--cli <命令名>] [--experience-sink <id>] [--force]` |

- 轮询脚本参数：`--file` / `--dir`（默认 `<项目根>/.harness-supervisor/state/`）、`--interval`（默认 5）、`--timeout`（Router 每步调用必须显式传 ≤290）、`--stale`（默认 300，0 关闭）、`--once`、`--final-only`。输出与返回码 0 / 2（`TIMEOUT=`）/ 3（`STALE=`）/ 4（`NO_TASK`）见第 7 节、第 3 节。
- Harness 层只列入口 `bash harness.sh`（8 项能力 + `limit` + `result`），目录结构、能力与选档口径见第 6 节、[references/platform-contract.md](references/platform-contract.md)。
