#!/bin/bash
# daily_review.sh — CBS 日度复盘：按日期聚合当日派发记录，产出 Markdown 报告。
#
# 用法:
#   daily_review.sh                # 默认复盘「昨日」
#   daily_review.sh --date 2026-12-19
#   daily_review.sh --date 2026-12-19 --out /tmp/reviews   # 覆盖输出目录（测试用）
#
# 数据源（只用本机已有，绝不估算/编造）:
#   1. $CB_HOME/runs/<date>/*.log.done   —— 每批 rc=/elapsed=/lines=
#   2. ~/.codebuddy/projects/**/*.jsonl  —— message.usage（input_tokens/output_tokens），按 session + model 聚合
#   取不到记 n/a；usage 两种键名（input_tokens / inputTokens）都认，优先 message.usage 避免双计。
#
# 环境变量（测试/隔离用，生产默认）:
#   CB_HOME                 默认 $HOME/.codebuddy
#   CB_REVIEW_RUNS_DIR      默认 $CB_HOME/runs
#   CB_REVIEW_PROJECTS_DIR  默认 $CB_HOME/projects
#   CB_REVIEW_DIR           默认 $CB_HOME/reviews
#   CB_REVIEW_JQ            默认 jq（设成不存在路径可强制走 grep/sed/awk 降级）
#
# 报告: $CB_REVIEW_DIR/review-<date>.md，固定含「## 本机优化」「## 通用优化」两节，≤120 行，明细只给路径。
set -u

usage() {
  sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'
}

DATE=""
REVIEW_DIR_OVERRIDE=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --date) DATE="${2:-}"; shift 2 ;;
    --out)  REVIEW_DIR_OVERRIDE="${2:-}"; shift 2 ;;
    --help|-h) usage; exit 0 ;;
    *) printf '未知参数: %s\n' "$1" >&2; usage >&2; exit 2 ;;
  esac
done

CB_HOME="${CB_HOME:-${HOME:-$PWD}/.codebuddy}"
RUNS_DIR="${CB_REVIEW_RUNS_DIR:-$CB_HOME/runs}"
PROJECTS_DIR="${CB_REVIEW_PROJECTS_DIR:-$CB_HOME/projects}"
REVIEW_DIR="${REVIEW_DIR_OVERRIDE:-${CB_REVIEW_DIR:-$CB_HOME/reviews}}"
JQ_BIN="${CB_REVIEW_JQ:-jq}"

