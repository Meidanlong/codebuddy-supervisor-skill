***

name: codebuddy-supervisor

description: Router–Worker 路由协作 skill。豆包是 Router，只做需求对齐、方案与测试点审核、分发决策、异常复核；CodeBuddy 是唯一 Worker，负责出方案、写代码、跑测试。每个任务一份状态文件 .cbs/{task-id}/progress.json，轮询脚本负责捞取未读事件，Router 只在关键节点被唤醒。



***

# CodeBuddy Supervisor（Router–Worker 路由协作）

## 1. 角色



| 角色           | 是谁                                 | 职责                                                            | 不做的事                                           |
| ------------ | ---------------------------------- | ------------------------------------------------------------- | ---------------------------------------------- |
| **Router**   | 豆包                                 | 提取约束与测试点；必要时向用户澄清；审核方案与测试点；给并发边界意见；转发简短进度；异常或结束时介入说明          | 不重写需求；不重新设计方案；不通读全部日志；不逐条复核测试；不直接派生或对接子 Worker |
| **主 Worker** | CodeBuddy 的主 session | 理解需求并出方案；列测试点；决定并发度并派生 / 安排子 Worker；汇总进度；统一写状态文件；实现与测试；追加最终结论 | 不绕过主 Worker 让子 Worker 直接对接 Router              |
| **子 Worker** | 主 Worker 派生的子 session              | 执行被分配的独立子任务；向主 Worker 汇报一句话进度                                 | 不直接写状态文件；不直接回复 Router 或用户                      |
| **轮询脚本**     | `scripts/progress_poll.sh`         | 定时读状态文件；捞未读事件、按时间排序输出、立即标已读；检测终态                              | 不做理解与总结                                        |
| **选档脚本**     | `scripts/best_model.sh`            | 实时白名单 + 本地倍率表，排出倍率最低的模型，输出 `<id> x0.00`                                | 不判断模型能力强弱、不记历史选择                            |
| 用户           | ——                                 | 发出原始需求；在需求歧义、方案分歧、连续失败时做最终判断                                  | 不需要主动定时询问进度                                    |

### 1.1 核心约束



* Router 做轻量路由，不做 Worker 的活；把关前置到方案与测试点阶段；验收以 Worker 自证 + 脚本校验为主。

* Worker 用**一个状态文件**承载全部进度（`.cbs/{task-id}/progress.json`）。

* 轮询由脚本负责，Router 不空转、不反复读完整日志。

* 子 Worker 不直接对接 Router：向主 Worker 汇报，由主 Worker 统一写状态文件。

## 2. 任务目录（相对当前目录）



* **任务根目录 = 当前工作目录下的 `.cbs/`**（即 `./.cbs/`）。一个任务一个目录：`./.cbs/{task-id}/`，里面放 `progress.json`、`task.log`、`task.err`、`task.done`。

* `{task-id}` **由 Router 在派发时生成**：`$(date +%Y%m%d-%H%M%S)-{slug}`，例如 `20261221-113500-fix-login`。**不是 session 名**——session 名（`--session-id`）是业务方向级的、跨任务复用；`{task-id}` 是单次任务级的、每次唯一，所以同方向并行多个任务也不会撞目录。

* Router 在任务描述里把**绝对路径**告诉 Worker（`$PWD/.cbs/{task-id}/progress.json`），Worker 只写这一个文件。

* 多个任务（多个 Router 对话 / 多个主 Worker）在同一目录下并行时各写各的 `progress.json`，互不覆盖；同一仓库同时改代码时先用 `git worktree` 隔离目录再派；只读任务或不同子项目可直接并行。

* 一次轮询全部任务：`progress_poll.sh --dir "$PWD/.cbs"`，输出行带 `[{task-id}]` 前缀。

## 3. 状态文件契约

只记录索引、结论和日志路径，不保存完整日志正文。



