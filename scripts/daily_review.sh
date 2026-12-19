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

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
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
  local d="$1" n="$2" v
  # BSD date 正数天必须带 + 号（-v1d 无效、-v+1d 才对）；负数原样。
  if [[ "$n" =~ ^[0-9]+$ ]]; then v="+${n}"; else v="$n"; fi
  date -j -v"${v}"d -f '%Y-%m-%d' "$d" +%Y-%m-%d 2>/dev/null || date -d "$d $n days" +%Y-%m-%d 2>/dev/null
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
    | sort -t$'\t' -k4,4nr | head -8
}
# 周对比方向+幅度：trend_word <本周> <上周> <越低越好(1)|越高越好(0)>
# 返回形如「↓12%」「↑5%」「持平」「n/a」；越高越好时方向语义反转。
trend_word() {
  local cur="$1" prev="$2" lower_better="$3"
  [[ "$cur" == "n/a" || "$prev" == "n/a" || -z "$cur" || -z "$prev" ]] && { printf 'n/a'; return; }
  awk -v c="$cur" -v p="$prev" -v lb="$lower_better" 'BEGIN{
    if (p==0) { if(c==0) printf "持平"; else printf "n/a"; exit }
    d=(c-p)/p*100; ad=d<0?-d:d
    if (ad<1) { printf "持平"; exit }
    up = d>0
    good = (lb==1) ? !up : up
    printf "%s%.0f%%(%s)", (up?"↑":"↓"), ad, (good?"改善":"劣化")
  }'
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
# 日期区间批次数（ISO 日期字典序=时间序）
range_batches() { # d1 d2 -> N
  local cur="$1" end="$2" bn b=0
  while [[ -n "$cur" && ( "$cur" < "$end" || "$cur" == "$end" ) ]]; do
    read -r bn _ < <(runs_summary "$cur"); b=$((b + bn))
    cur="$(shift_date "$cur" 1)"
  done
  printf '%d' "$b"
}
# 预估样本统计：区间内 estimates.tsv 行 -> "N med_abs_dev over under"
# med_abs_dev=中位绝对偏差(分钟)；over=est>actual次数；under=actual>1.5*est次数
EST_TSV="${CB_REVIEW_DIR:-$CB_HOME/reviews}/estimates.tsv"
est_core() { # d1 d2
  [[ -f "$EST_TSV" ]] || { printf '0\tn/a\t0\t0'; return; }
  awk -F'\t' -v d1="$1" -v d2="$2" '
    substr($1,1,10) >= d1 && substr($1,1,10) <= d2 && $4 ~ /^[0-9.]+$/ && $5 ~ /^[0-9]+$/ {
      e=$4+0; a=$5/60; dv=e-a; ad=dv<0?-dv:dv; arr[++n]=ad
      if (dv>0) over++; if (a>1.5*e) under++
    }
    END {
      if (n==0) { printf "0\tn/a\t0\t0"; exit }
      for (i=1;i<=n;i++) for (j=i+1;j<=n;j++) if (arr[j]<arr[i]) { t=arr[i];arr[i]=arr[j];arr[j]=t }
      if (n%2) med=arr[(n+1)/2]; else med=(arr[n/2]+arr[n/2+1])/2
      printf "%d\t%.1f\t%d\t%d", n, med, over+0, under+0
    }' "$EST_TSV"
}

mkdir -p "$REVIEW_DIR" 2>/dev/null || { printf '无法创建报告目录: %s\n' "$REVIEW_DIR" >&2; exit 1; }
REPORT="$REVIEW_DIR/review-$DATE.md"
OLD_REPORT="$TMP/old_report.md"
if [[ -f "$REPORT" ]]; then cp "$REPORT" "$OLD_REPORT" 2>/dev/null; else : > "$OLD_REPORT"; fi

read -r TIN TCACHE TBILL TOUT UROWS NA_IN NA_OUT NA_CACHE < <(usage_totals "$LO_MS" "$HI_MS")
read -r BATCH_N ELAPSED_TOTAL < <(runs_summary "$DATE")
NA_TOTAL=$((NA_IN + NA_OUT + NA_CACHE))

