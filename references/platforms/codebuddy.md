# codebuddy 命令规则

本文只写这个 CLI 自身的命令规则，不含任何机器的安装路径、网关地址、模型映射与倍率实值。
路径由 `scripts/resolve-command.sh` 在本机解析，档位以本机 CLI 实时输出为准。

## 定位

命令名 `codebuddy`。交互模式直接起会话；非交互派发必须带 `-p` / `--print`。

## 非交互派发模板

```
{bin} -p {prompt} --model {model} --port 0 --autocompact auto --dangerously-skip-permissions --output-format text --session-id {session}
```

- `--port 0`：HTTP server 自动分配端口。交互模式才复用固定端口，并发派发必须给 `0`（或用默认 auto-assign），否则多步同时跑会撞端口。
- `--output-format text` 是该 CLI 的默认值，显式写出来是为了不让上游改默认值影响日志解析。
- `-y` 与 `--dangerously-skip-permissions` 等价，取完整写法便于读懂。

## 会话

- `--session-id` 接受字母、数字、连字符、下划线、冒号，**必须以字母或数字开头**。日期式任务名（如 `20261231-111006-xxx`）合法。
- 续接同一会话：直接复用同一个 `--session-id`，CLI 会接着原会话跑，不需要单独的续接参数。
- 落盘位置：`~/.codebuddy/projects/<派发时 cwd 的绝对路径，斜杠转横线>/<session>.jsonl`。按 **cwd** 算，不是按业务上的项目根。

## 模型与倍率

- 候选档：每次实时解析 `<bin> --help` 里 `--model` 那一行的 `Currently supported: (...)`，不读缓存、不在文档里列档名——升级后档名会变，缓存就是错的。
- 倍率：读 `~/.codebuddy/local_storage/entry_*.info` 里的 `models[].credits`，形如 `x<倍率> credits`。读不到倍率的档排最后。
- 选档脚本输出 `<档id> <倍率>`，首档即当前可用最低单价档。

## 权限

`--dangerously-skip-permissions`（等价 `-y`）跳过权限确认，HIGH/CRITICAL 级别仍会询问。

## 终止

`<bin> kill <pidOrName>`，终止后台会话。会话 id 与进程名都可传。

## 压缩

`--autocompact auto` 跟随模型窗口；也可给 token 数（`--autocompact 400k`），取值被夹在 100k–1M。

## 陷阱

- 撞限流或额度耗尽时**退出码仍是 0**，原因只写在 stderr。判定失败必须看 stdout 有没有正文，不能只看 `rc`。
- 模板里不传 `--model` 时该段整段省略，会留下连续两个空格，不影响执行，不用去修。
- `--help` 的 `--model` 行是档位唯一真相源；把档名抄进任何文档都会过期。
