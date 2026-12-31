#!/usr/bin/env bash
# 派发账本：追加一行 TSV 到 <项目根>/.harness-supervisor/ledger.tsv
# 8 列：时间, task-id, 阶段(start/end), 模型, 倍率, session, 结果, 一句话
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
用法:
  ledger.sh start --task <task-id> --model <id> --rate <倍率> --session <sid>
  ledger.sh end   --task <task-id> --result <success|failed|timeout> --note "<一句话>"
EOF
  exit 2
}

[ "$#" -ge 1 ] || usage
PHASE="$1"
shift

TASK="" MODEL="" RATE="" SESSION="" RESULT="" NOTE=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --task|--model|--rate|--session|--result|--note)
      key="$1"
      [ "$#" -ge 2 ] || usage
      val="$2"
      shift 2
      case "$key" in
        --task) TASK="$val" ;;
        --model) MODEL="$val" ;;
        --rate) RATE="$val" ;;
        --session) SESSION="$val" ;;
        --result) RESULT="$val" ;;
        --note) NOTE="$val" ;;
      esac
      ;;
    *) usage ;;
  esac
done

# tab / CR / LF 一律换成空格，避免破坏 TSV 列
clean() {
  printf '%s' "$1" | LC_ALL=C tr '\t\r\n' '   '
}

[ -n "$TASK" ] || usage

if [ "$PHASE" = "start" ]; then
  [ -n "$MODEL" ] && [ -n "$RATE" ] && [ -n "$SESSION" ] || usage
elif [ "$PHASE" = "end" ]; then
  case "$RESULT" in success|failed|timeout) ;; *) usage ;; esac
else
  usage
fi

DIR="$PWD/.harness-supervisor"
mkdir -p "$DIR"
LEDGER="$DIR/ledger.tsv"

NOW="$(date '+%Y-%m-%dT%H:%M:%S')"
printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
  "$NOW" \
  "$(clean "$TASK")" \
  "$PHASE" \
  "$(clean "$MODEL")" \
  "$(clean "$RATE")" \
  "$(clean "$SESSION")" \
  "$(clean "$RESULT")" \
  "$(clean "$NOTE")" >> "$LEDGER"
