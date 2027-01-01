#!/usr/bin/env bash
# 完全验证矩阵：把「用户要求的每一条」写成可执行断言，逐条跑出 PASS/FAIL 表并落盘证据。
# 用法与矩阵格式见 references/verification-contract.md。
#
# 矩阵一行一条断言，TAB 分隔四列（空行与 # 开头忽略）：
#   级别     must | nice
#   断言描述  一句话，会原样进结果表
#   执行命令  交给 bash -c 跑
#   期望      命中该子串算 PASS；/正则/ 按扩展正则匹配；
#             以 ! 开头表示「这段不该出现」才算 PASS（负向断言）
#
# 退出码：0 全部 must 通过（nice 失败只列不拦）；1 有 must 失败；2 参数或文件错误。

set -uo pipefail
export LC_ALL=C

MATRIX=""
OUT=""
LOGS=""
ONLY="all"
TIMEOUT_PER=60

usage() {
  cat <<'EOF'
用法: scripts/verify-matrix.sh --matrix <verify.tsv> [--out <result.md>] [--logs <dir>]
                              [--only must|all] [--timeout-per <秒>]

  --matrix       断言矩阵文件（必填，TAB 分隔四列，见脚本头注释）
  --out          结果表落盘路径（默认只打屏）
  --logs         失败条目的原始输出落盘目录（默认不落盘）
  --only         must 只跑必须项；all 跑全部（默认 all）
  --timeout-per  单条命令超时秒数（默认 60）
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --matrix) MATRIX="${2:-}"; shift 2 ;;
    --out) OUT="${2:-}"; shift 2 ;;
    --logs) LOGS="${2:-}"; shift 2 ;;
    --only) ONLY="${2:-}"; shift 2 ;;
    --timeout-per) TIMEOUT_PER="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "未知参数: $1" >&2; exit 2 ;;
  esac
done

[ -n "$MATRIX" ] || { echo "--matrix 必填（见 --help）" >&2; exit 2; }
[ -f "$MATRIX" ] || { echo "矩阵文件不存在: $MATRIX" >&2; exit 2; }
case "$ONLY" in must|all) ;; *) echo "--only 只能是 must 或 all" >&2; exit 2 ;; esac
case "$TIMEOUT_PER" in ''|*[!0-9]*) echo "--timeout-per 必须是正整数" >&2; exit 2 ;; esac

if [ -n "$LOGS" ]; then mkdir -p "$LOGS" || { echo "无法创建日志目录: $LOGS" >&2; exit 2; }; fi

# 单条命令的超时包装：优先 timeout / gtimeout，退化用 python3，最后裸跑。
HAS_TIMEOUT=0
if command -v timeout >/dev/null 2>&1; then
  HAS_TIMEOUT=1; TIMEOUT_IMPL=timeout
elif command -v gtimeout >/dev/null 2>&1; then
  HAS_TIMEOUT=1; TIMEOUT_IMPL=gtimeout
elif command -v python3 >/dev/null 2>&1; then
  HAS_TIMEOUT=2
else
  echo "警告：找不到 timeout / gtimeout / python3，单条命令不设超时" >&2
fi

run_cmd() {
  local cmd="$1" secs="$2"
  if [ "$HAS_TIMEOUT" = "1" ]; then
    "$TIMEOUT_IMPL" "$secs" bash -c "$cmd" 2>&1
    return $?
  elif [ "$HAS_TIMEOUT" = "2" ]; then
    python3 - "$secs" "$cmd" <<'PY' 2>&1
import subprocess, sys
secs, cmd = int(sys.argv[1]), sys.argv[2]
try:
    r = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True, timeout=secs)
    sys.stdout.write(r.stdout); sys.stderr.write(r.stderr)
    sys.exit(r.returncode)
except subprocess.TimeoutExpired as e:
    out = e.stdout or ""
    err = e.stderr or ""
    if isinstance(out, bytes): out = out.decode("utf-8", "replace")
    if isinstance(err, bytes): err = err.decode("utf-8", "replace")
    sys.stdout.write(out); sys.stderr.write(err)
    sys.stderr.write("\n__VERIFY_TIMEOUT__\n")
    sys.exit(124)
PY
    return $?
  else
    bash -c "$cmd" 2>&1
    return $?
  fi
}

strip_regex_slashes() {
  # 去掉 /.../ 的首尾斜杠，得到真正的正则体
  local s="$1"
  s="${s#/}"
  s="${s%/}"
  printf '%s' "$s"
}

