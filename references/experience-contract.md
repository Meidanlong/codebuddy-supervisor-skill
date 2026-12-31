# 经验沉淀契约（experience-contract）

经验数据与本机 sink 实现都在 `<repo>/local/`（gitignored），不依赖 `$PWD`。`harness.sh` 只做 sink 分发，不认识任何具体存储实现。仓库只保留本契约和模板 [assets/experience-sink-example.sh](../assets/experience-sink-example.sh)。

## 命令形态

```bash
bash harness.sh experience info
bash harness.sh experience add --title <短标题> --scene <触发场景> \
  --judge <判据> --how <做法> --counter <反例> [--tag <标签>]
bash harness.sh experience find --query <关键词> [--limit N]
```

`add` 五个必填参数：`--title` `--scene` `--judge` `--how` `--counter`；缺任一退出 1 并说明缺什么；成功打印写入的绝对路径并退出 0。`info` 打印当前 sink 与落盘位置。`find` 按需检索已有经验；sink 未实现时明确报错退出 1。

## sink 契约

sink 放在 `local/experience-sinks/<id>/experience-sink.sh`（小写连字符命名，本机维护，不提交），由 `harness.sh` source 后调用：

| 函数 | 职责 | 约定 |
|---|---|---|
| `sink_info` | 打印 `current=<id>`、`dir=<绝对路径>`、`pattern=<文件命名模式>` | 退出 0 |
| `sink_add` | 接收上述参数，写一条经验 | 必填缺失退出 1；成功打印绝对路径并退出 0 |
| `sink_find` | 可选：接收 `--query` `--limit`，检索已有经验 | 支持时由 `experience find` 调用；不支持则报错退出 1 |

可用环境变量：`ROOT`（仓库根，锚定路径，禁拼 `$PWD`）；`EXPERIENCE_SINK`（在 `local/local-settings.conf` 中设置）。每条经验一个 md 文件，默认命名 `YYYYMMDD-HHMMSS-<slug>.md`。第三方经验系统（如 OpenViking）作为本机 sink 实现接在 `local/experience-sinks/<id>/`，不可用时跳过，不阻塞主流程。

## 初始化与自写 sink

1. Agent 初始化时探测本机已有经验存储（如 OpenViking）；可用就把对应实现放入 `local/experience-sinks/<id>/` 并在 `local/local-settings.conf` 设置 `EXPERIENCE_SINK=<id>`。
2. 没有可用存储时，复制 `assets/experience-sink-example.sh` 到 `local/experience-sinks/local-files/experience-sink.sh`，设置 `EXPERIENCE_SINK=local-files`。
3. bash 需兼容 macOS 3.2，禁止关联数组与 `${var,,}`。
