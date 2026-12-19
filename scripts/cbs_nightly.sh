#!/bin/bash
# cbs_nightly.sh — CBS 独立日度复盘本机执行入口（由 launchd 每日 01:00 触发，本脚本不装 launchd）。
#
# 用法:
#   cbs_nightly.sh [--date YYYY-MM-DD] [--dry-run]
#     --date     复盘日期（前一日）；省略默认昨日（Asia/Shanghai）
#     --dry-run  只打计划（日期/锁路径/模型/将执行的命令），不执行任何写操作
#
# 流程：替换 nightly-review.md 的 {{DATE}} → /tmp/cbs-nightly-<date>.md
#       → 跑 daily_review.sh 出报告 → 调 cb_run.sh --exec --prompt-file ... --report --timeout 3600。
# 幂等锁：~/.codebuddy/reviews/.nightly-<date>.lock，内容 ok 则 SKIP。
# 日志：~/.codebuddy/runs/<today>/<HHMMSS>-cb-nightly-<pid>.log（与现有命名一致）。
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CB_HOME="${CB_HOME:-${HOME:-$PWD}/.codebuddy}"
REVIEW_DIR="${CB_REVIEW_DIR:-$CB_HOME/reviews}"
RULE="$ROOT/references/nightly-review.md"
DR="$ROOT/scripts/daily_review.sh"
CBRUN="$ROOT/scripts/cb_run.sh"

DATE=""; DRY=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --date) DATE="${2:-}"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    --help|-h) sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) shift ;;
  esac
done

# 默认昨日（Asia/Shanghai）：优先 GNU date，BSD date 兜底
if [[ -z "$DATE" ]]; then
  DATE="$(TZ=Asia/Shanghai date -d yesterday +%Y-%m-%d 2>/dev/null || TZ=Asia/Shanghai date -v-1d +%Y-%m-%d 2>/dev/null)"
fi
[[ "$DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || { echo "日期格式错误: $DATE" >&2; exit 2; }
LOCK="$REVIEW_DIR/.nightly-$DATE.lock"
TODAY="$(date +%Y-%m-%d)"

# 模型：复用现有阶梯解析（pick_model.sh --list 首档），导出 CB_MODEL；取不到沿用 cb_run 默认
MODEL_FIRST=""
if picked="$(bash "$ROOT/scripts/pick_model.sh" --list 2>/dev/null)"; then
  MODEL_FIRST="$(printf '%s\n' "$picked" | head -1 | awk '{print $1}')"
fi
[[ -n "$MODEL_FIRST" ]] && export CB_MODEL="$MODEL_FIRST"

PROMPT="/tmp/cbs-nightly-$DATE.md"
LOGDIR="$CB_HOME/runs/$TODAY"
LOG="$LOGDIR/$(date +%H%M%S)-cb-nightly-$$.log"
RUN_CMD="bash \"$CBRUN\" --exec --prompt-file \"$PROMPT\" --session-id cb-nightly --report --timeout 3600"

echo "DATE=$DATE"
echo "LOCK=$LOCK"
echo "MODEL=${CB_MODEL:-<cb_run-default>}"
echo "PROMPT=$PROMPT"
echo "LOG=$LOG"

if [[ "$DRY" == "1" ]]; then
  echo "PLAN dry-run: 不创建锁、不写报告、不派发"
  echo "PLAN cmd: bash \"$DR\" --date $DATE && $RUN_CMD"
  exit 0
fi

# 幂等锁：已 ok 直接跳过
if [[ -f "$LOCK" && "$(cat "$LOCK" 2>/dev/null)" == "ok" ]]; then
  echo "SKIP already done $DATE"
  exit 0
fi

mkdir -p "$REVIEW_DIR" "$LOGDIR" 2>/dev/null || { echo "无法创建目录" >&2; exit 1; }
# 替换 {{DATE}} 生成规程 prompt（只替换字面占位符）
sed "s/{{DATE}}/$DATE/g" "$RULE" > "$PROMPT" || exit 1

# 跑 daily_review（失败退出码直接透传）
bash "$DR" --date "$DATE" || exit $?

# 派 CB 执行复盘规程，日志走现有命名；stdout 同步落 LOG
bash "$CBRUN" --exec --prompt-file "$PROMPT" --session-id cb-nightly --report --timeout 3600 > "$LOG" 2>&1
rc=$?
if [[ "$rc" -eq 0 ]]; then printf 'ok' > "$LOCK"; fi
exit "$rc"
