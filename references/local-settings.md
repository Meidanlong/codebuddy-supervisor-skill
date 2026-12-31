# 本机配置（local-settings）

本机差异只允许出现在 `local/local-settings.conf`（gitignored），不进仓库。模板见 [assets/local-settings.template.conf](../assets/local-settings.template.conf)，可用 `scripts/init-local-settings.sh` 生成初版。

## 能写什么

只写与 `scripts/platforms/<id>/platform.sh` 默认值不同的变量，未改动项不要写：

- `PLATFORM`（写定后即本机长期默认，Router 不再每次询问；只有用户明确要求换平台才改，也可用环境变量临时切换）
- `<ID>_BIN`（**通常不用写**：命令在 PATH 或常见安装目录里就能自动解析；写了失效也会自动重探）、`<ID>_RUN_TEMPLATE`、`<ID>_MODEL_PICKER`、`<ID>_MODEL_BLACKLIST`、`<ID>_MODEL_FALLBACK`、`<ID>_MODEL_LIMIT_TTL`、`<ID>_PROCESS_MATCH`、`<ID>_KILL_COMMAND`
- `EXPERIENCE_SINK`

模板里所有行默认注释，直接复制即「无覆写」（`harness.sh info` 的 `overrides=none`）。取消注释并赋值后，`info` 会列出命中的变量名。

## 占位符规则

`<ID>_RUN_TEMPLATE` 与 `<ID>_KILL_COMMAND` 只支持四个占位符：`{bin}` `{model}` `{prompt}` `{session}`。`run` 不传 `--model` 时，`--model {model}` 整段省略，因此模板中的模型片段请写成 `--model {model}` 或 `--model={model}`。值中不要写公司内网地址、真实本机路径或真实 token；本机路径用占位符 `<本机 CLI 路径>` 替换后再填实际值。

加载顺序见 [platform-contract.md](platform-contract.md)。
