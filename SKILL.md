---
name: codebuddy-supervisor
description: 以轻量路由方式调度 CodeBuddy（或 Claude Code）执行编码任务：豆包只做需求对齐、方案与测试点审核、分发决策、异常复核，不重复执行；执行方用唯一状态文件 .task/progress.json 汇报进度，轮询脚本负责捞取未读事件，豆包只在关键节点被唤醒。
---

# CodeBuddy Supervisor（路由协作）

## 设计目标

- **豆包做轻量路由，不做重复执行**：只负责需求对齐、方案审核、分发决策、异常复核，不重复实现执行方的工作。
- **把关前置到设计层**：豆包在方案与测试点阶段介入；验收以执行方自证 + 脚本校验为主，豆包不逐条复核全部测试结果。
- **一个状态文件承载全部进度**：`.task/progress.json`，记录当前状态、进度事件和每条事件的已读状态。
- **脚本负责轮询，模型不空转**：阻塞等待和未读捞取由脚本完成，豆包只在关键节点被唤醒，不反复读完整日志。
- **子 session 不直接对接豆包**：子 session 向主 session 汇报，主 session 统一写状态文件，避免多写者抢锁。

## 角色分工

| 角色 | 职责 | 不做的事 |
|---|---|---|
| 用户 | 发出原始需求；在需求歧义、方案分歧、连续失败时做最终判断 | 不需要主动定时询问进度 |
| 豆包（Router） | 提取约束与测试点；必要时向用户澄清；审核方案与测试点；决策单/多 session 边界；转发简短进度；异常或结束时介入说明 | 不重写需求；不重新设计完整方案；不通读全部日志；不逐条复核测试 |
| CodeBuddy 主 session | 理解需求并出方案；列测试点；决定并发度并安排子 session；汇总子 session 进度；统一写状态文件；实现与测试；追加最终结论 | 不绕过主 session 让子 session 直接对接豆包 |
| CodeBuddy 子 session | 执行被分配的独立子任务；向主 session 汇报一句话进度 | 不直接写状态文件；不直接回复用户 |
| 轮询脚本 | 定时读状态文件；捞取未读事件、按时间排序输出、立即标记已读；检测任务结束状态 | 不做模型理解和总结 |

## 文件契约：`.task/progress.json`

唯一进度文件，位于任务工作目录下。只记录索引、结论和日志路径，不保存完整日志正文。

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

| 字段 | 含义 |
|---|---|
| `state` | 整体状态：`running` / `success` / `failed` / `waiting_for_clarification` |
| `phase` | 当前阶段：`planning` / `implementing` / `running_tests` / `reviewing` |
| `updated_at` | 文件最近更新时间 |
| `events` | 追加式进度事件列表 |
| `time` | 事件发生时间，用于排序 |
| `session` | 来源：`main` 或子 session 标识 |
| `type` | 事件类型：`phase` / `progress` / `test` / `error` / `summary` |
| `message` | 一句话结论，供前台直接展示 |
| `read` | 该条事件是否已被脚本捞取并反馈给用户 |
| `log_path` | 完整日志 / 证据文件路径；无则留空 |

**写入规则**

1. **主 session 统一写入**：子 session 把一句话进度交给主 session，由主 session 追加到 `events`，避免多个子 agent 同时写同一文件造成锁竞争。若必须多写，加文件锁，临界区只覆盖「读文件 → 追加/标记 → 写回」，持锁期间不做模型推理。
2. **事件只放结论**：每条 `message` 控制在一句话；完整测试输出、失败堆栈等存到独立日志文件，JSON 中只留 `log_path`。
3. **高频内部过程不写入**：如「正在读取文件」「正在解析函数」这类底层动作不记录；只有阶段切换、子任务完成、测试数量变化、失败、任务结束等实质进展才写入。

## 工作流

