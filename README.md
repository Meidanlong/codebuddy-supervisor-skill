# codebuddy-supervisor

Router–Worker 路由协作 skill：豆包是 Router（需求对齐、拆步定超时、审核方案与测试点、串行派发、阻塞等待打屏、按摘要验收、异常复核），默认 Worker 是 Claude Code（`claude -p`），CodeBuddy 仅在降级或用户指定时使用（出方案、写代码、跑测试）。每个任务一份进度文件 `./.cbs/{task-id}/progress.json`，轮询脚本负责捞未读事件。

完整规范见 [SKILL.md](SKILL.md)。

## 文件

```
SKILL.md                 角色分工、五条铁律（含 Router 轻量铁律）、任务目录约定与跨会话 handoff、状态文件契约、18 步流程（Router 拆步串行派）、启动命令、异常处理、Token 控制、步骤拆分/超时估算/并发边界/轮询与验收口径、轮询脚本与阻塞等待口径
scripts/progress_poll.sh 轮询 progress.json（单个文件或整个 .cbs 目录），捞未读事件并立即标已读
scripts/best_model.sh    仅 CodeBuddy 降级/指定时可选：按实时白名单 + 本地倍率取倍率最低档
```

## 快速开始

```bash
# 启动：按 SKILL.md「启动命令」，默认起 claude 主 session（--model deepseek-v4.1-flash，可用 CBS_MODEL 覆盖），后台运行
#       CBS_WORKER=codebuddy 可强制回 CodeBuddy（或 claude 不可用时降级）
# 等待：--final-only 阻塞到终态 / 停滞 / 超时再返回，超时也带出期间事件
scripts/progress_poll.sh --final-only --timeout 290
```

## 依赖

- `bash`、`python3`（脚本内部用）。
- 默认执行引擎：`claude` CLI（`--model deepseek-v4.1-flash`，可用 `CBS_MODEL` 覆盖）；仅降级/用户指定时用 `codebuddy` CLI（需终端先 `/login`）。
- node 用 nvm 安装时，`claude` / `codebuddy` 可能在 `~/.nvm/versions/node/*/bin`，启动前解析绝对路径或把它的 bin 前置到 PATH。