```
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



| 字段           | 含义                                                                  |
| ------------ | ------------------------------------------------------------------- |
| `state`      | 整体状态：`running` / `success` / `failed` / `waiting_for_clarification` |
| `phase`      | 当前阶段：`planning` / `implementing` / `running_tests` / `reviewing`    |
| `updated_at` | 文件最近更新时间                                                            |
| `events`     | 追加式进度事件列表；轮询脚本按 `time` 升序输出                                         |
| `time`       | 事件发生时间（ISO 格式）                                                      |
| `session`    | 来源：`main` 或子 Worker 标识                                              |
| `type`       | 事件类型：`phase` / `progress` / `test` / `error` / `summary`            |
| `message`    | 一句话结论，供 Router 直接转发                                                 |
| `read`       | 是否已被轮询脚本捞取并反馈给用户                                                    |
| `log_path`   | 完整日志 / 证据文件路径；无则留空                                                  |

### 3.2 写入规则（Worker 遵守）



1. 主 Worker 统一写入：子 Worker 只向主 Worker 汇报一句话，由主 Worker 追加进 `events`。若确需多写，加文件锁，锁只覆盖「读 → 追加 / 标记 → 写回」，不做模型推理。

2. 事件只放一句话结论；完整测试输出、失败堆栈写独立文件，JSON 只留 `log_path`。

3. 高频内部过程不写；只记阶段切换、子任务完成、测试数量变化、失败、任务结束等实质进展。

## 4. 启动命令（Router 执行）

用 Bash 工具 `run_in_background: true` 启动；Worker 只有一个引擎 CodeBuddy，启动命令唯一。`{...}` 为占位符，提交前替换。



```
# 0. Router 生成 task-id 与任务目录（{slug} 换成任务短名）
TASK_ID="$(date +%Y%m%d-%H%M%S)-{slug}"
DIR="$PWD/.cbs/$TASK_ID"
mkdir -p "$DIR"

# 1. 选模型档：取当前倍率最低的可用档；已限额/限流的档用 --exclude 跳过（明细见第 10 节）
#    scripts/best_model.sh                     → "hy4flash-free x0.00"
#    scripts/best_model.sh --list              → 全量排序
#    scripts/best_model.sh --exclude a,b       → 剔除黑名单后取首档
#    黑名单支持多次给、也支持 CB_MODEL_EXCLUDE="a,b"；过滤后无可用档退出码 3。
MODEL="$(scripts/best_model.sh --exclude "{已限额的档，逗号分隔，没有就删掉这行参数}" | awk '{print $1}')"

# 2. 启动 Worker（唯一引擎：CodeBuddy）
codebuddy -p "{任务描述 + 下方进度契约，状态文件路径写 $DIR/progress.json}" \
  --model "$MODEL" \
  --port 0 --autocompact auto --dangerously-skip-permissions --output-format text \
  --session-id {业务方向名} >"$DIR/task.log" 2>"$DIR/task.err"; echo "rc=$?" >"$DIR/task.done"