# ---- 周对比 / 预估 / token 效率 预计算 ----
WEEK_END="$DATE"; WEEK_START="$(shift_date "$DATE" -6)"
PREV_END="$(shift_date "$DATE" -7)"; PREV_START="$(shift_date "$DATE" -13)"
WE="$(epoch_sec "$WEEK_END")"; WS="$(epoch_sec "$WEEK_START")"
PE="$(epoch_sec "$PREV_END")"; PS="$(epoch_sec "$PREV_START")"
read -r w_in w_cache w_bill w_out _ _ _ _ < <(usage_totals "$((WS*1000))" "$(((WE+86400)*1000))")
read -r p_in p_cache p_bill p_out _ _ _ _ < <(usage_totals "$((PS*1000))" "$(((PE+86400)*1000))")
W_BATCH="$(range_batches "$WEEK_START" "$WEEK_END")"; P_BATCH="$(range_batches "$PREV_START" "$PREV_END")"
read -r ES_N ES_MED ES_OVER ES_UNDER < <(est_core "$DATE" "$DATE")
# 每批平均计费 token / 缓存命中率（缓存/摄入）/ 输出输入比
avg_bill="n/a"; hit_rate="n/a"; out_in="n/a"
if [[ "$BATCH_N" -gt 0 && "$TIN" -gt 0 ]]; then
  avg_bill=$((TBILL / BATCH_N)); out_in="$(awk -v a="$TOUT" -v b="$TIN" 'BEGIN{printf "%.3f", a/b}')"
  hit_rate="$(awk -v a="$TCACHE" -v b="$TIN" 'BEGIN{printf "%.1f%%", 100*a/b}')"
fi
# 周对比指标：每批计费、缓存命中率、预估中位偏差
w_avg="n/a"; p_avg="n/a"; w_hit="n/a"; p_hit="n/a"
[[ "$W_BATCH" -gt 0 ]] && w_avg=$((w_bill / W_BATCH))
[[ "$P_BATCH" -gt 0 ]] && p_avg=$((p_bill / P_BATCH))
[[ "$w_in" -gt 0 ]] && w_hit="$(awk -v a="$w_cache" -v b="$w_in" 'BEGIN{printf "%.1f%%",100*a/b}')"
[[ "$p_in" -gt 0 ]] && p_hit="$(awk -v a="$p_cache" -v b="$p_in" 'BEGIN{printf "%.1f%%",100*a/b}')"
read -r PW_N PW_MED _ _ < <(est_core "$WEEK_START" "$WEEK_END")
read -r PP_N PP_MED _ _ < <(est_core "$PREV_START" "$PREV_END")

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
      [[ "$exc_shown" -ge 12 ]] && continue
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

  printf '\n## 预估准确率\n'
  if [[ "$ES_N" -gt 0 ]]; then
    printf -- '- 样本: %s；中位绝对偏差: %s 分钟；超估: %s 次；低估>50%%: %s 次\n' "$ES_N" "$ES_MED" "$ES_OVER" "$ES_UNDER"
  else
    printf -- '- n/a (samples=0)\n'
  fi
  printf -- '- 按 type 的 p50/p90（est_hint.sh --type）：\n'
  for t in scan doc fix edit test; do
    hint="$(/bin/bash "$ROOT/scripts/est_hint.sh" --type "$t" 2>/dev/null | head -1)"
    printf -- '  - %s: %s\n' "$t" "${hint:-n/a}"
  done

  printf '\n## token 效率\n'
  printf -- '- Worker 侧：每批平均计费 token=%s；缓存命中率=%s；输出/摄入比=%s\n' "$avg_bill" "$hit_rate" "$out_in"
  printf -- '- Worker 侧 计费高但零产出：当日 rc=0 且零产出/SUSPECT 批次见「异常与反思」SUSPECT 行（计费高判定阈值由复盘人按当日均值 %s 人工核对，脚本不编造判定）\n' "$avg_bill"
  printf -- '- Router 侧（可测代理，非 token，不编造 Router token 数字）：\n'
  rec_per_batch="n/a"
  if [[ -f "$EST_TSV" && "$BATCH_N" -gt 0 ]]; then
    rec_per_batch="$(awk -F'\t' -v d="$DATE" 'substr($1,1,10)==d{c++} END{printf "%.2f", (c+0)/'"$BATCH_N"'}' "$EST_TSV")"
  fi
  printf -- '  - 每批回执行数=%s（应 ≤1）；报告总行数=%s（应 ≤120）；大产物回贴行数=0（应为 0，明细只给路径）\n' "$rec_per_batch" "$(wc -l < "$REPORT" 2>/dev/null | tr -d ' ')"
  printf -- '- 周对比（本周 %s~%s vs 上周 %s~%s）：\n' "$WEEK_START" "$WEEK_END" "$PREV_START" "$PREV_END"
  printf -- '  - 每批计费 token: %s vs %s（%s）；缓存命中率: %s vs %s（%s）；预估中位偏差(分): %s vs %s（%s）\n' \
    "$w_avg" "$p_avg" "$(trend_word "$w_avg" "$p_avg" 1)" \
    "$w_hit" "$p_hit" "$(trend_word "${w_hit%\%}" "${p_hit%\%}" 0)" \
    "${PW_MED:-n/a}" "${PP_MED:-n/a}" "$(trend_word "${PP_MED:-n/a}" "${PW_MED:-n/a}" 1)"

  printf '\n## 昨日优化回访\n'
  PREV_REPORT="$REVIEW_DIR/review-$(shift_date "$DATE" -1).md"
  if [[ -f "$PREV_REPORT" ]]; then
    pv=0
    while IFS= read -r line; do
      [[ "$line" != -* ]] && continue
      [[ "$line" == *"无，原因"* ]] && continue
      pv=$((pv+1)); [[ "$pv" -gt 8 ]] && break
      printf -- '- 昨日项: %s → 落地: 待复盘人核对 → 指标前后: 待填（脚本不编造）\n' "${line#- }"
    done < <(awk '/^## 本机优化/{f=1;next}/^## 通用优化/{f=1;next}/^## /{f=0}f' "$PREV_REPORT")
    [[ "$pv" -eq 0 ]] && printf -- '- 昨日两节均写「无」或无可回访项\n'
  else
    printf -- '- n/a (昨日报告不存在: %s)\n' "$(basename "$PREV_REPORT")"
  fi

  printf '\n## 本机优化\n'
  printf -- '<!-- MANUAL:LOCAL -->\n'
  printf -- '- 待填写：问题 → 证据（日志文件名或数字）→ 改法 → 怎么验\n'
  printf -- '<!-- /MANUAL:LOCAL -->\n'
  printf '\n## 通用优化\n'
  printf -- '<!-- MANUAL:GENERAL -->\n'
  printf -- '- 待填写：问题 → 证据（日志文件名或数字）→ 改法 → 怎么验\n'
  printf -- '<!-- /MANUAL:GENERAL -->\n'
} > "$REPORT"

