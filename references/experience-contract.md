# 经验沉淀契约（experience-contract）

位置固定为 `<repo>/local/experience`（`local/` 已在 `.gitignore`），不依赖 `$PWD`。`harness.sh` 只做 sink 分发，不认识任何 sink 细节。

## 命令形态

```bash
bash harness.sh experience info
bash harness.sh experience add --title <短标题> --scene <触发场景> \
  --judge <判据> --how <做法> --counter <反例> [--tag <标签>]
```

`add` 的五个必填参数：`--title` `--scene` `--judge` `--how` `--counter`；缺任一退出 1 并说明缺什么；成功打印写入的绝对路径并退出 0。`info` 打印当前 sink 与落盘位置。

## sink 契约

sink 放在 `scripts/experience-sinks/<id>/experience-sink.sh`（小写连字符命名），由 `harness.sh` source 后调用两个函数：

| 函数 | 职责 | 约定 |
|---|---|---|
| `sink_info` | 打印 `current=<id>`、`dir=<绝对路径>`、`pattern=<文件命名模式>` | 退出 0 |
| `sink_add` | 接收上述参数，写一条经验 | 必填缺失退出 1；成功打印绝对路径并退出 0 |

可用环境变量：`ROOT`（仓库根，锚定路径，禁拼 `$PWD`）；`EXPERIENCE_SINK`（在 `local/local-settings.conf` 中覆写）。每条经验一个 md 文件，文件名即场景，默认模式 `YYYYMMDD-HHMMSS-<slug>.md`。

## 如何自写 sink

参考 [assets/experience-sink-example.sh](../assets/experience-sink-example.sh)（示例，不参与运行）：复制目录并实现 `sink_info` / `sink_add`，然后在 `local/local-settings.conf` 里设置 `EXPERIENCE_SINK=<id>`。bash 需兼容 macOS 3.2，禁止关联数组与 `${var,,}`。
