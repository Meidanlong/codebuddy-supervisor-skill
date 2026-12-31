# 任务卡模板、evidence 六键与验收写法

本文件承接 [SKILL.md](../SKILL.md) 第 3 节（状态文件契约中的 evidence 六键）、第 7.4 节（任务卡与进度契约）与第 9.3 节（任务描述模板）的整段内容。正文编号与口径以 SKILL.md 为准，本节只承载长模板与字段明细。

## 任务卡篇幅与结构

**任务卡篇幅硬上限**：任务描述 ≤30 行且 ≤2KB，只写要做什么、超时、必读路径、3~5 条硬约束、回执格式、验收字段；实现细节写进文件名与路径让 Worker 自己读，不把细则塞进卡里。

- 开工前置三句、超时分档（实现步 600 / 验证步 900 / 轻步 300）、`handoff.md` 六段：见 SKILL.md 第 4、7、9 节。
- 模板占位：`本次只做第 {N} 步：{产出}` / `本步超时 {X} 秒` / `回执格式（逐条 PASS/FAIL + evidence）`。

## 任务卡模板（对应第 7.4 节）

```text
本次只做第 {N} 步：{这一步要达成的产出}
本步超时 {X} 秒（实现步 600 / 验证步 900 / 轻步 300）。
实现步禁全量测试、禁回归、禁 install_verify，只跑与改动相关的单测或编译（1~2 分钟内）；全量测试放独立验证步。
开工前置三句（见第 4 节）：
1. 开工先读本任务目录的 handoff.md，只按它列出的路径打开文件；
2. 禁止全仓 grep -r、禁止大范围 git log 考古；
3. handoff.md 缺项就在 progress.json 写一条 type=error 事件说明缺什么，不要自己补。
重步骤先只写 plan.md 停住等审（见第 2 节），追加 phase 事件并把 state 置 waiting_for_clarification；Router 审过后追加 phase 事件并把 state 改回 running，改回 running 后才动代码。轻步骤直接实施。
不要动其它步骤；state 置 success/failed 前必须覆盖写 handoff.md（≤40 行，六段见第 4 节），再追加带 evidence 的 summary 事件并把 state 置 success/failed。

回执格式（逐条 PASS/FAIL + evidence，Router 验收只认这些字段）：
- 逐条列出回执项 A1 / A2 / ... 的 PASS 或 FAIL，带行号；
- summary 事件必须带 evidence：artifacts / revision / exit_code / fail_items / usage{input,output,cache_read} / session_advice（结构见下方「evidence 六键」，缺字段打回补字段）。
进度契约（必须遵守）：在 <项目根>/.harness-supervisor/state/{task-id}/progress.json 维护唯一状态文件：
{"state":"running|success|failed|waiting_for_clarification","phase":"planning|implementing|running_tests|reviewing","updated_at":"{ISO}","events":[{"time":"{ISO}","session":"main","type":"phase|progress|test|error|summary","message":"一句话","read":false,"log_path":"","evidence":{"artifacts":["产物路径"],"revision":"<commit 或文件 sha>","exit_code":0,"fail_items":[],"usage":{"input":N,"output":N,"cache_read":N},"session_advice":"reuse|new"}}]}
1. 方案确认后写第一条 phase 事件；阶段切换、子任务完成、测试变化、失败、结束各追加一条。
2. 子 Worker 只向主 Worker 汇报一句话，主 Worker 统一写入；完整输出写独立文件，log_path 填路径。
3. 高频内部动作不写；结束追加 summary 事件，state 置 success 或 failed。
4. summary 事件必填 evidence（六个必填键见下方）；Router 只认字段验收，缺字段打回补字段。
```

## 任务描述模板（对应第 9.3 节）

```
本次只做第 {N} 步：{这一步要达成的产出}
本步超时 {X} 秒（实现步 600 / 验证步 900 / 轻步 300）。
实现步禁全量测试、禁回归、禁 install_verify，只跑与改动相关的单测或编译（1~2 分钟内）；全量测试放独立验证步。
开工前置三句（见第 4 节）：
1. 开工先读本任务目录的 handoff.md，只按它列出的路径打开文件；
2. 禁止全仓 grep -r、禁止大范围 git log 考古；
3. handoff.md 缺项就在 progress.json 写一条 type=error 事件说明缺什么，不要自己补。
重步骤先只写 plan.md（≤1 页、四段：要改哪些文件 / 改法思路 / 测试点 / 风险）停住等审，审核通过再实施；轻步骤直接实施。
不要动其它步骤；state 置 success/failed 前必须覆盖写 handoff.md（≤40 行，六段见第 4 节），再追加 summary 事件并把 state 置 success/failed。

回执格式（逐条 PASS/FAIL + evidence，Router 验收只认这些字段）：
- 逐条列出回执项 A1 / A2 / ... 的 PASS 或 FAIL，带行号；
- summary 事件必须带 evidence：artifacts / revision / exit_code / fail_items / usage{input,output,cache_read} / session_advice（结构见下方，缺字段按第 10 节打回）。
进度契约（见第 3 节、第 7 节）：在 <项目根>/.harness-supervisor/state/{task-id}/progress.json 维护唯一状态文件。
```

## evidence 六键

`progress.json` 的 `summary` 事件必填 `evidence`，可选对象，**summary 事件必填**，Router 靠它机读验收：

```json
{"artifacts":["产物路径"],"revision":"<commit 或文件 sha>","exit_code":0,"fail_items":[],"usage":{"input":0,"output":0,"cache_read":0},"session_advice":"reuse"}
```

| 键 | 含义 |
|---|---|
| `artifacts` | 产物路径数组 |
| `revision` | `<commit 或文件 sha>` |
| `exit_code` | 退出码整数 |
| `fail_items` | 失败项数组 |
| `usage` | `{"input":N,"output":N,"cache_read":N}`（含 `input` / `output` / `cache_read`） |
| `session_advice` | `reuse` 或 `new` |

六个键缺一不可（`usage` 含 `input` / `output` / `cache_read`）；缺任一视为回执不完整。

## 验收写法

回执逐条列出回执项 A1 / A2 / ... 的 PASS 或 FAIL 并带行号；结束事件 `state` 置 `success` / `failed`，`summary` 带齐上述六键；Router 只认字段验收，缺字段打回补字段，不读日志猜。唯一状态文件路径按任务卡给定的绝对路径 `<项目根>/.harness-supervisor/state/{task-id}/progress.json` 写入。