```

### 4.1 进度契约（Router 拼在任务描述末尾，路径填绝对路径）

`{DIR}` / `{task-id}` 是占位符：实际拼进任务描述时替换成第 4 节算出的 `$DIR`（绝对路径）和 `$TASK_ID`，Worker 只认最终写进去的绝对路径。



```
进度契约（必须遵守）：在 {DIR}/progress.json 维护唯一状态文件：
{"state":"running|success|failed|waiting_for_clarification","phase":"planning|implementing|running_tests|reviewing","updated_at":"{ISO}","events":[{"time":"{ISO}","session":"main","type":"phase|progress|test|error|summary","message":"一句话","read":false,"log_path":""}]}
1. 方案确认后写第一条 phase 事件；阶段切换、子任务完成、测试变化、失败、结束各追加一条。
2. 子 Worker 只向主 Worker 汇报一句话，主 Worker 统一写入；完整输出写独立文件，log_path 填路径。
3. 高频内部动作不写；结束追加 summary 事件并把 state 置为 success 或 failed。
```

## 5. 工作流（16 步，每步主语）



1. **用户 → Router**：用户发出原始需求，Router 原话完整保留。

2. **Router**：从原话中轻量提取关键约束与必须覆盖的测试点（不重写需求）。

3. **Router**：判断是否有关键歧义。有 → Router 向用户澄清；无 → 进入下一步。

4. **Router**：派发前选档并启动 Worker —— 先跑 `scripts/best_model.sh` 取当前倍率最低的可用档（已限额 / 限流的档用 `--exclude` 跳过，用户点名模型则直接用点名档，明细见第 10 节），再按第 4 节命令生成 `{task-id}`、建 `./.cbs/{task-id}/`、把 `progress.json` 绝对路径与进度契约拼进任务描述，后台启动 CodeBuddy。**没选档不派发**（不写 `--model` 会落到默认档，倍率最高）。

5. **主 Worker**：出实现方案 + 测试点清单 + 单 / 多 session 建议 + 风险；只回结论，不贴完整代码和长篇解释。

6. **Router**：对照用户原话审核 —— 是否偏离需求、漏约束；测试点是否覆盖正常 / 异常 / 边界；并发边界是否合理。结论：同意 / 有条件同意 / 需要修改；有缺口只指出缺口让 Worker 补，不重新设计。同一问题最多往返一次，仍不一致交用户。

7. **主 Worker**：方案确认后初始化 `.cbs/{task-id}/progress.json`，写首条 `phase` 事件（`read=false`）。

8. **主 Worker**：决定单 / 多 session 并派生子 Worker—— 强依赖串行；模块边界清楚、接口稳定、可独立测试则并发。Router 只给并发边界意见（哪些可并行、哪些必须串行、哪些文件不能并行改），不写子 Worker 的 prompt。

9. **子 Worker**：完成子任务后向主 Worker 汇报一句话进度。

10. **主 Worker**：把子 Worker 的进度和自己的阶段进展统一追加进 `events`（`read=false`），必要时更新 `state` / `phase` / `updated_at`。

11. **Router**：调用 `progress_poll.sh` —— 捞出 `read=false` 事件 → 按 `time` 升序输出 → 立即标 `read=true` 原子写回。有新事件或到终态就返回。**用脚本自带的 `--timeout` 阻塞等，不许用 `sleep N` 手动空转**。

12. **Router**：把拿到的事件**写进当轮回复正文**打屏给用户 —— 原样转发、不重新总结、不扩展；多条按时间顺序合并成一两句；普通进度不读 `log_path` 的完整日志。**脚本输出只进 Router 的工具结果，用户看不见；不在回复正文里写出来就等于没打屏。拿到输出就必须打屏，不许静默接着调下一个工具。**

13. **主 / 子 Worker**：实现并测试；失败自行定位修复，关键结论继续写入 `progress.json`。

14. **主 Worker**：任务结束时追加 summary 事件并把 `state` 置为 `success` 或 `failed`，附日志路径。

15. **Router**：轮询脚本读到终态后收尾，判断成功 / 失败。

16. **Router**：在异常或结束时介入 —— 成功则概括完成内容；失败则说明失败点与日志路径；证据不足则要求补证；需求歧义则再向用户澄清；停滞或事件矛盾则读相关日志片段复核。**正常通过时不逐条核对测试结果**。

## 6. 异常处理



| 异常情况           | 主语              | 处理方式                                            |
| -------------- | --------------- | ----------------------------------------------- |
| 需求存在关键歧义       | Router          | 暂停，向用户澄清后再交给 Worker                             |
| 方案审核不通过        | Router → Worker | Router 指具体缺口，主 Worker 修订后再提交；同一问题最多往返一次，仍不一致交用户 |
| 测试失败           | Worker          | Worker 自行定位修复；Router 仅在最终失败或反复失败时读日志片段复核        |
| 模型限额 / 限流      | Router          | 把该档写进 `--exclude` 重新选档派发；所有档都不可用时停下告知用户，等额度重置    |
| 用户说看不到进度       | Router          | 先查是否把 poll 输出漏抄在回复正文里（脚本执行过但没抄 = 用户侧空白），补抄并继续  |
| 长时间无新事件        | Router          | 脚本输出 `STALE=` 后，Router 读状态判断卡点                  |
| 事件之间矛盾         | Router          | 读对应 `log_path` 复核                               |
| 多写者冲突          | Worker          | 主 Worker 统一写；必须多写时加文件锁，锁只覆盖「读 → 追加 / 标记 → 写回」   |
| 进程已结束但状态文件未到终态 | Router          | 兜底：以 `task.done` 的 `rc=` 和 `task.log` 尾部为准      |

## 7. 人工介入边界（只有这四种才找用户）



1. Router 澄清需求歧义时；

2. Router 与 Worker 对方案或判断持续分歧时；

3. 任务连续失败、无法自动修复时；

4. 最终结果需要用户确认时。

其余环节由脚本轮询和 Worker 自动推进，不需要用户主动询问进度。

## 8. Token 控制要点



| 行为              | 谁做     | token 影响          | 处理方式                              |
| --------------- | ------ | ----------------- | --------------------------------- |
| 阻塞等待            | 轮询脚本   | 几乎不耗 Router token | 脚本承担，Router 不空转                   |
| 定时读状态文件 / 捞未读事件 | 轮询脚本   | 极少                | 只传一句话事件                           |
| 转发普通进度          | Router | 少量                | 原样转发，不总结、不读日志                     |
| 读完整日志           | Router | 较高                | 仅失败、停滞、矛盾或结束时读相关片段                |
| 反复理解上下文         | Router | 较高                | 靠 `progress.json` 已确认结论复用，不重读全部历史 |

## 9. 轮询脚本：`scripts/progress_poll.sh`



```
# 盯所有任务（默认就是当前目录下的 .cbs）
scripts/progress_poll.sh --timeout 600 --stale 300

