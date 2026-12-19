#!/bin/bash
# cb_receipt.sh — 由脚本产出「回执卡」单行，禁止人工心算耗时/token。
#
# 用法:
#   cb_receipt.sh <runlog> --batch <批名> --result <通过|失败|阻塞> --artifact <路径或commit> --note <一句话> [--precise]
#   cb_receipt.sh --secs 21366 [--precise]            # 只测耗时格式化
#
# 回执单行格式（不取 session，不上屏）:
#   回执｜<批名>｜结果: 通过|失败|阻塞｜耗时: <人话>｜计费token: in=X out=Y｜产物: <路径或commit>｜<一句话>
#   —— 结果只用中文「通过|失败|阻塞」；耗时/token 脚本算，取不到写 n/a，不编造。
#
# 耗时人话（--precise 输出 Xh Ym Zs）:
#   ≥1 小时 → X小时Y分（省略秒；整除小时 Y=0 时只写 X小时）
#   ≥1 分钟 → Y分（省略秒）
#   <1 分钟 → Z秒
#
# token 计费口径（免费模型同样适用，命中缓存不计费）:
#   字段名以 ~/.codebuddy/projects/**/*.jsonl 的 message.usage 为准（已核对实数据）:
#     input_tokens / output_tokens / cache_read_input_tokens
#   公式: 计费_in = 摄入_in - 缓存命中；计费_out = out（输出不缓存，全额计）。
#   回执 `in=X out=Y` 的 X/Y 即计费值；报告另给「摄入/缓存命中/计费」三列。
#
# 环境变量（测试/隔离用）:
#   CB_HOME                默认 $HOME/.codebuddy
#   CB_RECEIPT_PROJECTS    默认 $CB_HOME/projects
#   CB_RECEIPT_JQ          默认 jq（设不存在路径强制降级）
set -u

# ---- 耗时格式化（纯函数，可 source 单测）----
# fmt_duration <秒数> [--precise]
fmt_duration() {
  local s="$1" precise="${2:-}" h m sec
  [[ "$s" =~ ^[0-9]+$ ]] || { printf 'n/a'; return; }
  h=$((s / 3600)); m=$(((s % 3600) / 60)); sec=$((s % 60))
  if [[ "$precise" == "--precise" ]]; then
    printf '%sh %sm %ss' "$h" "$m" "$sec"
  elif [[ "$h" -gt 0 ]]; then
    if [[ "$m" -gt 0 ]]; then printf '%s小时%s分' "$h" "$m"; else printf '%s小时' "$h"; fi
  elif [[ "$m" -gt 0 ]]; then
    printf '%s分' "$m"
  else
    printf '%s秒' "$sec"
  fi
}

# ---- 参数解析 ----
if [[ "${1:-}" == "--secs" ]]; then
  fmt_duration "${2:-}" "${3:-}"; printf '\n'; exit 0
fi

RUNLOG="${1:-}"; shift || true
BATCH=""; RESULT=""; ARTIFACT=""; NOTE=""; PRECISE=""; EST=""; RTYPE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --batch)    BATCH="${2:-}"; shift 2 ;;
    --result)   RESULT="${2:-}"; shift 2 ;;
    --artifact) ARTIFACT="${2:-}"; shift 2 ;;
    --note)     NOTE="${2:-}"; shift 2 ;;
    --est)      EST="${2:-}"; shift 2 ;;
    --type)     RTYPE="${2:-}"; shift 2 ;;
    --precise)  PRECISE="--precise"; shift ;;
    *) shift ;;
  esac
done
[[ -z "$RUNLOG" || ! -f "$RUNLOG" ]] && { printf 'runlog 不存在: %s\n' "$RUNLOG" >&2; exit 2; }
case "$RESULT" in
  通过) ;;
  失败|fail|FAIL) RESULT="失败" ;;
  阻塞|blocked|BLOCKED) RESULT="阻塞" ;;
  *) RESULT="通过" ;;
