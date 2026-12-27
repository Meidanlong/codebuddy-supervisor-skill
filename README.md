# codebuddy-supervisor

Router–Worker 路由协作 skill：豆包是 Router（需求对齐、方案与测试点审核、分发决策、异常复核），CodeBuddy 是唯一 Worker（出方案、写代码、跑测试）。每个任务一份进度文件 `./.cbs/{task-id}/progress.json`，轮询脚本负责捞未读事件。每步收尾写 `handoff.md` 给下一个 session 交接；`ledger.tsv` 记录跨任务派发账本；`limited.txt` 记录撞限额的档，选档时自动剔除。

完整规范见 [SKILL.md](SKILL.md)。

## 文件

```
SKILL.md                 角色分工、任务目录约定、状态文件契约、HANDOFF 契约、18 步流程（Router 拆步串行派）、启动命令、异常处理、步骤拆分与超时、三个脚本说明
scripts/progress_poll.sh 轮询 progress.json（单个文件或整个 .cbs 目录），捞未读事件并立即标已读
scripts/best_model.sh    按实时白名单 + 本地倍率排序，取当前可用的最低单价档（倍率最低）
scripts/ledger.sh        向 .cbs/ledger.tsv 追加派发 start/end 记录
```

## 快速开始

```bash
# 选档：实时取当前可用的最低单价档（输出首档 "<档id> <倍率>"），撞限额的档写进 .cbs/limited.txt 自动剔除
scripts/best_model.sh
scripts/best_model.sh --exclude-file <path>   # 额外从文件读剔除清单
# 启动：按 SKILL.md「启动命令」，在当前目录下起 codebuddy 主 session（后台运行）
# 轮询：默认识别当前目录下的 .cbs，用 --final-only 阻塞到终态 / 停滞 / 超时（单次 ≤290 秒）
scripts/progress_poll.sh --final-only --timeout 290
```

## 依赖

- `bash`、`python3`（脚本内部用）。
- 执行引擎只有一个：`codebuddy` CLI（需终端先 `/login`）。
- node 用 nvm 安装，启动前把它的 bin 前置到 PATH。