1. **用户发出需求**：原话完整保留。
2. **豆包提取约束与测试点**：保留用户原话，从中轻量提取关键约束、必须覆盖的测试点，不把需求重写成一段新的自然语言。
3. **判断是否澄清**：有关键歧义 → 向用户澄清；无歧义 → 进入下一步。
4. **CodeBuddy 主 session 出方案**：接收用户原始需求，输出实现方案、测试点清单、单/多 session 建议。只返回方案结论、测试点、并发建议和风险，不返回完整代码和长篇解释。
5. **豆包审核方案与测试点**：对照用户原话核对——是否偏离需求、是否遗漏明确约束、测试点是否覆盖正常路径 / 异常路径 / 边界条件、并发边界是否合理。结论为：同意 / 有条件同意 / 需要修改。有问题只指出具体缺口，让主 session 补充，不重新设计方案。
6. **方案确认后写首条事件**：主 session 初始化或更新 `.task/progress.json`，写入首条阶段事件（如「方案已确认，开始实现」），`read` 默认为 `false`。
7. **主 session 决定单 / 多 session**：小任务、强前后依赖 → 单 session 串行执行；模块边界清楚、接口稳定、可独立测试 → 创建子 session 并发执行。豆包只给并发边界意见（哪些模块可并行、哪些必须串行、哪些文件不能并行修改），不指定每个子 agent 的 prompt。
8. **子 session 汇报进度**：子 session 完成各自子任务后，向主 session 汇报一句话进度（如「已完成数据结构修改」「正在补充边界测试」）。
9. **主 session 统一写状态文件**：把子 session 的进度连同自己的阶段进展，统一追加到 `.task/progress.json` 的 `events`，新事件 `read=false`；必要时更新 `state`、`phase`、`updated_at`。
10. **轮询脚本捞取未读事件**：前台阻塞等待期间定时执行——读文件 → 捞出 `read == false` 的事件 → 按 `time` 升序 → 输出 `message`（必要时附 `session`、`type`、`log_path`）→ 立即把这些事件标为 `read=true` 并写回 → 检查 `state` 是否为 `success` / `failed`。无未读事件时只返回当前整体状态，不产生进度输出。
11. **豆包整理反馈**：拿到未读事件后整理成简单自然语言反馈给用户——优先原样转发事件结论，不重新总结、不扩展；多条事件按时间顺序合并成一两句简短进度；普通进度不读取 `log_path` 指向的完整日志。例如：「CodeBuddy 已完成数据结构修改，正在补充边界测试；当前测试 8/10，暂无失败。」
12. **实现并测试**：主 / 子 session 完成代码实现、测试编写和执行；出现失败自行定位修复，关键结论追加到 `progress.json`。
13. **主 session 追加最终结论**：任务结束时追加最终结论（如「测试 10/10 通过」或「1 条边界测试失败」），并把 `state` 更新为 `success` 或 `failed`，附上日志路径。
14. **脚本检测结束状态并退出**：轮询脚本读到 `success` / `failed` 后退出，把最终状态返回给豆包。
15. **豆包在异常或结束时介入说明**：任务成功 → 概括完成内容；任务失败 → 说明失败点和日志路径；证据不足 → 要求 CodeBuddy 补充关键证据；需求歧义 → 再次向用户澄清；长时间停滞或事件矛盾 → 读取相关日志片段复核。**正常通过时豆包不再逐条核对「是否真的 N 条通过」**——测试命令、汇总结果和日志路径由 CodeBuddy 提供。

## 异常处理

| 异常情况 | 处理方式 |
|---|---|
| 需求存在关键歧义 | 豆包暂停，向用户澄清后再交给 CodeBuddy |
| 方案审核不通过 | 豆包指出具体缺口，主 session 修订后再次提交；同一问题最多往返一次，仍不一致交用户判断 |
| 测试失败 | CodeBuddy 自行定位修复；豆包仅在最终失败或反复失败时读取日志片段复核 |
| 长时间无新事件 | 脚本标记停滞（`STALE=`），豆包读取相关状态判断卡点 |
| 事件之间矛盾 | 豆包读取对应 `log_path` 复核 |
| 多写者冲突 | 由主 session 统一写入；必须多写时加文件锁，临界区只覆盖「读 → 追加/标记 → 写回」，不在持锁期间做模型推理 |

