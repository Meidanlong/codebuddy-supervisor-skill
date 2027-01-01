# 平台契约（platform-contract）

流程只通过根目录 `bash harness.sh` 的子命令与本机平台适配层交互，不直接拼平台命令。仓库不内置平台实现，平台适配和本机配置都在 `local/`（gitignored）。

本文件只定义「要满足哪些能力语义」，不含任何具体 CLI 的命令写法。各 CLI 自身的命令规则见 `platforms/<id>.md`（如 `platforms/codebuddy.md`、`platforms/claude.md`）：用户指定平台后必须先读对应那份，照它建 `local/platforms/<id>/`；没有该平台文件就按 CLI 自身 `--help` 调研，并按同一骨架回写一份。

## 加载链

1. 从环境变量或 `local/local-settings.conf` 读取 `PLATFORM`（环境变量可临时覆盖）
2. 加载 `local/platforms/<id>/platform.sh` → 提供该平台全部默认值
3. 若存在 `local/local-settings.conf` → source 覆盖同名变量
4. 解析 CLI 路径（`scripts/resolve-command.sh`）
5. 执行子命令

`info` 打印四行：`default=none`、`platform=<实际>`、`overrides=<命中的覆写变量名，逗号分隔或 none>`、`bin=<本机解析出的 CLI 绝对路径>`。`info` 与 `run` 必须检查 `<ID>_BIN`，取不到即输出「未找到 CLI」并以退出码 2 结束，禁止假成功。

## 平台适配文件

位置：`local/platforms/<id>/platform.sh`（小写连字符命名），可带 `local/platforms/<id>/model-picker.sh` 以及辅助脚本。模板见 [assets/platform-example.sh](../assets/platform-example.sh)。

适配文件提供变量（`<ID>` 为 `PLATFORM` 的大写形式，连字符转下划线）：

| 变量 | 含义 |
|---|---|
| `PLATFORM` | 平台 id，与本机配置一致 |
| `<ID>_BIN` | CLI 命令名（推荐）或可执行路径；路径失效时自动重探 |
| `<ID>_RUN_TEMPLATE` | 启动命令模板，占位符 `{bin}` `{model}` `{prompt}` `{session}`；不传模型时 `--model {model}` 整段省略 |
| `<ID>_MODEL_PICKER` | 选档脚本路径（相对仓库根或绝对路径），可为空 |
| `<ID>_MODEL_BLACKLIST` | 逗号分隔的排除档 id |
| `<ID>_MODEL_FALLBACK` | 无 picker 时的兜底档 `<档id> <倍率>` |
| `local/platforms/<id>/model-limit-ttl` | 限额 TTL 唯一来源：一行秒数，缺文件按 1800；picker 与 limit 读同一文件，不做配置项、不依赖父进程 export |
| `local/platforms/<id>/model-limit.tsv` | 限额记录文件：一行 `<档id>\t<ts>[\t<until_epoch>]`，平台级 |
| `<ID>_PROCESS_MATCH` | `ps` 用的进程匹配串 |
| `<ID>_KILL_COMMAND` | 终止命令模板，占位符 `{bin}` `{session}` |
| `EXPERIENCE_SINK` | 经验 sink id，对应 `local/experience-sinks/<id>/` |

可选钩子（在 `platform.sh` 中定义，`harness.sh` 自动调用）：

- `platform_session_file <session> <project_root>`：输出该 session 的会话落盘文件绝对路径。
- `platform_compact`：输出当前 harness 的压缩机制说明。

## 能力语义

| 子命令 | 必须做的事 | 输出 |
|---|---|---|
| `info` | 检查 CLI，打印 `default` / `platform` / `overrides` / `bin` | 四行文本 |
| `run` | 按模板派发一次非交互任务；不传模型时整段省略模型参数 | 前台执行，stdout/stderr 进指定文件，写 `rc=` |
| `model` | 优先走 picker，输出当前可用最低单价档；否则输出兜底档 | 一行 `<档id> <倍率>` |
| `limit` | 记 / 查撞限额的档：`--model <档id> [--until <epoch>]` 写 `<档id>\t<ts>[\t<until_epoch>]`，`--list` 显示 `effective <剩余秒>s left` 或 `expired`；有 until 就按 until 判、无 until 按 ts+TTL 判，until 已过即恢复选档；到期自动恢复、仍限额就再记一次再取下一档。到期时刻由 Router 读懂返回内容后经 `--until` 传入，脚本一律不解析 429、不用正则匹配任何平台返回文本；blacklist 是静态剔除、与限额无关，可为空，禁止久置黑名单；落 `local/platforms/<id>/model-limit.tsv` | 文本 |
| `session-file` | 调 `platform_session_file` 输出会话文件绝对路径；不拼 `$PWD` | 一行路径 |
| `ps` | 按 `<ID>_PROCESS_MATCH` 列出运行中的会话 | 文本 |
| `kill` | 按 `<ID>_KILL_COMMAND` 终止指定会话 | 文本 |
| `compact` | 调 `platform_compact` 说明压缩机制 | 文本 |
| `experience` | `add` 写一条、`info` 打印当前 sink、`find` 检索已有经验（见 [experience-contract.md](experience-contract.md)） | 文本 |
| `result` | `--out <file> [--lines N]`，只输出日志尾部（默认 20 行） | 文本 |

`run` 的必选参数：`--prompt-file` `--session` `--out` `--err`；可选：`--model`、`--extra`、`--dry-run`。任何子命令失败必须非 0 退出并把原因写 stderr。

选档口径：`model` 输出首档，即当前可用最低单价档；picker 必须通过 `<ID>_BIN` 取 CLI（支持 `--bin` 显式指定，优先级 `--bin` > 环境变量 > 默认命令名），不得假设 PATH 里有；取不到实时候选时若有 `<ID>_MODEL_FALLBACK` 则输出 `<fallback> unknown`，否则退出码 1，不编造模型或倍率。

## 初始化接入（由 Agent 调研，不询问用户）

1. 探测本机实际使用的 harness（CLI、配置、进程），确认其启动、继续会话、模型查询、终止进程、压缩等命令与参数。
2. 复制 `assets/platform-example.sh` 到 `local/platforms/<id>/platform.sh`，按调研结果填写变量；需要选档时在 `local/platforms/<id>/model-picker.sh` 实现，输出 `<档id> <倍率>`。
3. 运行 `bash scripts/init-local-settings.sh --platform <id> [--cli <命令名>]` 生成 `local/local-settings.conf`，再补齐黑名单等本机差异。
4. 用 `bash harness.sh info`、`bash harness.sh compact`、`bash harness.sh model` 验证；命令不可用或未探测到就明确报告，不编造。

兼容要求：脚本兼容 macOS bash 3.2，禁止关联数组与大小写转换展开；仓库内不写真实本机路径、内网地址、token；平台命令和实现只留在 `local/`。
