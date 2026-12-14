# Doubao Supervises CodeBuddy

让豆包作为监督者指挥 CodeBuddy CLI 执行编码任务，节省豆包 token。

## 角色分工

| 角色 | 职责 |
|---|---|
| 豆包（监督者） | 接需求 / 问清楚 / 审方案 / 验结果 |
| CodeBuddy（执行者） | 写代码 / 改文件 / 跑命令 / 跑测试 |

豆包负责"想清楚"和"把关"，CodeBuddy 负责"动手做"。豆包只做需求澄清、方案评审和结果验收，把实际的读写文件、执行命令、跑测试等重活交给 CodeBuddy，从而把昂贵的豆包 token 省下来。

## 核心协作原则

- **三层协作（你 → 我 → CodeBuddy）**：你提需求与拍板，豆包只做澄清 / 审方案 / 验收，CodeBuddy 负责动手。
- **中 / 大任务必须先出方案，小任务直接派发**：中/大任务先让 CodeBuddy 给出方案、确认后再动手；小任务（只读/单点/可逆）按任务分级口径直接派发、不强制出方案。
- **删除 / 卸载 / 改配置走三步审核法**：列清单 → 交你审核 → 确认后执行，不可逆操作不绕过。
- **经验沉淀闭环**：每次任务后把踩坑与有效做法沉淀进 `references/lessons-learned.md`，下次执行前先查。
- **执行超期主动排查根因**：CodeBuddy 长时间无进展时，豆包主动诊断（空转 / 卡凭证 / 超能力 / 沙箱网络）并修正再继续，不干等。

## 模型配置

CodeBuddy CLI 支持灵活配置底层模型（与 `SKILL.md` 模型表、`references/models.md` 一致）。**默认档不写死模型名，派发前动态选型**：

- **默认（文本 / 编码 / 看图）：动态选型** —— `scripts/pick_model.sh` 读本机账号级模型目录，取**倍率最低的一档**（性价比最高），同档内按 `isDefault` → 上下文窗口大 → 支持工具调用 排序。结果按天缓存在 `<skill根>/.cache/model`，每天只解析一次；`--refresh` 立即重新解析。
- **取不到模型表时**：脚本不输出内容，`cb_run.sh` 会省略 `--model`，交给 CLI 自己的默认——不会因为选不出来就派发失败。
- **兜底 `glm-5.3-flash`**：x0.08。默认档撞每日限额时，用 `CB_MODEL=glm-5.3-flash` 显式切。
- **高质量 `hy4std`**：x0.29，复杂重构 / 深度推理，用户点名才上。
- **不用其他高倍率档**（`deepseek-v4-pro` / `kimi-k3-2` / `glm-5.3` / `space-bunny`），除非用户显式点名。

> 为什么不再写死：`hy3` 曾长期作为默认档，服务端调整后企业账号直接 `400 model not allowed`，写死的模型名会突然全线失败。动态选型让档位跟服务端走，文档不承担涨价/下架风险。

其他接入方式：

- **本地模型**
  - Ollama / vLLM：本地部署、零 API 成本，适合隐私敏感或离线场景。
- **第三方 API**
  - MiniMax / 智谱（GLM）/ Moonshot（Kimi）：通过自定义端点接入，按各家官方 API 计费。

详细档位与倍率见 [`references/models.md`](references/models.md)。

## cb_run.sh 参数与日志

`scripts/cb_run.sh --plan/--exec "<任务>"` 默认把全量输出落盘，stdout 仍照常显示全量输出。

| 参数 | 作用 |
|---|---|
| `--session-id <名>` | 复用业务方向 session（见 SKILL.md「Session 管理」）。 |
| `--log-file <路径>` | 自定义日志路径；默认 `~/.codebuddy/runs/<YYYY-MM-DD>/<HHMMSS>-<session\|nosession>.log`。 |
| `--extract <标记>` | 抽取模式：stdout 只输出最后一个 `=== <标记> BEGIN ===` … `=== <标记> END ===` 完整块 + 2 行元信息（rc/elapsed/lines、log 路径）；未闭合尾块忽略。 |
| `--report` | 等价于 `--extract "CB REPORT"`；与 `--extract` 互斥。 |
| `--timeout <秒>` | 超时杀进程组（优先 setsid，缺失走 python3 `os.setsid`，都不可用则降级并 WARN），退出码 92。 |
| `--prompt-file <文件>` | 从文件读任务描述（支持中文多行），与位置任务描述互斥。 |

退出码（优先级 **92 > CB 非零码 > 黑名单 3 > 缺块 93 > 0**）：`0` 正常；`2` 参数错误；`3` 黑名单命中；`92` 超时；`93` 显式抽取且 CB 退出码 0 但缺闭合块；其余非零码原样透传 CB。`--exec` 注入的 8 行 CB REPORT 约定仅提示，不带 `--extract/--report` 时缺块不判失败。完成后原子写 `<日志>.done`，供外部阻塞等待/判定、替代轮询 stdout。

**日志安全**：`~/.codebuddy/runs` 目录 700、文件 600，不进任何 git。日志**可能含凭证、命令、路径等敏感信息，脚本不自动清理**，按需手动清理：

```bash
find ~/.codebuddy/runs -mtime +7 -delete
```

本地回归：`/bin/bash tests/run.sh` 用 `tests/stub/codebuddy` 隔离 HOME/PATH/端口/模型/凭证，不触碰真实 CLI。

## 快速开始

1. **安装 CodeBuddy**：安装 CodeBuddy CLI 并完成登录。
2. **放置技能**：把 `SKILL.md`（连同 `scripts/`、`references/`）放到豆包的 skills 目录。
3. **跟豆包说任务**：用自然语言把要做的事告诉豆包。
4. **豆包派给 CodeBuddy**：豆包澄清需求、拆解任务后，通过 CodeBuddy CLI 派发执行。
5. **豆包验收**：CodeBuddy 完成后，豆包检查改动与测试结果，确认是否达标。

## 目录结构

```
doubao-supervises-codebuddy/
├── SKILL.md              # 豆包侧技能定义（含三层协作 / 三步审核法 / 经验沉淀闭环）
├── README.md             # 本文件
├── scripts/
│   ├── cb_run.sh         # 调用 CodeBuddy CLI 的封装脚本（动态选型 + 落盘/抽取/超时）
│   ├── pick_model.sh     # 动态选型：取最低倍率档，按天缓存到 .cache/model
│   └── fetch_pricing.sh  # 抓取官方定价页、抽取价格关键词
├── tests/
│   ├── run.sh            # 回归测试（9 组用例，隔离环境）
│   └── stub/codebuddy    # CLI 替身，隔离真实凭证与 CLI
└── references/
    ├── models.md         # 模型档位与成本参考（不写死价格）
    ├── lessons-learned.md# 踩坑与验证过的做法（持续沉淀）
    └── sessions.md       # 业务方向 → session 名映射（本地维护，gitignore）
```

## License

MIT
