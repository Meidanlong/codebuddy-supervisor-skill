# claude 命令规则

本文只写这个 CLI 自身的命令规则，不含任何机器的安装路径、网关地址、模型映射与倍率实值。
路径由 `scripts/resolve-command.sh` 在本机解析，档位以本机 CLI 实时输出为准。

## 定位

命令名 `claude`（Claude Code）。交互模式直接起会话；非交互派发必须带 `-p` / `--print`。

## 非交互派发模板

```
{bin} -p {prompt} --model {model} --dangerously-skip-permissions --output-format text --autocompact auto {会话参数}
```

`{会话参数}` 不是固定串，见下一节——它必须按「首次 / 续接」两种形态切换，直接写死 `--session-id` 会导致续接失败。

## 会话（最容易踩的一节）

- `--session-id <uuid>` **只接受合法 UUID**。日期式任务名不能直接传，需要用任务名稳定派生一个 UUID（同一任务名每次都派生出同一个）。
- 首次派发用 `--session-id <uuid>` 建会话；**同一 session 第二次及以后必须用 `--resume <uuid>`**。
- `--session-id` 与 `--resume` 同时出现会直接 `rc=1` 且无输出——这是最容易误判成「模型挂了」的一处。
- 推荐做法：模板里该段写成命令替换，由一个函数判断该 uuid 的 jsonl 是否已存在，存在就发 `--resume`，否则发 `--session-id`。这样 Router 侧始终只固定一个 `--session`，续接逻辑不落到 Router 身上。
- 落盘位置：`~/.claude/projects/<派发时 cwd 的绝对路径，斜杠转横线>/<uuid>.jsonl`。按 **cwd** 算，不是按业务上的项目根；钩子按项目根算路径时，只有派发也在项目根才命中。

## 模型

- `--model` 接受档位别名（如 `haiku` / `sonnet` / `opus`）或完整模型名。
- 没有像 credits 那样的本地倍率来源，倍率字段无法从 CLI 读出来。
- 经企业网关接入时，档位可能被网关重映射成别的模型，**映射结果属于本机环境，必须在本机实测确认，不得写回本文件**。

## 权限

`--dangerously-skip-permissions` 跳过全部权限检查。另有 `--allow-dangerously-skip-permissions`，作用只是允许使用上面这个开关，两者别混。

## 终止

没有 `kill` 子命令。按启动参数里的会话 uuid 匹配进程结束（例如 `pkill -f <uuid>`），因为 uuid 一定出现在该进程的命令行里。

## 压缩

`--autocompact auto` 跟随窗口自动压缩，也接受 token 数。非交互派发时加 `auto` 即等价于「由引擎自己管，不用手动触发」。

## 陷阱

- stderr 出现 `[claude-code:unrecognized_model]` **不代表失败**：换任何 `--model` 值都可能出现，只要 `rc=0` 且 stdout 有正文就算成功。判定失败只看 rc 与产出。
- 同一个 `--session-id` 重复使用会被拒（会话已存在），必须先判断再决定用 `--resume`。
- 会话目录以 cwd 为准，跨目录派发会落到不同目录，别按项目根去猜。
