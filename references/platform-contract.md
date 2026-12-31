# 平台契约（platform-contract）

流程只通过根目录 `bash harness.sh` 的子命令与引擎交互，不直接拼任何引擎命令。harness.sh 的加载链：

1. `PLATFORM=${PLATFORM:-codebuddy}`（脚本内默认，不落文件）
2. `source scripts/platforms/<id>/platform.sh` → 提供该平台的全部默认值
3. 若存在 `local/local-settings.conf` → source 覆盖同名变量
4. 解析 CLI 路径（`scripts/resolve-command.sh`，见下节）
5. 执行子命令

`info` 打印四行：`default=codebuddy`、`platform=<实际>`、`overrides=<命中的覆写变量名，逗号分隔或 none>`、`bin=<本机解析出的 CLI 绝对路径>`。三行旧口径已废弃：`default=codebuddy`、`platform=<实际>`、`overrides=<命中的覆写变量名，逗号分隔或 none>`。`info` 与 `run` 都必须用 `command -v` 检查 `<ID>_BIN`，取不到时输出「未找到 CLI: <bin>，可设置 <ID>_BIN」并以退出码 2 结束，禁止 `exit 0` 假成功。

## CLI 路径解析（不写死任何机器的安装位置）

平台适配层只声明「命令叫什么、怎么运行」，装在哪由 `scripts/resolve-command.sh` 在本机自己找。解析顺序：

1. `<ID>_BIN` 给的是可执行路径 → 直接用（本机配置里已固化的情况）
2. 路径失效或没给路径 → 按命令名找，优先 nvm 布局里版本号最大的（多版本共存取新的）
3. 再找 PATH
4. 再找常见安装位置：volta、bun、npm-global、asdf、`~/.local/bin`、`~/bin`、`/opt/homebrew/bin`、`/usr/local/bin`、`/opt/local/bin`，以及 `HARNESS_BIN_SEARCH_DIRS`（冒号分隔，可选）

规则：

- 解析结果写回并导出 `<ID>_BIN`（绝对路径），`run` / `model` / `kill` 一律用这个值；`info` 的 `bin=` 行显示它。
- 本机配置里的路径失效（例如被别的机器的配置覆盖、或 nvm 版本升级后路径变了）→ 打一行告警后自动重探，**不阻断**，不需要人工改配置。
- 反过来的例外：显式 `--bin` 指定的路径不可用时报错退出 2，不做替换——显式参数必须说话算数。
- 自动解析不算「本机覆写」，`overrides` 只列真正写了不同值的变量。

## 八项能力 + limit + result

| 子命令 | 必须做的事 | 输出 |
|---|---|---|
| `info` | 检查 CLI，打印默认平台、实际平台、命中的覆写变量、解析出的 CLI 路径 | 四行文本 |
| `run` | 按变量契约拼出一次非交互派发并启动；`--model` 可选，省略时整段去掉 `--model` 片段；`--dry-run` 只打印拼装命令 | 无（前台执行，由外层托管） |
| `model` | 有 `<ID>_MODEL_PICKER` 则走 picker，否则输出 `<ID>_MODEL_FALLBACK` 兜底档；picker 必须通过 `<ID>_BIN` 取 bin（支持 `--bin` 显式指定，优先级 `--bin` > 环境变量 > 默认命令名），不得假设 PATH 里有 | 一行 `<档id> <倍率>` |
| `limit` | 记 / 查撞限额的档：`--model <档id>` 写一条 `<档id><TAB><epoch 秒>`（同档覆盖、顺手清过期），`--list` 打印每档剩余有效期 | 文本 |
| `session-file` | 输出该 session 的会话落盘文件绝对路径；`--project-root` 显式给根，默认 `git rev-parse --show-toplevel`，失败报错 | 一行路径 |
| `ps` | 按 `<ID>_PROCESS_MATCH` 列出运行中的会话 | 文本 |
| `kill` | 按 `<ID>_KILL_COMMAND` 终止指定会话 | 文本 |
| `compact` | 说明自动压缩机制并退出 0 | 文本 |
| `experience` | 本机经验沉淀：`add` 写一条、`info` 打印当前 sink 与落盘位置（见 [experience-contract.md](experience-contract.md)） | 文本 |
| `result` | `--out <file> [--lines 20]`，只输出日志尾部 N 行 | 文本 |

`run` 的必选参数：`--prompt-file` `--session` `--out` `--err`；可选：`--model` `--extra` `--dry-run`。任何子命令失败必须非 0 退出，并把原因写 stderr；无参数或未知子命令打印 usage 并退出码 1。picker 的 bin 不存在或不可执行时提示可设 `<ID>_BIN` 或 `--bin` 并退出码 2；取不到实时白名单时若有 `<ID>_MODEL_FALLBACK` 则输出 `<fallback> unknown` 并退出 0，否则退出码 1 并说明原因。