esac

# ---- 从 runlog 取耗时（.done 旁文件）----
DONE="${RUNLOG}.done"
ELAPSED=""
if [[ -f "$DONE" ]]; then
  ELAPSED="$(sed -n 's/.*elapsed=\([0-9][0-9]*\).*/\1/p' "$DONE" 2>/dev/null | head -1)"
fi
[[ -z "$ELAPSED" ]] && ELAPSED="n/a"
DUR="$(fmt_duration "$ELAPSED" "$PRECISE")"

# ---- 从 runlog basename 解析 session：<HHMMSS>-<session>-<pid> ----
BASENAME="$(basename "$RUNLOG")"; BASENAME="${BASENAME%.log}"
SESSION="$(printf '%s' "$BASENAME" | sed -E 's/^[0-9]{6}-//; s/-[0-9]+$//')"
[[ "$SESSION" == "nosession" || -z "$SESSION" ]] && SESSION=""

# ---- 从 jsonl usage 按 session 聚合计费 token（in=摄入-缓存, out=输出）----
CB_HOME="${CB_HOME:-${HOME:-$PWD}/.codebuddy}"
PROJECTS_DIR="${CB_RECEIPT_PROJECTS:-$CB_HOME/projects}"
JQ_BIN="${CB_RECEIPT_JQ:-jq}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/cbreceipt.XXXXXX")"; trap 'rm -rf "$TMP"' EXIT
U="$TMP/u.tsv"; : > "$U"