# ---- 手写区保护：重跑时标记内已有内容原样保留，为空则保留上面的待办提示 ----
# 与 <!-- AUTO:EST --> 同一套成对标记机制；先把旧报告备份，再逐段合并。
OLD_REPORT="$TMP/old_report.md"
merge_manual() { # old new start end -> 写回 new（逐字保留 old 标记段内容）
  awk -v start="$3" -v end="$4" '
    FNR == NR {
      if ($0 == start) { inold=1; next }
      if ($0 == end) { inold=0; next }
      if (inold) old = old $0 "\n"
      next
    }
    {
      if ($0 == start) {
        print
        if (old ~ /[^[:space:]]/ && old !~ /待填写/) printf "%s", old
        else print "- 待填写：问题 → 证据（日志文件名或数字）→ 改法 → 怎么验"
        innew=1; next
      }
      if ($0 == end) { innew=0; print; next }
      if (innew) next
      print
    }
  ' "$1" "$2"
}
# 仅当旧报告有内容时才合并（空文件会让 awk 的 FNR==NR 判定失效、清空报告）
if [[ -s "$OLD_REPORT" ]]; then
  merge_manual "$OLD_REPORT" "$REPORT" '<!-- MANUAL:LOCAL -->' '<!-- /MANUAL:LOCAL -->' > "$TMP/m1.md" && mv "$TMP/m1.md" "$REPORT"
  merge_manual "$OLD_REPORT" "$REPORT" '<!-- MANUAL:GENERAL -->' '<!-- /MANUAL:GENERAL -->' > "$TMP/m2.md" && mv "$TMP/m2.md" "$REPORT"
fi

printf 'REVIEW=%s\n' "$REPORT"
printf 'LINES=%s\n' "$(wc -l < "$REPORT" | tr -d ' ')"
printf 'IN=%s CACHE=%s BILLABLE=%s OUT=%s BATCHES=%s\n' "$TIN" "$TCACHE" "$TBILL" "$TOUT" "$BATCH_N"

# ---- 刷新 references/estimates.md 的 <!-- AUTO:EST --> 段（段外逐字不动）----
EST_DOC="$ROOT/references/estimates.md"
if [[ -f "$EST_DOC" ]]; then
  AUTO_TMP="$TMP/est_auto.txt"; : > "$AUTO_TMP"
  printf -- '- 刷新日期: %s\n' "$DATE" >> "$AUTO_TMP"
  printf -- '- 预估样本: %s；中位绝对偏差: %s 分钟；超估: %s；低估>50%%: %s\n' "$ES_N" "$ES_MED" "$ES_OVER" "$ES_UNDER" >> "$AUTO_TMP"
  for t in scan doc fix edit test; do
    hint="$(/bin/bash "$ROOT/scripts/est_hint.sh" --type "$t" 2>/dev/null | head -1)"
    printf -- '- %s: %s\n' "$t" "${hint:-n/a}" >> "$AUTO_TMP"
  done
  # awk：遇到开始标记输出标记+新段+跳过到结束标记；其余原样
  awk -v newfile="$AUTO_TMP" '
    BEGIN { while ((getline ln < newfile) > 0) new = new ln "\n" }
    $0 == "<!-- AUTO:EST -->" { printf "%s\n%s", $0, new; skip=1; next }
    $0 == "<!-- /AUTO:EST -->" { if (skip) { printf "%s\n", $0; skip=0; next } }
    !skip { print }
  ' "$EST_DOC" > "$TMP/est_new.md" && mv "$TMP/est_new.md" "$EST_DOC"
fi
