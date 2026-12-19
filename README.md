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
- **经验沉淀闭环**：每次任务后把踩坑与有效做法沉淀进 `references/lessons-learned.md`，下次执行前先查；另有**日度复盘**（每日凌晨 00:30，并入「每日对话复盘」任务，绑定本机 MeicBook-2019；对比前一日，`scripts/daily_review.sh --date <date>` 出报告到 `~/.codebuddy/reviews/`，含预估准确率 / token 效率 / 昨日优化回访 / 本机优化 / 通用优化各节，优化四段式、通用项走闭环、本机项不 push）——详见 SKILL.md「日度复盘」。预估用 `cb_receipt.sh --est/--type` 打卡、`est_hint.sh` 取建议，`references/estimates.md` 只刷新 AUTO 段。
- **执行超期主动排查根因**：CodeBuddy 长时间无进展时，豆包主动诊断（空转 / 卡凭证 / 超能力 / 沙箱网络）并修正再继续，不干等。

## 派发拓扑与验收口径（与 DMP 同口径）

- **智能 session 拆分**：派发前先算**写目标集合**（文档 URL / 仓 / JSON）。写集互斥 → 各开一路全新 session、任务卡自包含、默认并行 2~3 路；写集重叠 → 串行；同一写目标第二轮返工且 turns 低才同 session 续跑；前序探索重、后续多路互斥写 → `CB_FORK=1` 分叉。详见 SKILL.md「派发拓扑」。
- **一卡一件事**：一张任务卡只允许一个写目标，禁止把多个独立写目标塞进一张卡（实测会推到 150+ turns）。
- **探针卡**：拿不准的写入能力/权限，先派 ≤60s 单点探针卡，通过再放正式卡。
- **回执与验收**：回执 ≤30 行 + ≤10 行 PASS/FAIL 断言表，大产物只给文件路径；监督方只按断言表验收；结构类改只看 outline/骨架、禁整篇回读；打回一次说透；超时先看现状再重派。
- **成本度量 / 模型口径 / 回执节奏**：每次派发把 elapsed / turns / token 记一行进 evidence（见下文「成本度量」）；模型每个任务开始按性价比阶梯取当前可用的最便宜档并首行打屏 `model=<id> rate=<x0.00> rank=1 ladder=<n>`（见「模型口径」）；派发一行、回执一张卡，禁攒到最后一次性汇报。

## 模型口径（性价比阶梯）

**每个任务开始，必须先解析本机账号模型目录**（`~/.codebuddy/local_storage/entry_*.info`），取倍率最低一档（`x0.00` 免费优先）并按**倍率升序**建立候选链（同倍率按 `isDefault` → 上下文窗口大 → 支持工具调用排序）。始终用**当前可用的最便宜档**；该档限流 / 被关闭 / 不可用时，自动沿链**逐级降级**到第二、第三……档。**禁止写死任何模型名作为兜底档**。派发首行打屏 `model=<id> rate=<x0.00> rank=1 ladder=<链长度>`（无倍率写 `rate=?`）。

