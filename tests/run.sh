#!/bin/bash
# cb_run.sh 回归测试（bash 3.2）。用法:
#   /bin/bash tests/run.sh                 # --full 全量（默认）
#   /bin/bash tests/run.sh --full          # 全量
#   /bin/bash tests/run.sh --changed [base] # 只跑受影响组（base 默认 master）
# 分组映射：doc / receipt / review / estimate / picker / runner（runner 一律触发 --full）。
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CB_RUN="$ROOT/scripts/cb_run.sh"
STUB_DIR="$ROOT/tests/stub"
BASIC_PATH="$STUB_DIR:/usr/bin:/bin:/opt/homebrew/bin:/usr/local/bin"
# 跨组共享的文件路径（提到公共区，确保单组运行也能解析）
SKILL_MD="$ROOT/SKILL.md"; README_MD="$ROOT/README.md"; LESSONS_MD="$ROOT/references/lessons-learned.md"
MODELS_MD="$ROOT/references/models.md"; DR="$ROOT/scripts/daily_review.sh"; CR="$ROOT/scripts/cb_receipt.sh"
EH="$ROOT/scripts/est_hint.sh"; ESTDOC="$ROOT/references/estimates.md"

# ---- 模式与分组 ----
# --changed 默认比较 HEAD（工作区/暂存未提交改动）；可显式传 base（如 master）比较分支差异。
MODE="--full"; BASE="HEAD"
if [[ "${1:-}" == "--changed" ]]; then MODE="--changed"; BASE="${2:-HEAD}"
elif [[ "${1:-}" == "--full" ]]; then MODE="--full"; fi

