# 本机配置（local-settings）

本机差异与实现只允许出现在 `local/`（gitignored），不进仓库：

- `local/local-settings.conf`：本机选择与覆写
- `local/platforms/<id>/`：所选 harness 的平台适配、选档脚本与辅助脚本
- `local/experience-sinks/<id>/`：经验存储实现
- `local/experience/`：经验数据；`local/platforms/<id>/model-limit.tsv`：该平台的限额记录（`<档id>\t<ts>[\t<until_epoch>]`，有 until 按 until 判、无 until 按 ts+TTL 判、until 已过即恢复选档；到期时刻由 Router 读懂返回后经 `--until <epoch>` 传入，脚本不解析 429、不正则匹配平台返回文本；到期自动恢复、仍限额就再记一次再取下一档）；其他运行日志与缓存

模板见 [assets/local-settings.template.conf](../assets/local-settings.template.conf) 与 [assets/platform-example.sh](../assets/platform-example.sh)。初始化由 Agent 探测本机 harness 和命令后生成并写入，不预设平台、不询问用户。

## local-settings.conf 能写什么

- `PLATFORM`（必填，对应 `local/platforms/<id>/platform.sh`；写定后为本机长期默认，只有用户明确要求换平台才改）
- 平台变量：`<ID>_BIN`、`<ID>_RUN_TEMPLATE`、`<ID>_MODEL_PICKER`、`<ID>_MODEL_BLACKLIST`、`<ID>_MODEL_FALLBACK`、`<ID>_PROCESS_MATCH`、`<ID>_KILL_COMMAND`（`<ID>` 为平台 id 大写、连字符转下划线）。限额 TTL 与记录不是配置项，而是平台目录里的两个固定文件 `model-limit-ttl`（一行秒数，缺文件按 1800）与 `model-limit.tsv`（撞限额记录），picker 与 limit 读同一份、不做环境变量覆盖；`<ID>_MODEL_BLACKLIST` 是"没达到开发标准"的静态剔除，与限额无关，可为空，禁止久置黑名单
- `EXPERIENCE_SINK`（对应 `local/experience-sinks/<id>/`）

只写与平台适配默认值不同的项。模板里所有行默认注释。

## 占位符规则

`<ID>_RUN_TEMPLATE` 与 `<ID>_KILL_COMMAND` 只支持四个占位符：`{bin}` `{model}` `{prompt}` `{session}`。`run` 不传 `--model` 时，`--model {model}` 或 `--model={model}` 整段省略。

## 平台与 sink 的实现位置

- 平台适配：`local/platforms/<id>/platform.sh`，定义平台默认值与可选钩子 `platform_session_file` / `platform_compact`；同目录固定放 `model-limit-ttl`（限额 TTL，一行秒数）与 `model-limit.tsv`（限额记录）。
- 选档脚本：`local/platforms/<id>/model-picker.sh`，输出 `<档id> <倍率>`。
- 经验 sink：`local/experience-sinks/<id>/experience-sink.sh`，实现 `sink_info` / `sink_add`，可选 `sink_find`。

这些实现都与具体机器/平台相关，禁止提交到仓库。加载顺序见 [platform-contract.md](platform-contract.md)。