- 每次任务开始实时解析一次，同一任务内多批次复用解析结果（`CB_MODEL_ID` / `CB_RATE`）；不做跨任务缓存。
- 撞限流顺序：退避 30s 同档重试一次（`RETRY=1 backoff=30s`）→ 仍限流沿阶梯换下一档（`FALLBACK=<下一档id> rate=<x.xx> rank=<k> reason=ratelimit`）→ 逐级推进直到成功或全链耗尽（`LADDER_EXHAUSTED=<n>`，退出码 96）。不可用（`400 not allowed` / 模型不存在 / 被关闭）不退避，直接换下一档（`reason=unavailable`）。
- `--verdict` 第二行追加 `MODEL=<最终档> LADDER=<尝试档数>`，第三行为 `FALLBACK=<none|ratelimit|unavailable> rank=<k>`。
- 免费档并发上限 2，降级到非免费档可到 4；**账号级限流，并发越高越早打满**。
- `SUSPECT=no-output`（rc=0、零改动、result 去空白 <40 字符）只打屏不改退出码；Router 见到 `SUSPECT=1` 必须复核，不得直接当成功。
- 质量例外：最便宜档跑挂（`rc≠0` 或结果不达标）时当次任务可显式升档，不做按任务类型的预分级路由；用户显式 `CB_MODEL` 才指定模型。
- 详细档位与倍率见 [`references/models.md`](references/models.md)。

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
| `--report` | 等价于 `--extract "CB REPORT"`；与 `--extract` 互斥。超 40 行截断为前 40 行 + 1 行标注；缺块不判 93，退化为日志尾 40 行 + 提示行。 |
| `--verdict` | 判决输出：首行 `model= rate= rank= ladder=`，次行 `RC= ELAPSED= TURNS= FILES= MODEL= LADDER=`，第三行 `FALLBACK= rank=`；与 `--extract/--report` 互斥。 |
| `--timeout <秒>` | 超时杀进程组（优先 setsid，缺失走 python3 `os.setsid`，都不可用则降级并 WARN），退出码 92。 |
| `--prompt-file <文件>` | 从文件读任务描述（支持中文多行），与位置任务描述互斥。 |
| `CB_FORK=1`（环境变量） | 与 `--session-id` 同用时追加 `--resume --fork-session`：从该 session 分叉一个新 session 继续跑，原 session 不被污染；适合「前序探索重、后续多路互斥写」。两个 flag 均已确认 CLI 支持。 |
| `CB_TOOLS`（环境变量） | 默认注入 `--tools "Read,Write,Edit,Grep,Glob,Bash"`（省轮次）；`CB_TOOLS=default` 不加该参数，其他值原样透传。 |
| `CB_MODEL_ID`/`CB_RATE`（环境变量） | 同一任务多批次复用首行解析结果（不跨任务缓存）。 |

退出码（优先级 **92 > CB 非零码 > 96 > 黑名单 3 > 缺块 93 > 0**）：`0` 正常；`2` 参数错误；`3` 黑名单命中；`92` 超时；`96` 性价比阶梯全链耗尽（打屏 `LADDER_EXHAUSTED=<n>`）；`93` 显式抽取且 CB 退出码 0 但缺闭合块（`--report` 缺块不判 93，退化为日志尾 40 行）；其余非零码原样透传 CB。`--exec` 注入的 8 行 CB REPORT 约定仅提示，不带 `--extract/--report` 时缺块不判失败。完成后原子写 `<日志>.done`，供外部阻塞等待/判定、替代轮询 stdout。

**等待口径（防空等）**：`.done` 永远写在**真实运行日志旁**（`~/.codebuddy/runs/.../<日志>.done`，路径从 `cb_run.sh` stderr 首行的 `log=...` 解析）；`/tmp` 下重定向 stdout 的文件旁**没有** `.done`，盯它只会空等（2026-12 实测空等 7 分钟的根因）。优先一次阻塞：`until [ -f "<runlog>.done" ]; do sleep 20; done`。

**成本度量**：每次派发把一行成本记录追加进该任务的 evidence（字段约定：`ts | 任务 | session | rc | elapsed_s | turns | in_tokens | out_tokens | log`；elapsed/turns 取自 `.done`，token 取自 `--verdict` 的 json 或 session jsonl 末次 usage，取不到记 `n/a`）。该记录供**日度复盘**聚合（`scripts/daily_review.sh`，从 runs/*.log.done 与 projects/**/*.jsonl usage 取数，取不到记 n/a、不估算）。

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
│   ├── cb_run.sh         # 调用 CodeBuddy CLI 的封装脚本（动态选型 + 落盘/抽取/超时/CB_FORK 分叉）
│   ├── pick_model.sh     # 性价比阶梯：每次任务开始实时解析、按倍率升序建候选链（无缓存）
│   └── fetch_pricing.sh  # 抓取官方定价页、抽取价格关键词
├── tests/
│   ├── run.sh            # 回归测试（10 组用例，隔离环境）
│   └── stub/codebuddy    # CLI 替身，隔离真实凭证与 CLI
└── references/
    ├── models.md         # 模型档位与成本参考（不写死价格）
    ├── lessons-learned.md# 踩坑与验证过的做法（持续沉淀）
    └── sessions.md       # 业务方向 → session 名映射（本地维护，gitignore）
```

## License

MIT