# 只盯某个任务
scripts/progress_poll.sh --file "$PWD/.cbs/{task-id}/progress.json" --timeout 600

# 只捞一次（不等待）
scripts/progress_poll.sh --once
```



* 输出每条未读事件一行：`[{task-id}] [HH:MM:SS] [session] [type] message`（有 `log_path` 附 `log=...`）；立即标 `read=true` 原子写回。

* 有未读事件即输出并返回（退出码 0）；任一任务到终态输出 `[{task-id}] STATE=...` 返回 0；超时 2；`--stale` 秒无新事件输出 `STALE=` 返回 3；当前目录下没有任何任务（无 `.cbs` 目录或无任务子目录）输出 `NO_TASK` 返回 4。

* 参数：`--file` / `--dir`（都不给默认 `./.cbs`）、`--interval`（默认 5）、`--timeout`（默认 900，0 不限）、`--stale`（默认 300，0 关闭）、`--once`。

* **打屏义务**：脚本只把事件打到 stdout，这段输出落在 Router 的工具结果里，用户界面看不到。Router 必须把原文抄进当轮回复正文，才算真打屏。没抄 = 用户侧一片空白，跟脚本有没有执行无关。

* **等待方式**：要等新事件就用 `--timeout` 让它阻塞，不要 `sleep 120` 之后再 poll，那是多一轮空转。

## 10. 选档脚本：`scripts/best_model.sh`

工作流第 4 步派发前必跑一次，决定 `--model` 用哪个档。**不跑就落到 codebuddy 默认档（倍率 x2.00，最贵）。**

```
scripts/best_model.sh                                     # 只输出首档，如 "hy4flash-free x0.00"
scripts/best_model.sh --top 5                             # 前 5 档
scripts/best_model.sh --list                              # 全量，按倍率升序
scripts/best_model.sh --exclude hy4flash-free,hy4flash    # 跳过已限额 / 限流的档
CB_MODEL_EXCLUDE="a,b" scripts/best_model.sh              # 环境变量等价写法
```

* 取数：候选集来自 `codebuddy --help` 里 `--model` 行的 `Currently supported:(...)`，每次实时探测；倍率来自 `~/.codebuddy/local_storage/entry_*.info` 的 `models[].credits`（形如 `"x0.03 credits"`）。
* 排序：先剔除 `--exclude` 命中项 → 按倍率升序 → 同倍率保持 CLI 原顺序 → 读不到倍率的排最后。
* 接进派发：`MODEL="$(scripts/best_model.sh | awk '{print $1}')"`，再 `--model "$MODEL"`。
* 退出码：0 正常；1 取不到实时白名单（不回退任何缓存模型名，直接停）；2 参数错误；3 黑名单把候选全部剔光（此时不要派发，告知用户等额度重置）。
* 用户点名模型时以点名为准，脚本只用于没点名的场景。倍率只代表计费成本、不代表能力强弱 —— 任务吃力时用 `--top` 往上挑，不必死守首档。
