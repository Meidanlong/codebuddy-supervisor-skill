# 驾驭 Harness（hns）

Router–Worker 路由协作 skill：Router 是当前 Harness 平台的编排端（需求对齐、方案与测试点审核、拆步定超时、串行派发、异常复核），当前 Harness 平台的 Worker（现为 CodeBuddy）是唯一执行端（出方案、写代码、跑测试，内部自行决定并行）。换引擎只改 `harness/current` 一行与 `harness/providers/<id>/`，流程文件不改。每个任务的进度落 `.cbs/{task-id}/progress.json`，轮询脚本阻塞捞未读事件；每步收尾写 `handoff.md` 交接，`ledger.tsv` 记跨任务派发账本，`limited.txt` 记撞限额的档。

完整规范见 [SKILL.md](SKILL.md)（14 节）。

## 文件

```
SKILL.md                                 14 节规范：角色与铁律、任务目录、状态契约、交接账本、session 与上下文、Harness 适配层、派发与进度契约、18 步工作流、拆分与超时、异常处理、人工介入、Token 控制、自我提升、脚本
harness/adapter.md                       通用契约（8 项能力，平台无关）
harness/current                          Harness 开关，一行 provider id
bash harness/h.sh                        唯一入口，子命令分发
harness/providers/<id>/meta.sh           平台命令实现
harness/providers/<id>/model.sh          选档实现（由原 scripts/best_model.sh 迁移）
harness/experience/current               experience sink 开关，默认 local
harness/experience/providers/local/impl.sh  local sink：写本机 md
scripts/progress_poll.sh                 轮询 progress.json，捞未读事件并标已读
scripts/ledger.sh                        向 .cbs/ledger.tsv 追加派发 start/end 记录
scripts/best_model.sh                    兼容转发到 bash harness/h.sh model
```

`.hns/experience/` 为本地经验沉淀目录，已在 `.gitignore`，不进仓库；`.cbs/` 为任务运行目录，同样不进仓库。
