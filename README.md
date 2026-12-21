# codebuddy-supervisor

轻量路由式协作 skill：豆包只做需求对齐、方案审核、分发决策与异常复核；执行交给 CodeBuddy（或 Claude Code）主 session；进度统一写 `.task/progress.json`，轮询脚本负责捞未读事件。

完整规范见 [SKILL.md](SKILL.md)。

## 文件

```
SKILL.md                       角色分工、状态文件契约、15 步流程、异常处理
scripts/dispatch.sh            派发主 session（后台启动，自动追加进度契约）
scripts/progress_poll.sh       轮询 .task/progress.json，捞未读事件并立即标已读
references/sessions.md         业务方向 → session 名映射（本地维护，不进 git）
```

## 快速开始

```bash
# 1. 派发（后台启动，立即返回 PID 与日志路径）
scripts/dispatch.sh --engine codebuddy --cwd ~/workspace/my-project \
  --session-id my-project --prompt-file /tmp/task.md

# 2. 阻塞轮询，直到 state 到 success / failed 或超时
scripts/progress_poll.sh --file ~/workspace/my-project/.task/progress.json --timeout 900
```

- 引擎二选一：`--engine codebuddy`（默认）或 `--engine claude`；也可用环境变量 `CBS_ENGINE` 指定。
- 进度文件 `progress.json` 的结构与写入规则见 SKILL.md「文件契约」。

## 依赖

- `bash`、`python3`（轮询脚本内部用），macOS 自带。
- 执行引擎之一：`codebuddy` CLI（需终端先 `/login`）或 `claude` CLI。
- node 用 nvm 安装，脚本会自动前置 PATH。