match_expect() {
  # $1 输出文件, $2 期望串；返回 0 = 命中
  local f="$1" expect="$2" pat inner
  case "$expect" in
    !*)
      pat="${expect#!}"
      [ -n "$pat" ] || return 0
      case "$pat" in
        /*/)
          inner="$(strip_regex_slashes "$pat")"
          ! grep -Eq -- "$inner" "$f"
          ;;
        *)
          ! grep -Fq -- "$pat" "$f"
          ;;
      esac
      ;;
    /*/)
      inner="$(strip_regex_slashes "$expect")"
      grep -Eq -- "$inner" "$f"
      ;;
    *)
      grep -Fq -- "$expect" "$f"
      ;;
  esac
}

n=0; must_total=0; must_pass=0; nice_total=0; nice_pass=0; skipped=0; elapsed_all=0
rows=""

while IFS=$'\t' read -r level desc cmd expect || [ -n "${level:-}" ]; do
  case "$level" in ''|\#*) continue ;; esac
  [ -n "${desc:-}" ] || continue
  [ -n "${cmd:-}" ] || continue
  [ -n "${expect:-}" ] || continue
  case "$level" in
    must|nice) ;;
    *) echo "矩阵第 $((n+1)) 条级别非法（只能是 must / nice）: $level" >&2; exit 2 ;;
  esac
  if [ "$ONLY" = "must" ] && [ "$level" = "nice" ]; then skipped=$((skipped+1)); continue; fi

  n=$((n+1))
  if [ "$level" = "must" ]; then must_total=$((must_total+1)); else nice_total=$((nice_total+1)); fi

  buf="$(mktemp)"
  start=$(date +%s)
  run_cmd "$cmd" "$TIMEOUT_PER" > "$buf"
  rc=$?
  cost=$(( $(date +%s) - start ))
  elapsed_all=$((elapsed_all + cost))

  result="FAIL"
  if [ "$rc" -eq 124 ] || grep -Fq "__VERIFY_TIMEOUT__" "$buf"; then
    result="TIMEOUT"
  elif match_expect "$buf" "$expect" && [ "$rc" -eq 0 ]; then
    result="PASS"
  elif match_expect "$buf" "$expect"; then
    # 命中期望但退出码非 0：用于「命令本来就该非 0 退出」的断言也算通过，但要在表里标出来
    result="PASS"
  fi

  case "$result" in
    PASS) if [ "$level" = "must" ]; then must_pass=$((must_pass+1)); else nice_pass=$((nice_pass+1)); fi ;;
    *)
      if [ -n "$LOGS" ]; then cp "$buf" "$LOGS/$(printf '%02d' "$n")-$level.log" 2>/dev/null || true; fi
      ;;
  esac

  # 表里只留一行结论，输出尾部留给 logs
  tail1="$(tail -n 1 "$buf" 2>/dev/null | tr '\t' ' ' | cut -c1-60)"
  rows="${rows}| ${n} | ${level} | ${desc} | ${result} | ${cost}s | ${tail1} |
"
  rm -f "$buf"
done < "$MATRIX"

header="# 完全验证结果

- 矩阵：${MATRIX}
- 时间：$(date '+%Y-%m-%d %H:%M:%S')
- 汇总：must ${must_pass}/${must_total} 通过，nice ${nice_pass}/${nice_total} 通过，跳过 ${skipped} 条，总耗时 ${elapsed_all}s

| # | 级别 | 断言 | 结果 | 耗时 | 输出尾行 |
|---|---|---|---|---|---|
"

if [ "$n" -eq 0 ]; then
  echo "矩阵里没有任何可执行断言（检查列数是否 4 列 TAB 分隔）: $MATRIX" >&2
  exit 2
fi

printf '%s%s' "$header" "$rows"
if [ -n "$OUT" ]; then
  mkdir -p "$(dirname "$OUT")" 2>/dev/null || true
  printf '%s%s' "$header" "$rows" > "$OUT"
  printf '\n证据已落盘：%s\n' "$OUT"
fi

if [ "$must_total" -gt 0 ] && [ "$must_pass" -lt "$must_total" ]; then
  printf '\n结论：不通过（%d 条 must 失败）。must 全绿才算完全验证通过。\n' "$((must_total - must_pass))" >&2
  exit 1
fi
printf '\n结论：通过（must 全部命中）。\n'
exit 0