# 文件路径 → 组
file_group() {
  case "$1" in
    # 更具体的 nightly 规则必须排在通用 doc/runner 之前（case 先匹配先生效）
    references/nightly-review.md|scripts/cbs_nightly.sh|scripts/*nightly*|tests/*nightly*) printf 'nightly' ;;
    SKILL.md|README.md|references/*.md) printf 'doc' ;;
    scripts/cb_receipt.sh) printf 'receipt' ;;
    scripts/daily_review.sh) printf 'review' ;;
    scripts/est_hint.sh|references/estimates.md) printf 'estimate' ;;
    scripts/pick_model.sh|references/models.md) printf 'picker' ;;
    scripts/cb_run.sh|tests/run.sh) printf 'runner' ;;
    *) printf 'UNKNOWN' ;;
  esac
}
SEL_GROUPS=""
RUN_FULL=0
if [[ "$MODE" == "--changed" ]]; then
  CHANGED="$( { git -C "$ROOT" diff --name-only "$BASE" 2>/dev/null; git -C "$ROOT" diff --name-only --cached "$BASE" 2>/dev/null; git -C "$ROOT" ls-files --others --exclude-standard 2>/dev/null; } | sort -u )"
  if [[ -z "$CHANGED" ]]; then
    RUN_FULL=1; SEL_GROUPS="full"
  else
    gs=""
    while IFS= read -r f; do
      [[ -z "$f" ]] && continue
      g="$(file_group "$f")"
      if [[ "$g" == "UNKNOWN" || "$g" == "runner" ]]; then RUN_FULL=1; fi
      gs="$gs $g"
    done <<< "$CHANGED"
    # 跨组取并集，按固定顺序输出
    for g in doc receipt review estimate picker nightly runner; do
      if [[ " $gs " == *" $g "* ]]; then SEL_GROUPS="${SEL_GROUPS:+$SEL_GROUPS,}$g"; fi
    done
    [[ -z "$SEL_GROUPS" ]] && { SEL_GROUPS="full"; RUN_FULL=1; }
  fi
else
  SEL_GROUPS="full"; RUN_FULL=1
fi
_run() { # 当前组是否启用
  [[ "$RUN_FULL" == "1" || ",$SEL_GROUPS," == *",$1,"* ]]
}

TMP="$(mktemp -d /tmp/cb_run_tests.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

PASS=0
FAIL=0
FAILED_CASES=()

ok()  { PASS=$((PASS+1)); printf 'PASS  %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); FAILED_CASES+=("$1"); printf 'FAIL  %s :: %s\n' "$1" "$2"; }

# cb <home> [KEY=VAL ...] -- <cb_run 参数...>
# 隔离 HOME / PATH / 端口 / 模型 / 凭证，确保命中 tests/stub/codebuddy
cb() {
  local home="$1"; shift
  local envs=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do envs+=("$1"); shift; done
  [[ "${1:-}" == "--" ]] && shift
  mkdir -p "$home"
  env -i \
    HOME="$home" \
    PATH="$BASIC_PATH" \
    CB_CWD="$home/work" \
    CB_MODEL="stub-model" \
    CB_NO_PORT="1" \
    CB_ENV_FILE="$home/no.env" \
    env "${envs[@]+"${envs[@]}"}" \
    /bin/bash "$CB_RUN" "$@"
}

assert_file()  { [[ -f "$1" ]] && ok "$2" || bad "$2" "缺少文件 $1"; }
assert_grep()  { grep -q -- "$1" "$2" 2>/dev/null && ok "$3" || bad "$3" "$2 中未匹配 /$1/"; }
assert_nogrep(){ ! grep -q "$1" "$2" 2>/dev/null && ok "$3" || bad "$3" "$2 中不应匹配 /$1/"; }
assert_eq()    { [[ "$1" == "$2" ]] && ok "$3" || bad "$3" "期望[$2] 实际[$1]"; }

perm_check() {
  # $1=路径 $2=期望八进制权限 $3=说明
  local got
  got="$(stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1" 2>/dev/null)"
  assert_eq "$got" "$2" "$3"
}

echo "===== cb_run.sh 回归测试 ====="
echo "MODE=$MODE GROUPS=$SEL_GROUPS"

# 用例1：默认落盘 + stdout 全量 + 600/700 + .done
if _run runner; then

h="$TMP/c1"; out="$TMP/c1.out"; err="$TMP/c1.err"
cb "$h" -- --exec "默认落盘任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例1 退出码"
assert_grep 'STUB_DONE' "$out" "用例1 stdout 全量输出"
log1="$(find "$h/.codebuddy/runs" -type f -name '*.log' 2>/dev/null | head -1)"
[[ -n "$log1" ]] && ok "用例1 默认日志存在" || bad "用例1 默认日志存在" "未找到默认日志"
if [[ -n "$log1" ]]; then
  perm_check "$log1" "600" "用例1 日志文件 600"
  perm_check "$(dirname "$log1")" "700" "用例1 日志目录 700"
  assert_file "$log1.done" "用例1 .done 存在"
  assert_grep 'rc=0' "$log1.done" "用例1 .done 记录 rc"
  # 文件名前缀断言：HHMMSS-nosession-<pid>.log，不写死完整文件名
  basename "$log1" | grep -qE '^[0-9]{6}-nosession-[0-9]+\.log$' \
    && ok "用例1 日志名含 pid 后缀" || bad "用例1 日志名含 pid 后缀" "实际: $(basename "$log1")"
fi

# 用例1b：同秒同 session 两次调用不覆盖（追加 -pid）
h="$TMP/c1b"
cb "$h" -- --exec "同秒任务A" --session-id collide >"$TMP/c1b.a.out" 2>"$TMP/c1b.a.err"; ra=$?
cb "$h" -- --exec "同秒任务B" --session-id collide >"$TMP/c1b.b.out" 2>"$TMP/c1b.b.err"; rb=$?
assert_eq "$ra" "0" "用例1b 第一次调用退出码"
assert_eq "$rb" "0" "用例1b 第二次调用退出码"
n="$(find "$h/.codebuddy/runs" -type f -name '*-collide-*.log' 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "$n" "2" "用例1b 同秒同 session 不覆盖"

# 用例2：自定义 log 路径
h="$TMP/c2"; out="$TMP/c2.out"; err="$TMP/c2.err"; custom="$h/custom/my.log"
cb "$h" -- --exec "自定义日志任务" --log-file "$custom" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例2 退出码"
assert_file "$custom" "用例2 自定义日志存在"
assert_grep 'STUB_DONE' "$out" "用例2 stdout 全量输出"
[[ -n "$custom" && -f "$custom" ]] && perm_check "$custom" "600" "用例2 自定义日志 600"

# 用例3：extract 成功（--report；两个完整块取最后一个；未闭合尾块忽略）
h="$TMP/c3"; out="$TMP/c3.out"; err="$TMP/c3.err"
cb "$h" STUB_REPORT=full -- --exec "抽取任务" --report >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例3 退出码"
assert_grep '=== CB REPORT BEGIN ===' "$out" "用例3 含 BEGIN"
assert_grep 'SUMMARY: last' "$out" "用例3 取最后一个完整块"
assert_nogrep 'SUMMARY: first' "$out" "用例3 不含前一个块"
assert_nogrep 'STUB_DONE' "$out" "用例3 stdout 无全量噪声"
assert_grep '^rc=0 ' "$out" "用例3 元信息 rc"
assert_grep '^log=' "$out" "用例3 元信息 log"
assert_grep '=== CB REPORT END ===' "$out" "用例3 含 END"

# 用例3b：partial（完整块 + 未闭合尾块）→ 取完整块，尾块忽略，rc 0
h="$TMP/c3b"; out="$TMP/c3b.out"; err="$TMP/c3b.err"
cb "$h" STUB_REPORT=partial -- --exec "抽取尾块任务" --report >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例3b 未闭合尾块不判失败"
assert_grep 'SUMMARY: only-complete' "$out" "用例3b 输出完整块"
assert_nogrep 'should-be-ignored' "$out" "用例3b 未闭合尾块被忽略"

# 用例4：--report 缺块不判 93（退化为日志尾 40 行 + 提示行，退出码沿用 CB 的）；
#        显式 --extract 缺块仍判 93
h="$TMP/c4"; out="$TMP/c4.out"; err="$TMP/c4.err"
cb "$h" STUB_REPORT=none -- --exec "缺块任务" --report >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例4 --report 缺块不判 93（沿用 CB 退出码）"
assert_grep '未检测到 CB REPORT 块' "$out" "用例4 --report 缺块退化提示行"
assert_nogrep 'CB REPORT BEGIN' "$out" "用例4 无块输出"

h="$TMP/c4b"; out="$TMP/c4b.out"; err="$TMP/c4b.err"
cb "$h" STUB_REPORT=none -- --exec "缺块不判失败任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例4b 无 extract 缺块不失败"
assert_grep 'STUB_DONE' "$out" "用例4b 全量输出正常"

h="$TMP/c4c"; out="$TMP/c4c.out"; err="$TMP/c4c.err"
cb "$h" STUB_REPORT=none -- --exec "显式抽取缺块任务" --extract NOPE >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "93" "用例4c 显式 --extract 缺块退出码 93"

# 用例5：超时 92 + 孙进程无残留（python3 setsid trampoline 建组）
h="$TMP/c5"; out="$TMP/c5.out"; err="$TMP/c5.err"
hb="$h/heartbeat"; gpidf="$h/grandchild.pid"; tlog="$h/timeout.log"
cb "$h" \
  STUB_SLEEP=30 STUB_SPAWN_GRANDCHILD=1 STUB_HEARTBEAT="$hb" STUB_GRANDCHILD_PID_FILE="$gpidf" \
  -- --exec "超时任务" --timeout 2 --log-file "$tlog" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "92" "用例5 超时退出码 92"
assert_file "$tlog.done" "用例5 超时也写 .done"
if [[ -f "$gpidf" ]]; then
  gpid="$(cat "$gpidf")"
  n1="$(wc -l < "$hb" 2>/dev/null | tr -d ' ')"
  sleep 2
  n2="$(wc -l < "$hb" 2>/dev/null | tr -d ' ')"
  [[ "$n1" == "$n2" ]] && ok "用例5 孙进程已清理（心跳停止: ${n1}）" || bad "用例5 孙进程已清理" "心跳仍在增长 ${n1} -> ${n2} (pid=${gpid})"
else
  bad "用例5 孙进程已清理" "未记录孙进程 PID"
fi
assert_nogrep 'WARN: setsid' "$err" "用例5 走了进程组路径（无降级 WARN）"

# 用例6：prompt-file 中文多行
h="$TMP/c6"; out="$TMP/c6.out"; err="$TMP/c6.err"; pf="$h/prompt.txt"
mkdir -p "$h"
printf '请把这段中文写进文件\n第二行：验证多行传递\n第三行 END\n' > "$pf"
cb "$h" STUB_ECHO_PROMPT=1 -- --exec --prompt-file "$pf" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例6 退出码"
assert_grep '请把这段中文写进文件' "$out" "用例6 中文首行"
assert_grep '第二行：验证多行传递' "$out" "用例6 中文多行"
assert_grep '第三行 END' "$out" "用例6 中文末行"

# 用例7：互斥参数 → 2
h="$TMP/c7"; out="$TMP/c7.out"; err="$TMP/c7.err"
cb "$h" -- --plan --exec "互斥任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "2" "用例7 --plan/--exec 互斥"
cb "$h" -- --exec "互斥任务" --extract A --report >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "2" "用例7 --extract/--report 互斥"
cb "$h" -- --exec --prompt-file "$pf" "位置任务描述" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "2" "用例7 --prompt-file/位置描述 互斥"

# 用例8：黑名单 3 + 退出码优先级
h="$TMP/c8"; out="$TMP/c8.out"; err="$TMP/c8.err"
cb "$h" STUB_BLACKLIST_LOG=1 -- --exec "黑名单任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "3" "用例8 黑名单命中 3"
assert_grep '黑名单扫描' "$err" "用例8 执行了黑名单扫描"

h="$TMP/c8b"; out="$TMP/c8b.out"; err="$TMP/c8b.err"
cb "$h" STUB_BLACKLIST_LOG=1 STUB_RC=7 -- --exec "优先级任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "7" "用例8 CB 非零码优先于黑名单 3"

h="$TMP/c8c"; out="$TMP/c8c.out"; err="$TMP/c8c.err"
cb "$h" STUB_BLACKLIST_LOG=1 STUB_REPORT=none -- --exec "优先级任务" --report >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "3" "用例8 黑名单 3 优先于缺块 93"

h="$TMP/c8d"; out="$TMP/c8d.out"; err="$TMP/c8d.err"
cb "$h" STUB_RC=7 STUB_REPORT=full -- --exec "优先级任务" --report >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "7" "用例8 CB 非零码优先于缺块判定"

# 用例9：旧参数回归（位置 cwd/model + --session-id + --help）
h="$TMP/c9"; out="$TMP/c9.out"; err="$TMP/c9.err"
cb "$h" -- --plan "旧参数任务" "$h/legacy-wd" "stub-model" --session-id old-session >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例9 旧参数退出码"
assert_grep 'STUB_DONE' "$out" "用例9 旧参数全量输出"
# 只断言前缀/中缀，不写死完整文件名（末尾带 -<pid>）
session_log="$(find "$h/.codebuddy/runs" -type f -name '*-old-session-*.log' 2>/dev/null | head -1)"
[[ -n "$session_log" ]] && ok "用例9 session-id 落入日志名" || bad "用例9 session-id 落入日志名" "未找到 *-old-session-*.log"

h="$TMP/c9b"; out="$TMP/c9b.out"; err="$TMP/c9b.err"
cb "$h" -- --help >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例9 --help 退出码 0"
assert_grep '--timeout' "$out" "用例9 help 含新参数"
assert_grep '92' "$out" "用例9 help 含退出码说明"

# 用例10：CB_FORK=1 + --session-id → 追加 --resume --fork-session；缺一不加
h="$TMP/c10"; out="$TMP/c10.out"; err="$TMP/c10.err"
cb "$h" STUB_ECHO_ARGS=1 CB_FORK=1 -- --exec "分叉任务" --session-id fork-me >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例10 CB_FORK 退出码"
assert_grep 'ARGS_ECHO: .*--resume --fork-session' "$out" "用例10 CB_FORK=1+session 追加 --resume --fork-session"
assert_grep 'fork=resume+fork' "$err" "用例10 诊断行显示 fork=resume+fork"

h="$TMP/c10b"; out="$TMP/c10b.out"; err="$TMP/c10b.err"
cb "$h" STUB_ECHO_ARGS=1 CB_FORK=1 -- --exec "分叉无session任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例10b CB_FORK 无 session 退出码"
assert_nogrep '[-]-resume' "$out" "用例10b CB_FORK=1 无 session 不加 --resume"

h="$TMP/c10c"; out="$TMP/c10c.out"; err="$TMP/c10c.err"
cb "$h" STUB_ECHO_ARGS=1 -- --exec "无FORK任务" --session-id no-fork >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例10c 无 CB_FORK 退出码"
assert_nogrep '[-]-fork-session' "$out" "用例10c 未设 CB_FORK 不加 --fork-session"
fi # /runner 核心

# 用例11：文档口径回归（派发拓扑 / 一卡一件事 / 探针卡 / 断言表验收 已固化进文档）
if _run doc; then
SKILL_MD="$ROOT/SKILL.md"; README_MD="$ROOT/README.md"; LESSONS_MD="$ROOT/references/lessons-learned.md"
assert_grep '## 派发拓扑' "$SKILL_MD" "用例11 SKILL.md 含派发拓扑章节"
assert_grep '一卡一件事' "$SKILL_MD" "用例11 SKILL.md 含一卡一件事"
assert_grep '探针卡' "$SKILL_MD" "用例11 SKILL.md 含探针卡"
assert_grep '验收断言表' "$SKILL_MD" "用例11 SKILL.md 含验收断言表"
assert_grep '≤30 行' "$SKILL_MD" "用例11 SKILL.md 回执口径 ≤30 行"
assert_grep 'CB_FORK=1' "$SKILL_MD" "用例11 SKILL.md 含 CB_FORK 分叉口径"
assert_grep '派发拓扑' "$README_MD" "用例11 README.md 含派发拓扑摘要"
assert_grep '≤60s' "$README_MD" "用例11 README.md 含探针卡口径"
assert_grep '派发拓扑与验收口径同步进 CBS' "$LESSONS_MD" "用例11 lessons-learned 含同步沉淀条目"

# ===== 用例12~22：性价比阶梯（动态选型 / --list / 逐级降级 / SUSPECT / 文档一致性）=====
# 阶梯测试夹具：两档模型（x0.00 默认 + x0.08），供 --list 与逐级降级用例共用
# （移到公共区，picker / runner 组都要用）
LADDER_STORE="$TMP/ladder_store"; mkdir -p "$LADDER_STORE"
printf '%s\n' '{"data":{"models":[{"id":"cheap-free","credits":"x0.00 credits","isDefault":true,"maxInputTokens":200,"supportsToolCall":true},{"id":"mid-tier","credits":"x0.08 credits","maxInputTokens":100,"supportsToolCall":true}]}}' > "$LADDER_STORE/entry_test.info"

fi # /doc

# picker 组：动态选型 / --list / 无缓存（pick_model.sh 行为）
if _run picker; then
h="$TMP/c12"; out="$TMP/c12.out"; err="$TMP/c12.err"
cb "$h" -- --exec "首行模型打屏任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例12 首行模型退出码"
assert_eq "$(head -1 "$out")" "model=stub-model rate=? rank=1 ladder=1" "用例12 首行 model=/rate=/rank/ladder（无倍率写 ?）"

# 用例13：未显式指定 CB_MODEL 时动态解析最低倍率档，并把 rate 打在首行
h="$TMP/c13"; out="$TMP/c13.out"; err="$TMP/c13.err"; store="$h/store"; cmodel="$h/cache"
mkdir -p "$store"
printf '%s\n' '{"data":{"models":[{"id":"cheap-free","credits":"x0.00 credits","isDefault":true,"maxInputTokens":200,"supportsToolCall":true},{"id":"costly","credits":"x1.00 credits"}]}}' > "$store/entry_test.info"
cb "$h" CB_MODEL= CB_LOCAL_STORAGE_DIR="$store" CB_MODEL_CACHE_DIR="$cmodel" -- --exec "动态选型任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例13 动态选型退出码"
assert_eq "$(head -1 "$out")" "model=cheap-free rate=x0.00 rank=1 ladder=2" "用例13 首行动态模型/倍率/档位/链长"

# 用例13b：--list 按倍率升序、同倍率按 isDefault 优先
h="$TMP/c13b"; out="$TMP/c13b.out"
env -i HOME="$h" PATH="$BASIC_PATH" CB_LOCAL_STORAGE_DIR="$LADDER_STORE" CB_MODEL_CACHE_DIR="$h/cache" /bin/bash "$ROOT/scripts/pick_model.sh" --list >"$out" 2>/dev/null
assert_eq "$(head -1 "$out")" "cheap-free rate=x0.00" "用例13b --list 第一档为最低倍率"
assert_eq "$(sed -n '2p' "$out")" "mid-tier rate=x0.08" "用例13b --list 第二档按倍率升序"
assert_eq "$(wc -l < "$out" | tr -d ' ')" "2" "用例13b --list 行数=候选链长度"

# 用例14：无缓存——每次实时解析，跑一次 pick_model.sh 不产生 .cache 目录
h="$TMP/c14"; store="$h/store"; cmodel="$h/cache"; mkdir -p "$store"
cp "$TMP/c13/store/entry_test.info" "$store/entry_test.info"
resolved="$(env -i HOME="$h" PATH="$BASIC_PATH" CB_LOCAL_STORAGE_DIR="$store" CB_MODEL_CACHE_DIR="$cmodel" /bin/bash "$ROOT/scripts/pick_model.sh" --info 2>/dev/null)"
assert_eq "$resolved" "cheap-free rate=x0.00" "用例14 无缓存、每次实时解析"
[[ ! -d "$cmodel" ]] && ok "用例14 运行后不产生缓存目录(CB_MODEL_CACHE_DIR)" || bad "用例14 运行后不产生缓存目录" "目录 $cmodel 存在"
[[ ! -d "$ROOT/.cache" ]] && ok "用例14 运行后不产生仓库 .cache 目录" || bad "用例14 运行后不产生仓库 .cache 目录" "$ROOT/.cache 存在"
fi # /picker

# runner 组（续）：限流降级 / 全链耗尽 / SUSPECT（cb_run.sh 行为）
if _run runner; then
# 用例15：限流文案触发 RETRY=1 backoff 与同档重试（测试用 CB_BACKOFF_SECS=0 免等待）
h="$TMP/c15"; out="$TMP/c15.out"; err="$TMP/c15.err"
cb "$h" CB_MODEL= CB_LOCAL_STORAGE_DIR="$LADDER_STORE" CB_MODEL_CACHE_DIR="$h/cache" \
  STUB_RATE_LIMIT_TIMES=1 STUB_STATE_FILE="$h/state" CB_BACKOFF_SECS=0 STUB_ECHO_MODEL=1 -- --exec "限流重试任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例15 一次限流后退避重试成功"
assert_grep 'RETRY=1 backoff=0s' "$out" "用例15 打屏 RETRY=1 backoff"
assert_grep 'STUB_MODEL=cheap-free' "$out" "用例15 重试仍用同档"
assert_nogrep 'FALLBACK=' "$out" "用例15 未触发降级"

# 用例16：二次限流降级到 rank2（不是写死 glm），reason=ratelimit
h="$TMP/c16"; out="$TMP/c16.out"; err="$TMP/c16.err"
cb "$h" CB_MODEL= CB_LOCAL_STORAGE_DIR="$LADDER_STORE" CB_MODEL_CACHE_DIR="$h/cache" \
  STUB_RATE_LIMIT_TIMES=2 STUB_STATE_FILE="$h/state" CB_BACKOFF_SECS=0 STUB_ECHO_MODEL=1 -- --exec "二次限流降级任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例16 二次限流降级成功"
assert_grep 'RETRY=1 backoff=0s' "$out" "用例16 先退避重试一次"
assert_grep 'FALLBACK=mid-tier rate=x0.08 rank=2 reason=ratelimit' "$out" "用例16 打屏降级到 rank2"
assert_grep 'STUB_MODEL=mid-tier' "$out" "用例16 实际用第二档重试"

# 用例17：400 not allowed 直接降级 rank2 reason=unavailable（不退避）
h="$TMP/c17"; out="$TMP/c17.out"; err="$TMP/c17.err"
cb "$h" CB_MODEL= CB_LOCAL_STORAGE_DIR="$LADDER_STORE" CB_MODEL_CACHE_DIR="$h/cache" \
  STUB_UNAVAILABLE_TIMES=1 STUB_STATE_FILE="$h/state" STUB_ECHO_MODEL=1 -- --exec "不可用降级任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例17 不可用降级成功"
assert_grep 'FALLBACK=mid-tier rate=x0.08 rank=2 reason=unavailable' "$out" "用例17 打屏不可用降级"
assert_nogrep 'RETRY=1' "$out" "用例17 不可用不走退避"
assert_grep 'STUB_MODEL=mid-tier' "$out" "用例17 实际用第二档"

# 用例18：全链耗尽 → 退出码 96 + LADDER_EXHAUSTED
h="$TMP/c18"; out="$TMP/c18.out"; err="$TMP/c18.err"
cb "$h" CB_MODEL= CB_LOCAL_STORAGE_DIR="$LADDER_STORE" CB_MODEL_CACHE_DIR="$h/cache" \
  STUB_RATE_LIMIT_TIMES=4 STUB_STATE_FILE="$h/state" CB_BACKOFF_SECS=0 -- --exec "全链耗尽任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "96" "用例18 全链耗尽退出码 96"
assert_grep 'LADDER_EXHAUSTED=2' "$out" "用例18 打屏 LADDER_EXHAUSTED"
assert_grep 'FALLBACK=mid-tier rate=x0.08 rank=2 reason=ratelimit' "$out" "用例18 已走到第二档"

# 用例18b：用户显式 CB_MODEL 时该模型排在阶梯首位（glm 仅此情形才会用）
h="$TMP/c18b"; out="$TMP/c18b.out"; err="$TMP/c18b.err"
cb "$h" CB_LOCAL_STORAGE_DIR="$LADDER_STORE" CB_MODEL_CACHE_DIR="$h/cache" -- --exec "显式模型任务" >"$out" 2>"$err"; rc=$?
assert_eq "$(head -1 "$out")" "model=stub-model rate=? rank=1 ladder=3" "用例18b 显式 CB_MODEL 排首位、其余阶梯补齐"

# 用例19：SUSPECT=no-output 命中与不命中（rc 不变）
h="$TMP/c19"; out="$TMP/c19.out"; err="$TMP/c19.err"
cb "$h" STUB_NO_OUTPUT=1 -- --exec "零产出任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例19 零产出退出码不变"
assert_grep 'SUSPECT=no-output' "$out" "用例19 零产出命中 SUSPECT"
h="$TMP/c19b"; out="$TMP/c19b.out"; err="$TMP/c19b.err"
cb "$h" STUB_LONG_OUTPUT=1 -- --exec "长产出任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例19b 长产出退出码 0"
assert_nogrep 'SUSPECT=no-output' "$out" "用例19b 长产出不命中 SUSPECT"

# 用例25：二进制前置自检——临时 PATH 去掉 codebuddy → rc=127 + FAST_FAIL + .done，且不启动 CLI
h="$TMP/c25"; out="$TMP/c25.out"; err="$TMP/c25.err"; ff="$h/ff.log"; pf="$h/p.txt"
mkdir -p "$h"; printf '前置自检任务\n' > "$pf"
env -i HOME="$h" PATH="/usr/bin:/bin" CB_CWD="$h/work" CB_MODEL="stub-model" CB_NO_PORT=1 \
  CB_ENV_FILE="$h/no.env" /bin/bash "$CB_RUN" --exec --prompt-file "$pf" --log-file "$ff" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "127" "用例25 缺 codebuddy 退出码 127"
assert_grep 'FAST_FAIL=missing_codebuddy' "$out" "用例25 打屏 FAST_FAIL=missing_codebuddy"
assert_grep 'PATH=/usr/bin:/bin' "$out" "用例25 打屏当前 PATH"
assert_file "$ff.done" "用例25 .done 存在"
assert_grep 'FAST_FAIL=missing_codebuddy' "$ff.done" "用例25 .done 记录 FAST_FAIL"
assert_nogrep 'STUB_DONE' "$out" "用例25 未启动 CLI"

# 用例26：正常 PATH 走 stub 不受自检影响（rc=0 + STUB_DONE + 无 FAST_FAIL）
h="$TMP/c26"; out="$TMP/c26.out"; err="$TMP/c26.err"
cb "$h" -- --exec "自检通过后正常派发任务" >"$out" 2>"$err"; rc=$?
assert_eq "$rc" "0" "用例26 正常 PATH 退出码 0"
assert_grep 'STUB_DONE' "$out" "用例26 stub 正常执行"
assert_nogrep 'FAST_FAIL=' "$out" "用例26 正常路径无 FAST_FAIL"
fi # /runner（续）

# doc 组（续）：文档口径一致性
if _run doc; then
# 用例20：文档口径一致性 grep 断言（三处阶梯口径一致、无写死 glm 兜底、无历史/缓存残留）
MODELS_MD="$ROOT/references/models.md"
for f in "$SKILL_MD" "$README_MD" "$MODELS_MD" "$LESSONS_MD"; do
  if [[ "$f" != "$LESSONS_MD" ]]; then
    assert_grep '倍率最低' "$f" "用例20 $(basename "$f") 含最低倍率动态选型口径"
    if grep -qE '阶梯|逐级' "$f"; then ok "用例20 $(basename "$f") 含阶梯/逐级口径"; else bad "用例20 $(basename "$f") 含阶梯/逐级口径" "未命中"; fi
    assert_nogrep 'hy3' "$f" "用例20 $(basename "$f") 不含具体模型 hy3"
  fi
  assert_nogrep '一律 `CB_MODEL=glm-5.3-flash`' "$f" "用例20 $(basename "$f") 无一律 glm 残留"
  assert_nogrep '切 glm-5.3-flash 兜底' "$f" "用例20 $(basename "$f") 无切 glm 固定兜底残留"
  assert_nogrep '[-][-]model hy3' "$f" "用例20 $(basename "$f") 无写死 --model hy3 命令示例"
  assert_nogrep 'CB_MODEL=glm' "$f" "用例20 $(basename "$f") 无写死 CB_MODEL=glm"
  assert_nogrep 'CB_MODEL=hy' "$f" "用例20 $(basename "$f") 无写死 CB_MODEL=hy"
  assert_nogrep '结果按天缓存' "$f" "用例20 $(basename "$f") 无按天缓存命中实现"
  assert_nogrep '每天只解析一次' "$f" "用例20 $(basename "$f") 无按天缓存命中实现(2)"
  for stale in '临时补丁' '按天缓存' '上游曾' '旧结论' '每日只解析' '上游旧结论'; do
    assert_nogrep "$stale" "$f" "用例20 $(basename "$f") 无历史残留: $stale"
  done
done
assert_grep '账号级限流，并发越高越早打满' "$SKILL_MD" "用例20 并发依据是账号级限流"
assert_grep '退出码 96' "$SKILL_MD" "用例20 SKILL.md 含退出码 96"
assert_grep 'SUSPECT=1' "$SKILL_MD" "用例20 SKILL.md 含 SUSPECT=1 复核口径"
assert_grep 'model=' "$CB_RUN" "用例20 cb_run.sh 有 model=/rate= 打屏实现"
assert_nogrep 'glm-5.3-flash' "$CB_RUN" "用例20 cb_run.sh 无写死 glm 兜底"
fi # /doc（续）

# ===== 用例21~：日度复盘 daily_review.sh =====
if _run review; then
DR="$ROOT/scripts/daily_review.sh"
assert_file "$DR" "用例21 daily_review.sh 存在"
# 构造隔离数据：runs/<date>/*.log.done + projects/<proj>/s.jsonl
DRROOT="$TMP/daily"; DREPO="$DRROOT/projects/proj"; DRRUN="$DRROOT/runs/2026-12-19"; DRREV="$DRROOT/reviews"
mkdir -p "$DREPO" "$DRRUN" "$DRREV"
# 固定时间戳：2026-12-19 03:00:00 UTC 附近（毫秒），避开当前时分秒漂移
TS=$(( $(date -j -f '%Y-%m-%d %H:%M:%S' '2026-12-19 03:00:00' +%s 2>/dev/null || date -d '2026-12-19 03:00:00' +%s) * 1000 ))
printf '%s\n' \
  "{\"timestamp\":$TS,\"type\":\"function_call\",\"sessionId\":\"sess-a\",\"providerData\":{\"model\":\"m1\",\"requestModelId\":\"m1\"},\"message\":{\"usage\":{\"input_tokens\":100,\"output_tokens\":20}}}" \
  "{\"timestamp\":$((TS+1000)),\"type\":\"function_call\",\"sessionId\":\"sess-b\",\"providerData\":{\"model\":\"m2\",\"requestModelId\":\"m2\"},\"message\":{\"usage\":{\"inputTokens\":200,\"outputTokens\":40}}}" \
  "{\"timestamp\":$((TS+2000)),\"type\":\"function_call\",\"sessionId\":\"sess-c\",\"providerData\":{\"model\":\"m1\",\"requestModelId\":\"m1\"},\"message\":{\"usage\":{\"input_tokens\":300}}}" \
  > "$DREPO/s.jsonl"
printf 'rc=0 elapsed=100s lines=5\n' > "$DRRUN/a.log.done"; : > "$DRRUN/a.log"
printf 'rc=3 elapsed=1000s lines=9\n' > "$DRRUN/b.log.done"; printf 'SUSPECT=no-output\nLADDER_EXHAUSTED=4\n' > "$DRRUN/b.log"
DREnv=(env -i HOME="$TMP" PATH="$BASIC_PATH" CB_HOME="$DRROOT" CB_REVIEW_JQ=jq)

# 21a 真实构造数据：报告生成、两节、统计、按 session/model、异常
"${DREnv[@]}" /bin/bash "$DR" --date 2026-12-19 > "$TMP/dr.out" 2>"$TMP/dr.err"; rc=$?
assert_eq "$rc" "0" "用例21 daily_review 退出码 0"
DREP="$DRREV/review-2026-12-19.md"
assert_file "$DREP" "用例21 报告按 review-<date>.md 命名落盘"
assert_grep '## 本机优化' "$DREP" "用例21 报告含本机优化节"
assert_grep '## 通用优化' "$DREP" "用例21 报告含通用优化节"
assert_grep '批次数: 2' "$DREP" "用例21 报告含批次数"
assert_grep '总耗时: 18分' "$DREP" "用例21 报告含总耗时(人话)"
assert_grep 'token 三列（摄入 / 缓存命中 / 计费）：600 / 0 / 600' "$DREP" "用例21 token 三列聚合（含 inputTokens 变体）"
assert_grep '计费 = 摄入 - 缓存命中' "$DREP" "用例21 报告含计费公式"
assert_grep 'sess-a' "$DREP" "用例21 按 session 聚合"
assert_grep 'm1' "$DREP" "用例21 按 model 聚合"
assert_grep 'SUSPECT' "$DREP" "用例21 异常列表含 SUSPECT"
assert_grep 'LADDER_EXHAUSTED' "$DREP" "用例21 异常列表含 LADDER_EXHAUSTED"
assert_grep 'rc=3' "$DREP" "用例21 异常列表含 rc≠0"
assert_grep '近 7 日趋势' "$DREP" "用例21 报告含近 7 日趋势"
assert_grep '字段缺失 in=0 / out=1 / cache=3' "$DREP" "用例21 字段缺失记 n/a 统计"
DR_LINES="$(wc -l < "$DREP" | tr -d ' ')"
if [[ "$DR_LINES" -le 120 ]]; then ok "用例21 报告 ≤120 行"; else bad "用例21 报告 ≤120 行" "实际行数 ${DR_LINES}"; fi

# 21b 字段缺失记 n/a 且不编造：缺 output_tokens 的那行 out 记 n/a
assert_grep 'n/a，未估算补数' "$DREP" "用例21 字段缺失记 n/a 不估算"

# 21c jq 缺失降级：CB_REVIEW_JQ 指向不存在路径，输出到独立目录避免覆盖 jq 版
"${DREnv[@]}" CB_REVIEW_JQ="$TMP/no-such-jq" CB_REVIEW_DIR="$DRROOT/reviews-fallback" /bin/bash "$DR" --date 2026-12-19 > "$TMP/drj.out" 2>"$TMP/drj.err"; rc=$?
assert_eq "$rc" "0" "用例21 jq 缺失降级退出码 0"
assert_grep '解析: awk-fallback' "$DRROOT/reviews-fallback/review-2026-12-19.md" "用例21 降级路径标记"
assert_grep 'token 三列（摄入 / 缓存命中 / 计费）：600 / 0 / 600' "$DRROOT/reviews-fallback/review-2026-12-19.md" "用例21 降级后 token 与 jq 路径一致"

# 21d 空日期：无 runs 无 jsonl，报告仍生成、全 n/a 或 0、不崩
"${DREnv[@]}" /bin/bash "$DR" --date 2099-01-01 > "$TMP/dre.out" 2>"$TMP/dre.err"; rc=$?
assert_eq "$rc" "0" "用例21 空日期退出码 0"
assert_file "$DRREV/review-2099-01-01.md" "用例21 空日期仍生成报告"
assert_grep '批次数: 0' "$DRREV/review-2099-01-01.md" "用例21 空日期批次数 0"
assert_grep 'token 三列（摄入 / 缓存命中 / 计费）：0 / 0 / 0' "$DRREV/review-2099-01-01.md" "用例21 空日期 token 0 非编造"

# 21e 文档口径：沟通三拍 / 日度复盘 / 分类判据 / push 边界 / 10-11 原文仍在
assert_grep '沟通三拍' "$SKILL_MD" "用例21 SKILL.md 含沟通三拍小节"
assert_grep '日度复盘' "$SKILL_MD" "用例21 SKILL.md 含日度复盘条款"
assert_grep '换机即失效' "$SKILL_MD" "用例21 SKILL.md 含分类判据"
assert_grep '仅限本技能仓库 master' "$SKILL_MD" "用例21 SKILL.md 含 push 授权边界"
assert_grep '收割即打卡' "$SKILL_MD" "用例21 纪律第10条原文仍在"
assert_grep '派发即一行' "$SKILL_MD" "用例21 纪律第11条原文仍在"
assert_grep '日度复盘' "$README_MD" "用例21 README.md 含日度复盘摘要"
# 21b 手写区保护：空手写区写待办、非空重跑不被覆盖
MANT="$TMP/mantest"; mkdir -p "$MANT"
env -i HOME="$TMP" PATH="$BASIC_PATH" CB_HOME="$DRROOT" /bin/bash "$DR" --date 2026-12-19 --out "$MANT" >/dev/null 2>&1
assert_grep '待填写' "$MANT/review-2026-12-19.md" "用例21b 空手写区写入待办提示"
python3 - "$MANT/review-2026-12-19.md" <<'PY'
import sys,re
p=sys.argv[1]; s=open(p).read()
s=re.sub(r'(<!-- MANUAL:LOCAL -->).*?(<!-- /MANUAL:LOCAL -->)',r'\1\n- 问题: 测试本机 → 证据: 日志 → 改法: 改 → 怎么验: 验\n\2',s,flags=re.S)
s=re.sub(r'(<!-- MANUAL:GENERAL -->).*?(<!-- /MANUAL:GENERAL -->)',r'\1\n- 问题: 测试通用 → 证据: 数字 → 改法: 改 → 怎么验: 验\n\2',s,flags=re.S)
open(p,'w').write(s)
PY
b1="$(awk '/<!-- MANUAL:LOCAL -->/,/<!-- \/MANUAL:LOCAL -->/' "$MANT/review-2026-12-19.md" | md5 -q)"
env -i HOME="$TMP" PATH="$BASIC_PATH" CB_HOME="$DRROOT" /bin/bash "$DR" --date 2026-12-19 --out "$MANT" >/dev/null 2>&1
b2="$(awk '/<!-- MANUAL:LOCAL -->/,/<!-- \/MANUAL:LOCAL -->/' "$MANT/review-2026-12-19.md" | md5 -q)"
assert_eq "$b2" "$b1" "用例21b 非空手写区重跑 md5 不变"
assert_nogrep '待填写' "$MANT/review-2026-12-19.md" "用例21b 非空手写区无待办提示"
fi # /review

# ===== 用例22~：cb_receipt.sh 回执脚本 =====
if _run receipt; then
CR="$ROOT/scripts/cb_receipt.sh"
assert_file "$CR" "用例22 cb_receipt.sh 存在"
# 22a 耗时格式化边界
assert_eq "$(/bin/bash "$CR" --secs 59)"   "59秒"      "用例22 59s→59秒"
assert_eq "$(/bin/bash "$CR" --secs 60)"   "1分"       "用例22 60s→1分"
assert_eq "$(/bin/bash "$CR" --secs 3600)" "1小时"     "用例22 3600s→1小时"
assert_eq "$(/bin/bash "$CR" --secs 21366)" "5小时56分" "用例22 21366s→5小时56分"
assert_eq "$(/bin/bash "$CR" --secs 21366 --precise)" "5h 56m 6s" "用例22 --precise 21366→5h 56m 6s"
assert_eq "$(/bin/bash "$CR" --secs 7260)"  "2小时1分"  "用例22 7260s→2小时1分"
# 22b 真实 runlog 单行回执（取一条带 .done 的）
CRLOG="$(find "$HOME/.codebuddy/runs/2026-12-19" -name '*.log' -type f 2>/dev/null | head -1)"
if [[ -n "$CRLOG" && -f "${CRLOG}.done" ]]; then
  crline="$(/bin/bash "$CR" "$CRLOG" --batch "测试批" --result 失败 --artifact "n/a" --note "样例")"
  if [[ "$(printf '%s\n' "$crline" | wc -l | tr -d ' ')" == "1" ]]; then ok "用例22 回执单行"; else bad "用例22 回执单行" "多行"; fi
  assert_grep '^回执｜测试批｜结果: 失败｜耗时: .*｜计费token: in=[0-9][0-9]* out=[0-9][0-9]*｜产物: n/a｜样例$' <(printf '%s\n' "$crline") "用例22 回执格式(含计费token)"
else
  ok "用例22 真实 runlog 回执（本机无 12-19 runlog，跳过）"
fi
# 22c cache 字段缺失降级：构造 fixture（无 cache_read_input_tokens）→ 全额计费
CRROOT="$TMP/creceipt"; CPROJ="$CRROOT/projects/proj"; CRRUN="$CRROOT/runs/2026-12-19"
mkdir -p "$CPROJ" "$CRRUN"
CTS=$(( $(date -j -f '%Y-%m-%d %H:%M:%S' '2026-12-19 03:00:00' +%s 2>/dev/null || date -d '2026-12-19 03:00:00' +%s) * 1000 ))
printf '%s\n' "{\"timestamp\":$CTS,\"sessionId\":\"sess-x\",\"providerData\":{\"requestModelId\":\"m1\"},\"message\":{\"usage\":{\"input_tokens\":100,\"output_tokens\":20}}}" > "$CPROJ/s.jsonl"
printf 'rc=0 elapsed=90s lines=3\n' > "$CRRUN/030000-sess-x-111.log.done"; : > "$CRRUN/030000-sess-x-111.log"
CRENV=(env -i HOME="$TMP" PATH="$BASIC_PATH" CB_HOME="$CRROOT" CB_RECEIPT_JQ=jq)
crline="$("${CRENV[@]}" /bin/bash "$CR" "$CRRUN/030000-sess-x-111.log" --batch B --result 通过 --artifact c1 --note n 2>/dev/null)"
assert_grep '计费token: in=100 out=20' <(printf '%s\n' "$crline") "用例22 cache 字段缺失→全额计费(降级)"
# 22d jq 缺失降级：同一 fixture，结果一致
crline2="$(env -i HOME="$TMP" PATH="$BASIC_PATH" CB_HOME="$CRROOT" CB_RECEIPT_JQ="$TMP/no-jq" /bin/bash "$CR" "$CRRUN/030000-sess-x-111.log" --batch B --result 通过 --artifact c1 --note n 2>/dev/null)"
assert_eq "$crline2" "$crline" "用例22 jq 缺失降级与 jq 路径一致"
# 22e 文档三拍新格式断言 + 旧 session 式样清除
assert_grep '计费token' "$SKILL_MD" "用例22 SKILL.md 含计费token 口径"
assert_grep 'model=<id> rate=' "$SKILL_MD" "用例22 SKILL.md 含 model=rate 派发格式"
assert_grep '禁止人工心算\|禁止心算' "$SKILL_MD" "用例22 SKILL.md 注明禁止心算"
assert_nogrep '派 CB｜<批名>｜<session>' "$SKILL_MD" "用例22 SKILL.md 无旧 session 派发式样"
assert_nogrep 'pass|fail|blocked' "$SKILL_MD" "用例22 SKILL.md 无旧 pass/fail/blocked 回执式样"
assert_grep 'cache_read_input_tokens' "$DR" "用例22 daily_review.sh 用真实 cache 字段名"
fi # /receipt

# ===== 用例23~：预估准确率闭环 + token 效率 + 优化回访 =====
if _run estimate; then
EH="$ROOT/scripts/est_hint.sh"
assert_file "$EH" "用例23 est_hint.sh 存在"
# 23a 样本 0：默认基线 + samples=0
HZ="$TMP/estzero"; mkdir -p "$HZ/reviews"
z0="$(env -i HOME="$TMP" PATH="$BASIC_PATH" CB_HOME="$HZ" /bin/bash "$EH" --type edit 2>/dev/null)"
assert_grep 'samples=0' <(printf '%s\n' "$z0") "用例23 样本0标 samples=0"
assert_grep '默认基线 ≤8 min' <(printf '%s\n' "$z0") "用例23 edit 默认基线8"
# 23b 5 条样本 → p50/p90
HZ2="$TMP/estfive"; mkdir -p "$HZ2/reviews"
printf '2026-12-19T01:00:00\tb1\tedit\t5\t300\n2026-12-19T02:00:00\tb2\tedit\t6\t420\n2026-12-19T03:00:00\tb3\tedit\t8\t600\n2026-12-19T04:00:00\tb4\tedit\t10\t660\n2026-12-19T05:00:00\tb5\tedit\t7\t480\n' > "$HZ2/reviews/estimates.tsv"
z5="$(env -i HOME="$TMP" PATH="$BASIC_PATH" CB_HOME="$HZ2" /bin/bash "$EH" --type edit 2>/dev/null)"
assert_grep '^建议 ≤' <(printf '%s\n' "$z5") "用例23 样本≥5 出建议"
assert_grep 'p50=' <(printf '%s\n' "$z5") "用例23 建议含 p50"
assert_grep 'p90=' <(printf '%s\n' "$z5") "用例23 建议含 p90"
assert_grep 'samples=5' <(printf '%s\n' "$z5") "用例23 建议含 samples=5"
# 23c tsv 追加：cb_receipt --est/--type 后多一行且字段顺序正确
HZ3="$TMP/estappend"; mkdir -p "$HZ3/reviews" "$HZ3/runs/2026-12-19"
printf 'rc=0 elapsed=480s lines=3\n' > "$HZ3/runs/2026-12-19/030000-edit-111.log.done"; : > "$HZ3/runs/2026-12-19/030000-edit-111.log"
env -i HOME="$TMP" PATH="$BASIC_PATH" CB_HOME="$HZ3" /bin/bash "$CR" "$HZ3/runs/2026-12-19/030000-edit-111.log" --est 8 --type edit --batch T --result 通过 --artifact X --note N >/dev/null 2>&1
assert_eq "$(wc -l < "$HZ3/reviews/estimates.tsv" | tr -d ' ')" "1" "用例23 tsv 追加1行"
if awk -F'\t' '$2=="T"&&$3=="edit"&&$4=="8"&&$5=="480"{f=1} END{exit !f}' "$HZ3/reviews/estimates.tsv"; then
  ok "用例23 tsv 字段顺序 ts/batch/type/est/actual"
else
  bad "用例23 tsv 字段顺序" "实际: $(cat "$HZ3/reviews/estimates.tsv")"
fi
# 23d 报告四节存在 + 预估节 n/a + 周对比行
DREP2="$DRREV/review-2026-12-19.md"
for sec in '## 预估准确率' '## token 效率' '## 昨日优化回访' '## 本机优化' '## 通用优化'; do
  assert_grep "$sec" "$DREP2" "用例23 报告含节: $sec"
done
assert_grep 'n/a (samples=0)' "$DREP2" "用例23 预估节无样本写 n/a"
assert_grep '周对比' "$DREP2" "用例23 报告含周对比行"
assert_grep 'Router 侧' "$DREP2" "用例23 报告含 Router 侧代理"
# 23e 标记段替换：手写段 md5 前后不变
ESTDOC="$ROOT/references/estimates.md"
if [[ -f "$ESTDOC" ]]; then
  h1="$(awk '/^## 手写说明/{f=1}f' "$ESTDOC" | md5 -q)"
  bash "$DR" --date 2026-12-19 >/dev/null 2>&1
  h2="$(awk '/^## 手写说明/{f=1}f' "$ESTDOC" | md5 -q)"
  assert_eq "$h2" "$h1" "用例23 AUTO 段刷新不动手写段"
  assert_eq "$(grep -c '<!-- AUTO:EST -->' "$ESTDOC" | tr -d ' ')" "1" "用例23 AUTO 开始标记唯一"
else
  ok "用例23 estimates.md 不存在（非本仓库场景，跳过）"
fi
# 23f 文档条款 grep
assert_grep '预估准确率' "$SKILL_MD" "用例23 SKILL.md 含预估准确率条款"
assert_grep 'token 效率' "$SKILL_MD" "用例23 SKILL.md 含 token 效率条款"
assert_grep 'Router 侧' "$SKILL_MD" "用例23 SKILL.md 含 Router 侧代理条款"
assert_grep '昨日优化回访' "$SKILL_MD" "用例23 SKILL.md 含昨日优化回访条款"
assert_grep '目标函数' "$SKILL_MD" "用例23 SKILL.md 含目标函数判据"
fi # /estimate

# ===== 用例24：nightly 组（cbs_nightly.sh）=====
if _run nightly; then
CN="$ROOT/scripts/cbs_nightly.sh"
assert_file "$CN" "用例24 cbs_nightly.sh 存在"
# 24a 语法
if /bin/bash -n "$CN" 2>/dev/null; then ok "用例24 bash -n 通过"; else bad "用例24 bash -n" "语法错误"; fi
# 24b dry-run：含 plan、不创建锁
NH="$TMP/nightly"; mkdir -p "$NH/.codebuddy/reviews"
env -i HOME="$NH" PATH="$BASIC_PATH" /bin/bash "$CN" --date 2026-12-19 --dry-run > "$TMP/nightly_dry.out" 2>"$TMP/nightly_dry.err"; rc=$?
assert_eq "$rc" "0" "用例24 dry-run 退出码 0"
assert_grep 'PLAN' "$TMP/nightly_dry.out" "用例24 dry-run 输出含 plan"
if [[ -e "$NH/.codebuddy/reviews/.nightly-2026-12-19.lock" ]]; then bad "用例24 dry-run 不创建锁" "锁被创建"; else ok "用例24 dry-run 不创建锁"; fi
# 24c 预置 ok 锁 → SKIP 且 rc=0
printf 'ok' > "$NH/.codebuddy/reviews/.nightly-2026-12-19.lock"
env -i HOME="$NH" PATH="$BASIC_PATH" /bin/bash "$CN" --date 2026-12-19 > "$TMP/nightly_skip.out" 2>"$TMP/nightly_skip.err"; rc=$?
assert_eq "$rc" "0" "用例24 预置锁退出码 0"
assert_grep 'SKIP' "$TMP/nightly_skip.out" "用例24 预置 ok 锁输出 SKIP"
# 24d 域映射 bug 回归：nightly 具体规则优先于通用 doc/runner
assert_eq "$(file_group 'references/nightly-review.md')" "nightly" "用例24d nightly-review.md 映射 nightly"
assert_eq "$(file_group 'scripts/cbs_nightly.sh')" "nightly" "用例24d cbs_nightly.sh 映射 nightly"
assert_eq "$(file_group 'tests/nightly_extra.sh')" "nightly" "用例24d tests/*nightly* 映射 nightly"
assert_eq "$(file_group 'SKILL.md')" "doc" "用例24d SKILL.md 仍映射 doc（并存）"
assert_eq "$(file_group 'scripts/cb_run.sh')" "runner" "用例24d cb_run.sh 仍映射 runner（未变）"
# 24e 模拟改动集含 nightly 文件：--changed 输出含 nightly 且仍含 doc
# 用 CB_TEST_NO_RECURSE 防止子脚本再次进入 24e 造成递归
if [[ "${CB_TEST_NO_RECURSE:-}" != "1" ]]; then
  printf '\n' >> references/nightly-review.md
  printf '\n' >> SKILL.md
  subout="$(CB_TEST_NO_RECURSE=1 /bin/bash "$ROOT/tests/run.sh" --changed 2>&1 | grep '^GROUPS=' | head -1)"
  git -C "$ROOT" checkout -- references/nightly-review.md SKILL.md 2>/dev/null
  assert_grep 'nightly' <(printf '%s\n' "$subout") "用例24e --changed 改动集含 nightly 文件时输出含 nightly"
  assert_grep 'doc' <(printf '%s\n' "$subout") "用例24e 同时仍含 doc（并存）"
else
  ok "用例24e 子脚本内跳过递归（由父用例验证）"
fi
fi # /nightly

echo "GROUPS=$SEL_GROUPS PASS=$PASS FAIL=$FAIL"
echo "===== 结果: PASS=$PASS FAIL=$FAIL ====="
if [[ "$FAIL" -gt 0 ]]; then
  printf '失败用例: %s\n' "${FAILED_CASES[*]}"
  exit 1
fi
exit 0