## 人工介入边界

只有以下四种情况找用户：

1. 豆包澄清需求歧义时；
2. 豆包与 CodeBuddy 对方案或判断持续分歧时；
3. 任务连续失败、无法自动修复时；
4. 最终结果需要用户确认时。

其余环节由脚本轮询和 CodeBuddy 自动推进，不需要用户主动定时询问进度。

## Token 控制要点

| 行为 | token 影响 | 处理方式 |
|---|---|---|
| 纯阻塞等待进程结束 | 几乎不增加模型 token | 由脚本承担，豆包不空转 |
| 脚本定时读状态文件 | 几乎不消耗豆包 token | 只传简短字段 |
| 脚本捞未读事件并输出 | 少量 token | 事件保持一句话 |
| 豆包转发普通进度 | 少量 token | 原样转发，不总结、不读完整日志 |
| 豆包读取完整日志 | 较高 token | 仅失败、停滞、矛盾或结束时读取相关片段 |
| 豆包反复理解上下文 | 较高 token | 靠 `progress.json` 的已确认结论复用，新 session 不重读全部历史 |

## 脚本

### `scripts/dispatch.sh` — 派发主 session

```bash
# 用法：dispatch.sh --engine <codebuddy|claude> ( --prompt-file <文件> | "<任务描述>" )
#                   [--cwd <目录>] [--session-id <业务名>] [--log <路径>]
scripts/dispatch.sh --engine codebuddy --cwd ~/workspace/my-project \
  --session-id my-project --prompt-file /tmp/task.md
```

- 后台启动 CLI，立即返回 `PID=... LOG=...`；日志落 `~/.cbs/runs/<日期>/<时分秒>-<session|nosession>.log`。
- 自动给任务描述追加「进度契约」：要求主 session 在 `.task/progress.json` 维护进度（结构、写入规则、终态）。
- 自动处理 nvm node PATH；`--engine` 默认 `codebuddy`（可用 `CBS_ENGINE` 覆盖）。

### `scripts/progress_poll.sh` — 轮询未读事件

```bash
# 默认轮询 <当前目录>/.task/progress.json，直到 state 终态或超时
scripts/progress_poll.sh --file <项目目录>/.task/progress.json --interval 5 --timeout 900 --stale 300
# 只捞一次
scripts/progress_poll.sh --once
```

- 输出每条未读事件一行：`[HH:MM:SS] [session] [type] message`（有 `log_path` 时附 `log=<路径>`）；随后立即标 `read=true` 原子写回。
- `state` 到 `success` / `failed` / `waiting_for_clarification` → 输出 `STATE=<state>` 并退出 0；超时退出 2；`--stale` 秒内无新事件输出一次 `STALE=<秒> state=<state>`。
- 文件尚未出现或 JSON 尚不完整时静默等待，不报错。

## 执行引擎

- 支持 **CodeBuddy（默认）** 与 **Claude Code** 两套，由 `dispatch.sh --engine` 或 `CBS_ENGINE` 选择。
- 用户说「用 claude 跑」，或 CodeBuddy 限额 / 限流 / 不可用时，切 `--engine claude`；其余流程（状态文件、轮询脚本、反馈口径）完全一致。
- CodeBuddy：`codebuddy -p <prompt> --port 0 --autocompact auto --dangerously-skip-permissions --output-format text [--session-id <名>]`。
- Claude：`claude -p <prompt> --dangerously-skip-permissions --output-format text`；其 `--session-id` 要求 UUID，脚本由业务名派生稳定 UUID，会话已存在则用 `--resume`。

**运行环境**：本机需先在终端完成一次 `codebuddy` 的 `/login`（不要注入 `CODEBUDDY_API_KEY`，会顶掉登录态）；node 用 nvm 的版本，脚本会自动前置 PATH。