## 变量契约

默认值只在 `scripts/platforms/<id>/platform.sh` 里定义；`local/local-settings.conf` 只写与默认值不同的项。`<ID>` 为 `PLATFORM` 的大写形式（连字符转下划线）。

| 变量 | 含义 |
|---|---|
| `PLATFORM` | 平台 id，对应 `scripts/platforms/<id>/` |
| `<ID>_BIN` | CLI 命令名（推荐，默认值就是命令名）或可执行路径；写路径时失效会自动重探。校验与解析由 `scripts/resolve-command.sh` 完成 |
| `<ID>_RUN_TEMPLATE` | 派发命令模板，占位符 `{bin}` `{model}` `{prompt}` `{session}` |
| `<ID>_MODEL_PICKER` | 选档脚本路径（相对仓库根或绝对路径），可为空 |
| `<ID>_MODEL_BLACKLIST` | 逗号分隔的排除档 id，非空时透传给 picker |
| `<ID>_MODEL_FALLBACK` | 无 picker 时的兜底档 `<档id> <倍率>` |
| `<ID>_MODEL_LIMIT_TTL` | 限额记录的有效期秒数（默认 1800）。撞限额的档只在这段时间内被跳过，过后自动恢复；记录文件是本机层 `local/limited.tsv`（账号级，可用 `CB_MODEL_LIMIT_FILE` 改） |
| `<ID>_PROCESS_MATCH` | `ps` 用的进程匹配串 |
| `<ID>_KILL_COMMAND` | `kill` 命令模板，占位符 `{bin}` `{session}` |
| `EXPERIENCE_SINK` | experience sink id，对应 `scripts/experience-sinks/<id>/` |

占位符仅四个：`{bin}` `{model}` `{prompt}` `{session}`。不传 `--model` 时，`--model {model}`（或 `--model={model}`）整段省略，不留空参数。

## 如何自接平台

新平台必须满足与内置 `codebuddy` 平台相同的**八个能力语义**——不是命令相同，而是「输入同样的入参、产出同样的结果」。以内置的 codebuddy 平台为基准实现，逐条契约要求如下：

1. **派发（`run`）**：给定 prompt 文件、会话 id、可选模型与输出/错误路径，非交互执行一次，把 stdout / stderr 重定向到指定文件，并落 `rc=` 退出码；不传模型时整段省略模型参数，仍能派发。
2. **选档（`model`）**：输出当前可用最低单价档 `<档> <倍率>` 一行；支持 `--list` / `--exclude` / `--exclude-file`；无选档脚本时输出兜底档。
2.1 **限额记录（`limit`）**：能记 `/ 查`撞限额的档，记录必须带时间戳并按 `<ID>_MODEL_LIMIT_TTL` 自然过期（不许永久拉黑），落本机层、账号级共用；剔除后若候选全空，必须忽略限额记录重试而不是报无档。
3. **会话文件定位（`session-file`）**：给定 `--session` 与 `--project-root`（或 git 根），输出会话落盘文件绝对路径一行；不拼 `$PWD`。
4. **查进程（`ps`）**：按 `<ID>_PROCESS_MATCH` 列出运行中的会话。
5. **结束进程（`kill`）**：按 `<ID>_KILL_COMMAND` 终止指定会话。
6. **压缩（`compact`）**：说明自动压缩机制并退出 0。
7. **落经验（`experience`）**：`add` 写一条、`info` 打印当前 sink 与落盘位置，路径锚定显式根。
8. **取结果尾部（`result`）**：`--out <file> [--lines 20]`，只输出尾部 N 行。

**不要照抄某个平台的命令行；按契约实现即可。** 具体命令参数只出现在 `scripts/platforms/codebuddy/` 下，契约文档不写平台命令原文。

落地步骤：

1. 新建 `scripts/platforms/<id>/platform.sh`，定义上表全部变量（小写连字符命名，不用缩写）。`<ID>_BIN` 一律写命令名（如 `claude`），不写任何机器的绝对路径。
2. 需要自定义选档时，新建 `scripts/platforms/<id>/model-picker.sh`，输出 `<档id> <倍率>` 一行，支持 `--list` / `--exclude` / `--exclude-file`；把相对路径填进 `<ID>_MODEL_PICKER`。
3. 用 `PLATFORM=<id> bash harness.sh info` 验证加载链——`bin=` 行必须解析出绝对路径；解析不到时把安装目录加进 `HARNESS_BIN_SEARCH_DIRS`，或在 `local/local-settings.conf` 写 `<ID>_BIN`（见 [local-settings.md](local-settings.md)），不改平台默认值文件。
4. 所有脚本兼容 macOS bash 3.2：禁止关联数组与大小写转换展开，不出现内网地址、真实本机路径或真实 token。
