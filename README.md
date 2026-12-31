# 驾驭 Harness（hns）

Router–Worker 路由协作 skill：Router 是当前 Harness 平台的编排端（需求对齐、方案与测试点审核、拆步定超时、串行派发、异常复核），当前 Harness 平台的 Worker 是唯一执行端（出方案、写代码、跑测试，内部自行决定并行）。本 skill 一套代码全机器通用；平台上由 `PLATFORM` 决定，默认 `codebuddy`，本机可覆写；换平台不改流程，机器差异只在 `local/local-settings.conf`（已在 `.gitignore`）。每个任务的进度落 `<项目根>/.harness-supervisor/state/{task-id}/progress.json`，轮询脚本阻塞捞未读事件；每步收尾写 `handoff.md` 交接，`ledger.tsv` 记跨任务派发账本，撞限额的档记在本机层 `local/limited.tsv`（账号级、带时间戳，`<ID>_MODEL_LIMIT_TTL` 内跳过、过期自动恢复，用 `bash harness.sh limit` 记与查）。确认结果一律用 `bash harness.sh result --out <file> --lines 20`，禁止 `cat` 任务日志；提交前必须跑 `scripts/pre-commit-scan.sh`，命中即停。

完整规范见 [SKILL.md](SKILL.md)（14 节）。

## 文件

```
SKILL.md                                 14 节规范：角色与铁律、任务目录、状态契约、交接账本、session 与上下文、Harness 适配层、派发与进度契约、18 步工作流、拆分与超时、异常处理、人工介入、Token 控制、自我提升、脚本
README.md                                总览与文件清单
harness.sh                               唯一入口：加载平台默认值 → local/local-settings.conf 覆盖 → 解析 CLI 路径 → 子命令分发
references/platform-contract.md          平台契约（8 能力 + result + 变量契约 + 如何自接平台）
references/experience-contract.md        sink 契约 + 如何自写 sink
references/local-settings.md             本机配置能写什么、占位符规则
references/task-card.md                  任务卡模板 + evidence 六键 + 验收写法
scripts/resolve-command.sh                CLI 路径解析：本机配置路径 → nvm 最高版本 → PATH → 常见安装目录
scripts/init-local-settings.sh           生成 local/local-settings.conf 初版，并自动探测本机 CLI 路径
scripts/progress-poll.sh                 轮询 progress.json，捞未读事件并标已读
scripts/ledger.sh                        向 <项目根>/.harness-supervisor/ledger.tsv 追加派发 start/end 记录
scripts/pre-commit-scan.sh               敏感信息扫描（token / 内网域名 / 绝对 home 路径）
scripts/platforms/codebuddy/platform.sh  codebuddy 平台默认值
scripts/platforms/codebuddy/model-picker.sh  codebuddy 选档实现
scripts/experience-sinks/local-files/experience-sink.sh  local-files sink：写本机 md
assets/local-settings.template.conf      本机配置模板（只列可覆写项 + 占位符）
assets/experience-sink-example.sh        sink 覆写示例（不参与运行）
local/                                   运行期生成（gitignored，含 local-settings.conf 与 experience/）
```

`<skill 目录>/local/experience/` 为本地经验沉淀目录，已在 `.gitignore`，不进仓库；`<项目根>/.harness-supervisor/` 为任务运行目录，同样不进仓库。