# 时间窗：runlog 文件名 <HHMMSS>-<session>-<pid>，目录名为 YYYY-MM-DD。
# 起点=当天 HHMMSS，终点=起点+elapsed（再放宽 60s 容忍落盘抖动）。取不到则不过滤（记全 session）。
LO_MS=""; HI_MS=""
RUN_DATE="$(basename "$(dirname "$RUNLOG")")"
HHMMSS="$(printf '%s' "$BASENAME" | grep -oE '^[0-9]{6}' || true)"
if [[ "$RUN_DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ && -n "$HHMMSS" && "$ELAPSED" =~ ^[0-9]+$ ]]; then
  H="${HHMMSS:0:2}"; M="${HHMMSS:2:2}"; S="${HHMMSS:4:2}"
  EPOCH="$(date -j -f '%Y-%m-%d %H:%M:%S' "$RUN_DATE $H:$M:$S" +%s 2>/dev/null || date -d "$RUN_DATE $H:$M:$S" +%s 2>/dev/null)"
  if [[ -n "$EPOCH" ]]; then
    LO_MS=$((EPOCH * 1000)); HI_MS=$(( (EPOCH + ELAPSED + 60) * 1000 ))
  fi
fi

if command -v "$JQ_BIN" >/dev/null 2>&1; then
  for f in "$PROJECTS_DIR"/*.jsonl "$PROJECTS_DIR"/*/*.jsonl; do
    [[ -f "$f" ]] || continue
    "$JQ_BIN" -r --arg sess "$SESSION" --argjson lo "${LO_MS:--1}" --argjson hi "${HI_MS:--1}" '
      if type != "object" then empty
      else . as $r
        | ( .message.usage // .usage // {} ) as $u
        | if ($u | length) == 0 then empty
          elif ($sess != "" and (.sessionId // "") != $sess) then empty
          elif ($lo >= 0 and ((.timestamp // 0) < $lo or (.timestamp // 0) >= $hi)) then empty
          else [ ($u.input_tokens // $u.inputTokens // "n/a" | tostring),
                 ($u.output_tokens // $u.outputTokens // "n/a" | tostring),
                 (if $u.cache_read_input_tokens != null then ($u.cache_read_input_tokens|tostring)
                  elif $u.cached_tokens != null then ($u.cached_tokens|tostring) else "n/a" end)
               ] | @tsv
          end
      end' "$f" 2>/dev/null >> "$U"
  done
else
  # jq 缺失降级：awk 逐字段提取（按 session + 时间窗过滤）
  for f in "$PROJECTS_DIR"/*.jsonl "$PROJECTS_DIR"/*/*.jsonl; do
    [[ -f "$f" ]] || continue
    awk -v sess="$SESSION" -v lo="${LO_MS:--1}" -v hi="${HI_MS:--1}" '
      function jstr(s,k,   re,v){ re="\"" k "\":\"[^\"]*\""; if(match(s,re)){v=substr(s,RSTART,RLENGTH);sub(/^[^:]*:/,"",v);gsub(/"/,"",v);return v} return "" }
      function jnum(s,k,   re,v){ re="\"" k "\":[0-9]+"; if(match(s,re)){v=substr(s,RSTART,RLENGTH);sub(/.*:/,"",v);return v} return "" }
      {
        if ($0 !~ /"usage"[[:space:]]*:/) next
        if (sess != "" && jstr($0,"sessionId") != sess) next
        ts=jnum($0,"timestamp")
        if (lo+0 >= 0 && (ts+0 < lo+0 || ts+0 >= hi+0)) next
        tin=jnum($0,"input_tokens"); if(tin=="")tin=jnum($0,"inputTokens"); if(tin=="")tin="n/a"
        tout=jnum($0,"output_tokens"); if(tout=="")tout=jnum($0,"outputTokens"); if(tout=="")tout="n/a"
        cache=jnum($0,"cache_read_input_tokens"); if(cache=="")cache=jnum($0,"cached_tokens"); if(cache=="")cache="n/a"
        print tin "\t" tout "\t" cache
      }' "$f" 2>/dev/null >> "$U"
  done
fi

# 计费_in = Σinput - Σcache（缓存字段缺失的行按 0 缓存计，即该行全额输入计费）
read -r BILL_IN BILL_OUT < <(awk -F'\t' '
  $1!="n/a" { tin+=$1; rows++ }
  $2!="n/a" { tout+=$2 }
  $3!="n/a" { cache+=$3 }
  END { if(rows==0){printf "n/a\tn/a"} else {printf "%d\t%d", (tin-cache>0?tin-cache:0), tout+0} }' "$U")
[[ -z "$BILL_IN" ]] && BILL_IN="n/a"
[[ -z "$BILL_OUT" ]] && BILL_OUT="n/a"

# ---- 输出单行回执 ----
[[ -z "$BATCH" ]] && BATCH="$BASENAME"
[[ -z "$ARTIFACT" ]] && ARTIFACT="n/a"
[[ -z "$NOTE" ]] && NOTE="n/a"
printf '回执｜%s｜结果: %s｜耗时: %s｜计费token: in=%s out=%s｜产物: %s｜%s\n' \
  "$BATCH" "$RESULT" "$DUR" "$BILL_IN" "$BILL_OUT" "$ARTIFACT" "$NOTE"

# ---- 预估准确率样本：追加 ts<TAB>batch<TAB>type<TAB>est_min<TAB>actual_s ----
# 仅在 --est 提供时追加；只追加不去重不改写；取不到 actual 写 n/a，不编造。
if [[ -n "$EST" ]]; then
  ESTDIR="${CB_REVIEW_DIR:-$CB_HOME/reviews}"
  mkdir -p "$ESTDIR" 2>/dev/null || ESTDIR="$TMP"
  TS_VAL="$(date +%Y-%m-%dT%H:%M:%S 2>/dev/null)"
  [[ -z "$RTYPE" ]] && RTYPE="scan"
  [[ -z "$BATCH" ]] && BATCH="$BASENAME"
  printf '%s\t%s\t%s\t%s\t%s\n' "$TS_VAL" "$BATCH" "$RTYPE" "$EST" "$ELAPSED" >> "$ESTDIR/estimates.tsv" 2>/dev/null
fi
