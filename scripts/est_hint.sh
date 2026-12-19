#!/bin/bash
# est_hint.sh — 按 type 给「预计 ≤X min」的历史建议（p50 / p90）。
#
# 用法:
#   est_hint.sh --type <scan|edit|test|doc|fix> [--n 20]
#
# 数据源: ~/.codebuddy/reviews/estimates.tsv
#   格式: ts<TAB>batch<TAB>type<TAB>est_min<TAB>actual_s
#   样本 = 该 type 下 actual_s 可解析为数字的行；按 actual_s/60 算分钟。
#
# 输出:
#   样本 ≥5: 建议 ≤X min (p50=Y, p90=Z, samples=N)   —— X 取 p90，向上取整
#   样本 <5: 默认基线 ≤B min (samples=N, 样本不足用默认基线)  —— B 见下表
# 默认基线(分钟): scan 5 / doc 5 / fix 6 / edit 8 / test 10
#
# 环境变量（测试/隔离用）:
#   CB_REVIEW_DIR  默认 $HOME/.codebuddy/reviews
set -u

usage() { sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; }

RTYPE=""; N=20
while [[ $# -gt 0 ]]; do
  case "$1" in
    --type) RTYPE="${2:-}"; shift 2 ;;
    --n)    N="${2:-}"; shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) shift ;;
  esac
done
[[ -z "$RTYPE" ]] && { printf '缺 --type\n' >&2; usage >&2; exit 2; }
[[ "$N" =~ ^[0-9]+$ ]] || N=20

case "$RTYPE" in
  scan) BASE=5 ;; doc) BASE=5 ;; fix) BASE=6 ;; edit) BASE=8 ;; test) BASE=10 ;;
  *) printf '未知 type: %s（应 scan|edit|test|doc|fix）\n' "$RTYPE" >&2; exit 2 ;;
esac

CB_HOME="${CB_HOME:-${HOME:-$PWD}/.codebuddy}"
REVIEW_DIR="${CB_REVIEW_DIR:-$CB_HOME/reviews}"
TSV="$REVIEW_DIR/estimates.tsv"

# 样本：type 匹配且 actual_s 为数字；→ 分钟
TMP="$(mktemp -d "${TMPDIR:-/tmp}/esthint.XXXXXX")"; trap 'rm -rf "$TMP"' EXIT
MINS="$TMP/mins"
: > "$MINS"
if [[ -f "$TSV" ]]; then
  awk -F'\t' -v t="$RTYPE" -v n="$N" '
    $3 == t && $5 ~ /^[0-9]+$/ { printf "%.0f\n", $5/60; c++; if (c >= n) exit }
  ' "$TSV" | sort -n > "$MINS"
fi
SAMPLES="$(awk 'END{print NR+0}' "$MINS")"

if [[ "$SAMPLES" -lt 5 ]]; then
  printf '默认基线 ≤%s min (samples=%s, 样本不足用默认基线)\n' "$BASE" "$SAMPLES"
else
  # p50/p90：排序数组按位置取（1-based），p50=ceil(0.5*N)，p90=ceil(0.9*N)
  read -r P50 P90 < <(awk -v n="$SAMPLES" '
    { a[NR]=$1 }
    END {
      i50=int(n*0.5); if (i50<1) i50=1; if(a[i50]=="" && n>0) i50=n
      i90=int(n*0.9+0.999999); if (i90<1) i90=1; if(i90>n) i90=n
      printf "%d %d", a[i50], a[i90]
    }' "$MINS")
  X="$P90"; [[ "$X" -lt 1 ]] && X=1
  printf '建议 ≤%s min (p50=%s, p90=%s, samples=%s)\n' "$X" "$P50" "$P90" "$SAMPLES"
fi
