# 驾驭 Harness（hns）

Router–Worker 路由协作 skill：Router 是当前 Harness 平台的编排端（需求对齐、方案与测试点审核、拆步定超时、串行派发、异常复核），当前 Harness 平台的 Worker 是唯一执行端（出方案、写代码、跑测试，内部自行决定并行）。

本仓库只保留**通用流程、接口契约和模板**，不内置任何具体 harness 平台或经验存储实现。平台适配、命令调研结果、经验 sink 实现、本机数据和凭据全部放在 `local/`（已在 `.gitignore`，本机维护、不进仓库）。每个任务的进度落 `<项目根>/.harness-supervisor/state/{task-id}/progress.json`，轮询脚本阻塞捞未读事件；每步收尾写 `handoff.md` 交接，`ledger.tsv` 记跨任务派发账本，撞限额的档记在本机层 `local/platforms/<id>/model-limit.tsv`（平台级、带时间戳，按同目录 `model-limit-ttl` 里的秒数跳过、过期自动恢复，用 `bash harness.sh limit` 记与查）。确认结果一律用 `bash harness.sh result --out <file> --lines 20`，禁止 `cat` 任务日志；提交前必须跑 `scripts/pre-commit-scan.sh`，命中即停。

完整规范见 [SKILL.md](SKILL.md)（14 节）。

## 文件

```
SKILL.md                                 14 节规范：角色与铁律、任务目录、状态契约、交接账本、session 与上下文、Harness 适配层、派发与进度契约、18 步工作流、拆分与超时、异常处理、人工介入、Token 控制、自我提升、脚本
README.md                                总览与文件清单
harness.sh                               唯一入口：读取 local 平台适配 → local/local-settings.conf 覆盖 → 解析 CLI 路径 → 子命令分发
references/platform-contract.md          平台契约（能力、变量、钩子、如何接本机平台）
references/experience-contract.md        sink 契约（info/add/find）+ 如何自写 sink
references/local-settings.md             本机配置与 local 目录说明
references/task-card.md                  任务卡模板 + evidence 六键 + 验收写法
scripts/resolve-command.sh               通用 CLI 路径解析：本机配置路径 → nvm 最高版本 → PATH → 常见安装目录
scripts/init-local-settings.sh           生成 local/local-settings.conf 初版（平台由初始化探测后传入）
scripts/progress-poll.sh                 轮询 progress.json，捞未读事件并标已读
scripts/ledger.sh                        向 <项目根>/.harness-supervisor/ledger.tsv 追加派发 start/end 记录
scripts/pre-commit-scan.sh               敏感信息扫描（token / 内网域名 / 绝对 home 路径）
assets/local-settings.template.conf      本机配置模板（占位符，不含具体平台）
assets/platform-example.sh               本机平台适配模板（复制到 local/platforms/<id>/ 后填写）
assets/experience-sink-example.sh        sink 模板（复制到 local/experience-sinks/<id>/ 后使用）
local/                                   本机维护（gitignored）：local-settings.conf、platforms/<id>/、experience-sinks/<id>/、experience/、运行日志与缓存
```

`<skill 目录>/local/` 全部不进仓库；`<项目根>/.harness-supervisor/` 为任务运行目录，同样不进仓库。初始化由 Agent 自行探测本机 harness、调研命令、探测经验存储并写入 `local/`，不预设平台、不询问用户。
