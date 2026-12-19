# 预估基线（由日度复盘自动刷新，仅 AUTO 段）

本文件由 `scripts/daily_review.sh` 每次复盘时刷新 AUTO 标记段（段首段尾为 HTML 注释标记）。段外内容为手写说明，刷新时逐字不动。

<!-- AUTO:EST -->
- 刷新日期: 2026-12-19
- 预估样本: 0；中位绝对偏差: n/a 分钟；超估: 0；低估>50%: 0
- scan: 默认基线 ≤5 min (samples=0, 样本不足用默认基线)
- doc: 默认基线 ≤5 min (samples=0, 样本不足用默认基线)
- fix: 默认基线 ≤6 min (samples=0, 样本不足用默认基线)
- edit: 默认基线 ≤8 min (samples=0, 样本不足用默认基线)
- test: 默认基线 ≤10 min (samples=0, 样本不足用默认基线)
<!-- /AUTO:EST -->

## 手写说明（刷新不动）

- 估算样本来自 `cb_receipt.sh --est <分钟> --type <type>` 追加的 `~/.codebuddy/reviews/estimates.tsv`。
- 派发前用 `scripts/est_hint.sh --type <type>` 取建议，样本 ≥5 时给 p50/p90，否则用默认基线。
- 默认基线：scan 5 / doc 5 / fix 6 / edit 8 / test 10（分钟）。
- 预估准确率判据：中位绝对偏差逐周下降；连续两周反向须在复盘「异常与反思」单列原因。