# ---- 日期工具（macOS BSD date 优先，GNU date 兜底）----
# 注意：BSD date -j -f '%Y-%m-%d' 会用「当前时分秒」补齐，必须显式给 00:00:00，
# 否则同一日期每次调用得到不同时间戳，跨日边界漂移导致聚合口径错乱。
epoch_sec() { date -j -f '%Y-%m-%d %H:%M:%S' "$1 00:00:00" +%s 2>/dev/null || date -d "$1 00:00:00" +%s 2>/dev/null; }
shift_date() {
  local d="$1" n="$2"
  date -j -v"${n}"d -f '%Y-%m-%d' "$d" +%Y-%m-%d 2>/dev/null || date -d "$d $n days" +%Y-%m-%d 2>/dev/null
}
if [[ -z "$DATE" ]]; then DATE="$(shift_date "$(date +%Y-%m-%d)" -1)"; fi
if ! [[ "$DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
  printf '日期格式错误（需 YYYY-MM-DD）: %s\n' "$DATE" >&2; exit 2
fi
EPOCH="$(epoch_sec "$DATE")"
if [[ -z "$EPOCH" ]]; then printf '无法解析日期: %s\n' "$DATE" >&2; exit 2; fi
LO_MS=$((EPOCH * 1000)); HI_MS=$(( (EPOCH + 86400) * 1000 ))

TMP="$(mktemp -d "${TMPDIR:-/tmp}/cbreview.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
ALL="$TMP/usage.tsv"; : > "$ALL"

# ---- 1. 抽取 jsonl usage → TSV(timestamp, session, model, in, out, cache) ----
# 字段名以 ~/.codebuddy/projects/**/*.jsonl 的 message.usage 为准（实数据核对）:
#   input_tokens / output_tokens / cache_read_input_tokens
# 公式: 计费 = 摄入 - 缓存命中（缓存字段缺失按 0 计，即全额计费）。
# jq 路径：结构化解析，字段缺失输出 n/a
extract_jq() {
  local f="$1"
  "$JQ_BIN" -r '
    if type != "object" then empty
    else . as $r
      | ( .message.usage // .usage // {} ) as $u
      | if ($u | length) == 0 then empty
        else [ (.timestamp // "" | tostring),
               (.sessionId // "n/a"),
               (.providerData.requestModelId // .providerData.model // .model // "n/a"),
               (if $u.input_tokens   != null then ($u.input_tokens   | tostring)
                elif $u.inputTokens  != null then ($u.inputTokens    | tostring) else "n/a" end),
               (if $u.output_tokens  != null then ($u.output_tokens  | tostring)
                elif $u.outputTokens != null then ($u.outputTokens   | tostring) else "n/a" end),
               (if $u.cache_read_input_tokens != null then ($u.cache_read_input_tokens | tostring)
                elif $u.cache_read_inputTokens != null then ($u.cache_read_inputTokens | tostring)
                elif $u.cached_tokens != null then ($u.cached_tokens | tostring) else "n/a" end)
             ] | @tsv
        end
    end' "$f" 2>/dev/null
}
# 降级路径：grep/sed/awk 逐字段提取，行为与 jq 路径一致
extract_awk() {
  awk '
    function jstr(s, key,   re,v) {
      re = "\"" key "\":\"[^\"]*\"";
      if (match(s, re)) { v = substr(s, RSTART, RLENGTH); sub(/^[^:]*:/, "", v); gsub(/"/, "", v); return v }
      return ""
    }
    function jnum(s, key,   re,v) {
      re = "\"" key "\":[0-9]+";
      if (match(s, re)) { v = substr(s, RSTART, RLENGTH); sub(/.*:/, "", v); return v }
      return ""
    }
    {
      if ($0 !~ /"usage"[[:space:]]*:/) next
      ts = jnum($0, "timestamp"); if (ts == "") next
      sess = jstr($0, "sessionId");  if (sess == "") sess = "n/a"
      model = jstr($0, "requestModelId"); if (model == "") model = jstr($0, "model")
      if (model == "") model = "n/a"
      tin = jnum($0, "input_tokens"); if (tin == "") tin = jnum($0, "inputTokens"); if (tin == "") tin = "n/a"
      tout = jnum($0, "output_tokens"); if (tout == "") tout = jnum($0, "outputTokens"); if (tout == "") tout = "n/a"
      cache = jnum($0, "cache_read_input_tokens"); if (cache == "") cache = jnum($0, "cached_tokens"); if (cache == "") cache = "n/a"
      print ts "\t" sess "\t" model "\t" tin "\t" tout "\t" cache
    }' "$1" 2>/dev/null
}

JQ_MODE="jq"
if command -v "$JQ_BIN" >/dev/null 2>&1; then
  while IFS= read -r f; do extract_jq "$f" >> "$ALL"; done \
    < <(find "$PROJECTS_DIR" -name '*.jsonl' -type f 2>/dev/null)
else
  JQ_MODE="awk-fallback"
  while IFS= read -r f; do extract_awk "$f" >> "$ALL"; done \
    < <(find "$PROJECTS_DIR" -name '*.jsonl' -type f 2>/dev/null)
fi

# ---- 聚合工具 ----
# usage_totals -> "in cache billable out rows na_in na_out na_cache"
# 计费 = 摄入 - 缓存命中（缓存字段缺失按 0 计，全额计费）；负数钳到 0。
usage_totals() { # lo hi
  awk -F'\t' -v lo="$1" -v hi="$2" '
    $1 ~ /^[0-9]+$/ && $1+0 >= lo && $1+0 < hi {
      rows++
      if ($4 == "n/a") na_in++; else in_ += $4
      if ($5 == "n/a") na_out++; else out_ += $5
      if ($6 == "n/a") na_cache++; else cache += $6
    }
    END { b = in_ - cache; if (b < 0) b = 0;
      printf "%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d", in_, cache, b, out_, rows, na_in+0, na_out+0, na_cache+0 }' "$ALL"
}
usage_group() { # lo hi field(2=session,3=model) -> "key in cache billable out rows" 按计费降序
  awk -F'\t' -v lo="$1" -v hi="$2" -v g="$3" '
    $1 ~ /^[0-9]+$/ && $1+0 >= lo && $1+0 < hi {
      k = $g; if (k == "") k = "n/a"
      inn[k] += ($4 == "n/a" ? 0 : $4); outt[k] += ($5 == "n/a" ? 0 : $5); cache[k] += ($6 == "n/a" ? 0 : $6); cnt[k]++
    }
    END { for (k in inn) { b=inn[k]-cache[k]; if(b<0)b=0; printf "%s\t%d\t%d\t%d\t%d\t%d\n", k, inn[k], cache[k], b, outt[k], cnt[k] } }' "$ALL" \
    | sort -t$'\t' -k4,4nr | head -15
}
# 耗时人话（与 cb_receipt.sh 一致）：≥1h→X小时Y分；≥1min→Y分；<1min→Z秒
fmt_duration() {
  local s="$1" h m sec
  [[ "$s" =~ ^[0-9]+$ ]] || { printf 'n/a'; return; }
  h=$((s / 3600)); m=$(((s % 3600) / 60)); sec=$((s % 60))
  if [[ "$h" -gt 0 ]]; then
    if [[ "$m" -gt 0 ]]; then printf '%s小时%s分' "$h" "$m"; else printf '%s小时' "$h"; fi
  elif [[ "$m" -gt 0 ]]; then printf '%s分' "$m"; else printf '%s秒' "$sec"; fi
}
runs_summary() { # date -> "batches elapsed_total"
  local d="$1" dir="$RUNS_DIR/$1" n=0 total=0 f el
  [[ -d "$dir" ]] || { printf '0\t0'; return; }
  while IFS= read -r f; do
    n=$((n+1))
    el="$(sed -n 's/.*elapsed=\([0-9][0-9]*\).*/\1/p' "$f" 2>/dev/null | head -1)"
    [[ -n "$el" ]] && total=$((total + el))
  done < <(find "$dir" -maxdepth 1 -name '*.log.done' -type f 2>/dev/null)
  printf '%d\t%d' "$n" "$total"
}

mkdir -p "$REVIEW_DIR" 2>/dev/null || { printf '无法创建报告目录: %s\n' "$REVIEW_DIR" >&2; exit 1; }
REPORT="$REVIEW_DIR/review-$DATE.md"

read -r TIN TCACHE TBILL TOUT UROWS NA_IN NA_OUT NA_CACHE < <(usage_totals "$LO_MS" "$HI_MS")
read -r BATCH_N ELAPSED_TOTAL < <(runs_summary "$DATE")
NA_TOTAL=$((NA_IN + NA_OUT + NA_CACHE))

{
  printf '# CBS 日度复盘 %s\n' "$DATE"
  printf '生成: %s | 数据源: runs/%s/*.log.done + projects/**/*.jsonl(usage) | 解析: %s\n\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" "$DATE" "$JQ_MODE"

  printf '## 当日统计\n'
  printf -- '- 批次数: %s\n' "$BATCH_N"
  printf -- '- 总耗时: %s\n' "$(fmt_duration "$ELAPSED_TOTAL")"
  printf -- '- token 三列（摄入 / 缓存命中 / 计费）：%s / %s / %s\n' "$TIN" "$TCACHE" "$TBILL"
  printf -- '  - 公式：计费 = 摄入 - 缓存命中（%s - %s = %s；输出 %s 全额计费、不缓存）\n' "$TIN" "$TCACHE" "$TBILL" "$TOUT"
  printf -- '  - 口径：字段名以 jsonl message.usage 为准（input_tokens / output_tokens / cache_read_input_tokens）；缓存命中不计费，免费模型同此口径\n'
  printf -- '- usage 记录数: %s（字段缺失 in=%s / out=%s / cache=%s）\n' "$UROWS" "$NA_IN" "$NA_OUT" "$NA_CACHE"
  printf -- '- 按 session（摄入 / 缓存 / 计费 / out / 批次）:\n'
  usage_group "$LO_MS" "$HI_MS" 2 | while IFS=$'\t' read -r k i ca b o c; do
    printf -- '  - %s: %s / %s / %s / %s / %s\n' "$k" "$i" "$ca" "$b" "$o" "$c"
  done
  printf -- '- 按 model（摄入 / 缓存 / 计费 / out / 批次）:\n'
  usage_group "$LO_MS" "$HI_MS" 3 | while IFS=$'\t' read -r k i ca b o c; do
    printf -- '  - %s: %s / %s / %s / %s / %s\n' "$k" "$i" "$ca" "$b" "$o" "$c"
  done

  printf -- '- 近 7 日趋势（批次 / 耗时 / 计费token）：\n'
  for i in 6 5 4 3 2 1 0; do
    d="$(shift_date "$DATE" "-$i")"
    [ -z "$d" ] && continue
    de="$(epoch_sec "$d")"; [ -z "$de" ] && continue
    l="$((de * 1000))"; h="$(( (de + 86400) * 1000 ))"
    read -r bn et < <(runs_summary "$d")
    read -r ti tca tb to ur _ _ _ < <(usage_totals "$l" "$h")
    printf -- '  - %s: %s 批 / %s / 计费 %s\n' "$d" "$bn" "$(fmt_duration "$et")" "$tb"
  done

  printf '\n## 异常与反思\n'
  exc_count=0; exc_shown=0
  dir="$RUNS_DIR/$DATE"
  if [[ -d "$dir" ]]; then
    while IFS= read -r f; do
      log="${f%.done}"
      rc="$(sed -n 's/.*rc=\([0-9][0-9]*\).*/\1/p' "$f" 2>/dev/null | head -1)"
      el="$(sed -n 's/.*elapsed=\([0-9][0-9]*\).*/\1/p' "$f" 2>/dev/null | head -1)"
      tags=""
      [[ -n "$rc" && "$rc" != "0" ]] && tags="$tags rc=$rc"
      [[ -n "$el" && "$el" -gt 900 ]] && tags="$tags elapsed=${el}s(>15min)"
      if [[ -f "$log" ]]; then
        grep -q 'SUSPECT=no-output' "$log" 2>/dev/null && tags="$tags SUSPECT"
        grep -q 'LADDER_EXHAUSTED=' "$log" 2>/dev/null && tags="$tags LADDER_EXHAUSTED"
      fi
      [[ -z "$tags" ]] && continue
      exc_count=$((exc_count + 1))
      [[ "$exc_shown" -ge 25 ]] && continue
      exc_shown=$((exc_shown + 1))
      reason="查该批运行日志与回执卡定位"
      [[ "$tags" == *rc=92* ]] && reason="超时(rc=92)，按「超时主动排查」缩批重派"
      [[ "$tags" == *SUSPECT* ]] && reason="零产出疑似假成功，Router 必须复核不得当成功"
      [[ "$tags" == *LADDER_EXHAUSTED* ]] && reason="性价比阶梯全链耗尽，当日所有档限流/不可用"
      [[ "$tags" == *15min* ]] && reason="超 15 分钟批次闸门，应拆批或走长任务策略"
      printf -- '- `%s`%s | 推断: %s\n' "$(basename "$f")" "$tags" "$reason"
    done < <(find "$dir" -maxdepth 1 -name '*.log.done' -type f 2>/dev/null)
  fi
  if [[ "$exc_count" -gt "$exc_shown" ]]; then
    printf -- '- 其余 %s 条异常明细见 %s/*.log.done（不回贴）\n' "$((exc_count - exc_shown))" "$dir"
  fi
  if [[ "$exc_count" -eq 0 ]]; then printf -- '- 无异常批次\n'; fi
  if [[ "$NA_TOTAL" -gt 0 ]]; then
    printf -- '- usage 字段缺失 %s 处已记 n/a，未估算补数\n' "$NA_TOTAL"
  fi
  if [[ "$BATCH_N" -gt 0 && "$UROWS" -eq 0 ]]; then
    printf -- '- 当日有 %s 批派发但 jsonl 无 usage 记录：session 可能未落盘或非本账号调用，按 n/a 处理\n' "$BATCH_N"
  fi

  printf '\n## 本机优化\n'
  printf -- '- （复盘时填写；判据：只与本机路径/账号/登录态/node 版本/目录布局相关，换机即失效）\n'
  printf '\n## 通用优化\n'
  printf -- '- （复盘时填写；判据：纪律条款/脚本逻辑/模板/测试/文档口径，任何机器都适用）\n'
} > "$REPORT"

printf 'REVIEW=%s\n' "$REPORT"
printf 'LINES=%s\n' "$(wc -l < "$REPORT" | tr -d ' ')"
printf 'IN=%s CACHE=%s BILLABLE=%s OUT=%s BATCHES=%s\n' "$TIN" "$TCACHE" "$TBILL" "$TOUT" "$BATCH_N"
