# Harness 适配层通用契约

流程只通过 `harness/h.sh` 的子命令与引擎交互，不直接拼任何引擎命令。每个 Harness provider 必须实现下列子命令：

| 子命令 | 必须做的事 | 输出 |
|---|---|---|
| `info` | 打印当前 provider id、引擎名、版本 | 文本 |
| `run` | 按参数拼出一次非交互派发并启动，stdout/stderr 重定向到指定文件 | 无（后台执行） |
| `model` | 输出当前可用的最低单价档 `<档id> <倍率>` | 一行 |
| `session-file` | 输出该 session 的会话落盘文件绝对路径 | 一行路径 |
| `ps` | 列出运行中的会话 | 文本 |
| `kill` | 终止指定会话 | 文本 |
| `compact` | 对指定 session 触发一次上下文压缩；引擎自带自动压缩时说明并退出 0 | 文本 |

三条约定：

1. `run` 的必选参数：`--prompt-file` `--model` `--session` `--out` `--err`；可选：`--extra`。
2. 任何子命令失败必须非 0 退出，并把原因写 stderr。
3. 换 Harness = 改 `harness/current` 一行 + 新增 `providers/<id>/`，流程文件不改。
