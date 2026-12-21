# codebuddy-supervisor

轻量路由式协作 skill：豆包只做需求对齐、方案审核、分发决策与异常复核；执行交给 CodeBuddy（或 Claude Code）主 session；每个任务一份进度文件 `~/workspace/.cbs/<task-id>/progress.json`，轮询脚本负责捞未读事件。

完整规范见 [SKILL.md](SKILL.md)。

## 文件

```
SKILL.md                 角色分工、任务目录约定、状态文件契约、15 步流程、启动命令、异常处理
scripts/progress_poll.sh 轮询 progress.json（单个文件或整个 .cbs 目录），捞未读事件并立即标已读
```

## 快速开始

```bash
# 启动：按 SKILL.md「启动命令」直接起 codebuddy / claude 主 session（后台运行）
# 轮询：一次盯所有任务，有新事件或到终态就返回
scripts/progress_poll.sh --dir ~/workspace/.cbs --timeout 600
```

## 依赖

- `bash`、`python3`（轮询脚本内部用），macOS 自带。
- 执行引擎之一：`codebuddy` CLI（需终端先 `/login`）或 `claude` CLI。
- node 用 nvm 安装，启动前把它的 bin 前置到 PATH。