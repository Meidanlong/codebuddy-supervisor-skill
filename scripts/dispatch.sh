#!/usr/bin/env bash
# dispatch.sh — 派发一个 CodeBuddy / Claude 主 session 执行任务（后台启动，立即返回）
#
# 用法:
#   dispatch.sh --engine <codebuddy|claude> ( --prompt-file <文件> | "<任务描述>" )
#               [--cwd <目录>] [--session-id <业务名>] [--log <路径>] [--dry-run]
#
#   --engine      codebuddy（默认，可用 CBS_ENGINE 覆盖）或 claude
#   --cwd         任务工作目录，默认 ~/workspace
#   --session-id  业务方向名；同一方向复用同一个名字（Claude 引擎会自动派生稳定 UUID）
#   --log         日志路径，默认 ~/.cbs/runs/<日期>/<时分秒>-<session|nosession>.log
#   --dry-run     只打印将执行的命令，不启动
#
# 输出: ENGINE=... PID=... LOG=...
# 进度: 用 scripts/progress_poll.sh 轮询 <cwd>/.task/progress.json
set -uo pipefail

ENGINE="${CBS_ENGINE:-codebuddy}"
CWD="$HOME/workspace"
SESSION_ID=""
LOG_FILE=""
PROMPT=""
PROMPT_FILE=""
DRY_RUN=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --engine)      ENGINE="${2:-}"; shift 2 ;;
    --cwd)         CWD="${2:-}"; shift 2 ;;
    --session-id)  SESSION_ID="${2:-}"; shift 2 ;;
    --log)         LOG_FILE="${2:-}"; shift 2 ;;
    --prompt-file) PROMPT_FILE="${2:-}"; shift 2 ;;
    --dry-run)     DRY_RUN=1; shift ;;
    -h|--help)     sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    --)            shift; PROMPT="${1:-}"; shift $(( $# ? 1 : 0 )) ;;
    -*)            echo "未知参数: $1" >&2; exit 2 ;;
    *)             PROMPT="${PROMPT:-$1}"; shift ;;
  esac
done

if [[ -n "$PROMPT_FILE" ]]; then
  [[ -f "$PROMPT_FILE" ]] || { echo "prompt-file 不存在: $PROMPT_FILE" >&2; exit 2; }
  PROMPT="$(cat "$PROMPT_FILE")"
fi
[[ -n "$PROMPT" ]] || { echo "缺少任务描述（位置参数或 --prompt-file）" >&2; exit 2; }
[[ "$ENGINE" == "codebuddy" || "$ENGINE" == "claude" ]] || { echo "未知引擎: $ENGINE（可选 codebuddy|claude）" >&2; exit 2; }

# nvm 的 node 优先（codebuddy 的 shebang 是 env node）
NVM_NODE_BIN="$(ls -d "$HOME"/.nvm/versions/node/*/bin 2>/dev/null | sort -V | tail -1)"
[[ -n "$NVM_NODE_BIN" ]] && export PATH="$NVM_NODE_BIN:$PATH"
command -v "$ENGINE" >/dev/null 2>&1 || { echo "找不到 $ENGINE 可执行文件（PATH=$PATH）" >&2; exit 127; }

# 进度契约：主 session 必须维护 .task/progress.json
CONTRACT='
---
进度契约（必须遵守）：在任务工作目录下维护唯一状态文件 .task/progress.json：
{"state":"running|success|failed|waiting_for_clarification","phase":"planning|implementing|running_tests|reviewing","updated_at":"<ISO 时间>","events":[{"time":"<ISO 时间>","session":"main","type":"phase|progress|test|error|summary","message":"一句话结论","read":false,"log_path":""}]}
1. 方案确认后写入首条 phase 事件；阶段切换、子任务完成、测试变化、失败、结束各追加一条。
2. 子 session 只向主 session 汇报一句话，由主 session 统一写入；每条 message 保持一句话，完整输出写独立文件并把路径填到 log_path。
3. 高频内部动作不写；结束时追加 summary 事件并把 state 置为 success 或 failed。
'
FULL_PROMPT="${PROMPT}${CONTRACT}"

# 会话参数
SESSION_ARGS=()
if [[ -n "$SESSION_ID" ]]; then
  if [[ "$ENGINE" == "codebuddy" ]]; then
    SESSION_ARGS=(--session-id "$SESSION_ID")
  else
    UUID="$(python3 - "$SESSION_ID" <<'PY'
import sys, uuid
print(uuid.uuid5(uuid.NAMESPACE_URL, "cbs:" + sys.argv[1]))
PY
)"
    HAS=0
    for f in "$HOME"/.claude/projects/*/"$UUID".jsonl; do [[ -f "$f" ]] && HAS=1; done
    if [[ "$HAS" == "1" ]]; then SESSION_ARGS=(--resume "$UUID"); else SESSION_ARGS=(--session-id "$UUID"); fi
  fi
fi

# 组装命令
if [[ "$ENGINE" == "codebuddy" ]]; then
  CMD=(codebuddy -p "$FULL_PROMPT" --port 0 --autocompact auto
       --dangerously-skip-permissions --output-format text)
else
  CMD=(claude -p "$FULL_PROMPT" --dangerously-skip-permissions --output-format text)
fi
CMD+=("${SESSION_ARGS[@]+"${SESSION_ARGS[@]}"}")

if [[ "$DRY_RUN" == "1" ]]; then
  printf 'ENGINE=%s CWD=%s\nCMD=' "$ENGINE" "$CWD"
  printf '%q ' "${CMD[@]}"
  printf '\n'
  exit 0
fi

mkdir -p "$CWD" || { echo "无法创建目录: $CWD" >&2; exit 2; }
if [[ -z "$LOG_FILE" ]]; then
  RUN_DIR="$HOME/.cbs/runs/$(date +%Y-%m-%d)"
  mkdir -p "$RUN_DIR" && chmod 700 "$RUN_DIR" 2>/dev/null || true
  LOG_FILE="$RUN_DIR/$(date +%H%M%S)-${SESSION_ID:-nosession}.log"
else
  mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
fi
: > "$LOG_FILE" && chmod 600 "$LOG_FILE" 2>/dev/null || true

cd "$CWD" || { echo "无法进入目录: $CWD" >&2; exit 2; }

# 后台执行：写日志、写 .err、结束后原子写 .done（rc/elapsed）
nohup bash -c '
  log="$1"; shift
  start=$(date +%s)
  "$@" >"$log" 2>"$log.err" </dev/null
  rc=$?
  printf "rc=%s elapsed=%ss\n" "$rc" "$(( $(date +%s) - start ))" > "$log.tmp.$$"
  mv -f "$log.tmp.$$" "$log.done"
' _ "$LOG_FILE" "${CMD[@]}" >/dev/null 2>&1 &
PID=$!
disown "$PID" 2>/dev/null || true

echo "ENGINE=$ENGINE PID=$PID LOG=$LOG_FILE"
echo "PROGRESS=$CWD/.task/progress.json"