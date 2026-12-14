#!/usr/bin/env bash
# cb_run.sh — 以"监督者模式"调用 CodeBuddy CLI
#
# 用法:
#   cb_run.sh --plan   "任务描述" [cwd] [model] [--session-id 名称] [选项]
#   cb_run.sh --exec   "任务描述" [cwd] [model] [--session-id 名称] [选项]
#   cb_run.sh --exec --prompt-file <文件> [--session-id 名称] [选项]
#   cb_run.sh --help
#
# 选项:
#   --session-id <名称>   透传 CodeBuddy 的 --session-id，保持会话连续性；
#                        会话名按业务方向取，沿用 references/sessions.md 映射表；
#                        不提供则该参数省略（向后兼容）。
#   --log-file <路径>     自定义日志落盘路径（默认见下方"日志"）。
#   --extract <标记>      抽取模式：stdout 只输出最后一个完整块 + 2 行元信息；
#                        块形如 "=== <标记> BEGIN ===" 到 "=== <标记> END ==="，
#                        未闭合的尾块忽略；与 --report 互斥。
#   --report              等价于 --extract "CB REPORT"；与 --extract 互斥。
#   --timeout <秒>        超过 N 秒杀进程组并返回 92；0/省略表示不限时。
#   --prompt-file <文件>  从文件读取任务描述（支持中文多行）；
#                        与位置任务描述互斥（此时 cwd/model 用 CB_CWD/CB_MODEL 传）。
#
# 日志（默认）:
#   ~/.codebuddy/runs/<YYYY-MM-DD>/<HHMMSS>-<session|nosession>.log
#   目录 700、文件 600；不进任何 git。旧调用仍在 stdout 看到全量输出，同时多一份日志。
#   --extract/--report 时 stdout 只给最后一个完整块 + 两行元信息：
#     第 1 行 rc=<CB退出码> elapsed=<秒> lines=<行数>
#     第 2 行 log=<日志绝对路径>
#   完成后原子写 <日志>.done（rc/elapsed/lines），供外部阻塞等待/判定，替代轮询 stdout。
#   日志可能含敏感信息，不自动清理；定期手动清理（见 README）。
#
# 默认值:
#   cwd   = ~/workspace
#   model = 动态选型（默认）：取本机模型目录里倍率最低的一档（性价比最高），
#           结果按天缓存到 <skill根>/.cache/model，每日只解析一次；
#           取不到时不传 --model，交给 CLI 用它自己的默认。
#           显式指定：CB_MODEL 环境变量 / 位置参数第 3 个 / --refresh 由 pick_model.sh 处理
#           强制刷新缓存：scripts/pick_model.sh --refresh
#
# 本机适配（脚本自动处理，通常不用管）:
#   CB_ENV_FILE      凭证文件路径，默认 <skill根>/.env.local（已被 .gitignore 忽略）
#   CB_PORT          起始端口，默认 49211；被占用则自动向上探测（避开 WorkBuddy Electron 常占的 51803）
#   CB_NO_PORT=1     不探测端口、不传 --port，回到上游原始行为
#   CB_NODE_BIN_DIR  指定 node 的 bin 目录，默认自动优先用 nvm 最新版
#   环境里已存在的变量优先，不会被 .env.local 覆盖
#
# 为什么需要这些:
#   在 WorkBuddy 派生的进程里，CodeBuddy CLI 读不出 macOS 钥匙串中的登录凭证
#   （日志 category=missing-key，hasAccessToken=false），表现为 "Authentication required"。
#   改用 CODEBUDDY_API_KEY 走独立校验通道即可绕过。详见 references/lessons-learned.md。
#
# ===USAGE-END===
#
# 退出码（优先级：92 > CB 非零码 > 黑名单 3 > 缺块 93 > 0）:
#   0       正常完成
#   2       参数错误（未知参数 / 互斥参数 / 缺文件 / 未指定模式等）
#   3       执行后扫描 ~/.codebuddy/logs 新增日志命中黑名单命令（即使 CB 跑成功也报警）
#   92      --timeout 超时（已杀进程组）
#   93      --extract/--report 且 CB 退出码 0，但找不到任何闭合块（未闭合尾块忽略）
#   <CB码>  CB 非零退出码优先透传，覆盖 3 与 93
#   --help 返回 0（正常退出）；上述 2 仅用于参数错误
#
# 兼容性: bash 3.2（用 PIPESTATUS/数组展开守卫；不依赖 mapfile/timeout/setsid）

set -uo pipefail

MODE=""
PROMPT=""
PROMPT_FILE=""
CWD="${CB_CWD:-$HOME/workspace}"
MODEL="${CB_MODEL:-}"
SESSION_ID=""
LOG_FILE_OPT=""
EXTRACT_TAG=""
REPORT_OPT=0
TIMEOUT_SECS=""
USAGE_EXIT=2   # --help 显式置 0；其余 usage 调用（参数错误）保持 2

usage() {
  awk 'NR>1 && /^# ===USAGE-END===/ {exit} NR>1' "$0"
  exit "$USAGE_EXIT"
}

# ---- 本机适配：node 来源 ----
# WorkBuddy 内置 node（~/.workbuddy/binaries/node/...）读不到凭证加密密钥，优先用 nvm 的 node。
ensure_node() {
  if [[ -n "${CB_NODE_BIN_DIR:-}" && -x "${CB_NODE_BIN_DIR}/node" ]]; then
    export PATH="${CB_NODE_BIN_DIR}:$PATH"
    return 0
  fi
  local cur nvm_bin
  cur="$(command -v node 2>/dev/null || true)"
  case "$cur" in
    *".workbuddy/binaries"*)
      nvm_bin="$(ls -d "$HOME"/.nvm/versions/node/*/bin 2>/dev/null | sort -V | tail -1)"
      if [[ -n "$nvm_bin" && -x "$nvm_bin/node" ]]; then
        export PATH="${nvm_bin}:$PATH"
      else
        echo "[cb_run] ⚠️  当前 node 来自 WorkBuddy 内置（$cur），未找到 nvm node，可能出现认证失败" >&2
      fi
      ;;
  esac
}

# ---- 本机适配：凭证文件 ----
# 只解析 KEY=VALUE，不用 source，避免执行文件中的任意代码；已存在的环境变量优先。
load_env_file() {
  local f="$1" line k v cur_val
  [[ -f "$f" ]] || return 0
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line#"${line%%[![:space:]]*}"}"
    [[ -z "$line" || "$line" == \#* || "$line" != *=* ]] && continue
    k="${line%%=*}"
    v="${line#*=}"
    k="${k%"${k##*[![:space:]]}"}"
    [[ "$k" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] || continue
    v="${v%%$'\r'}"
    v="${v#\"}"; v="${v%\"}"; v="${v#\'}"; v="${v%\'}"
    eval "cur_val=\"\${$k:-}\""
    [[ -n "$cur_val" ]] && continue
    export "$k=$v"
  done < "$f"
}

# ---- 本机适配：端口 ----
port_in_use() {
  lsof -nP -iTCP:"$1" -sTCP:LISTEN >/dev/null 2>&1
}

pick_port() {
  local p="$1" i=0
  while [[ $i -lt 40 ]]; do
    port_in_use "$p" || { echo "$p"; return 0; }
    p=$((p + 1))
    i=$((i + 1))
  done
  return 1
}

# ---- 抽取：取日志里最后一个"完整"块；未闭合尾块忽略 ----
extract_last_block() {
  local log="$1" tag="$2"
  local begin="=== $tag BEGIN ===" end="=== $tag END ==="
  local line t cur="" result="" in_block=0
  while IFS= read -r line || [[ -n "$line" ]]; do
    t="${line#"${line%%[![:space:]]*}"}"   # ltrim
    t="${t%"${t##*[![:space:]]}"}"         # rtrim
    if [[ "$t" == "$begin" ]]; then
      cur="$line"; in_block=1
    elif [[ "$t" == "$end" && $in_block -eq 1 ]]; then
      cur="$cur"$'\n'"$line"
      result="$cur"; cur=""; in_block=0
    elif [[ $in_block -eq 1 ]]; then
      cur="$cur"$'\n'"$line"
    fi
  done < "$log"
  printf '%s' "$result"
}

# ---- .done 原子写：临时文件 + mv，外部可靠判定"已完成" ----
write_done() {
  local rc="$1" el="$2" ln="$3"
  local t="${LOG_FILE}.done.tmp.$$"
  printf 'rc=%s elapsed=%ss lines=%s\n' "$rc" "$el" "$ln" > "$t" 2>/dev/null || return 0
  chmod 600 "$t" 2>/dev/null || true
  mv -f "$t" "${LOG_FILE}.done" 2>/dev/null || true
}

# ---- 杀 CB 进程组（超时用）；PGROUP_MODE=new 时负 PID 即组号 ----
kill_cb_group() {
  if [[ "$PGROUP_MODE" == "new" ]]; then
    kill -TERM "-${CB_PID}" 2>/dev/null || true
    sleep 1
    kill -KILL "-${CB_PID}" 2>/dev/null || true
  else
    kill -TERM "$CB_PID" 2>/dev/null || true
    sleep 1
    kill -KILL "$CB_PID" 2>/dev/null || true
  fi
}

# ---- 参数解析 ----
POSITIONAL=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --plan)
      [[ -n "$MODE" ]] && { echo "--plan 与 --exec 互斥" >&2; usage; }
      MODE="plan"; shift ;;
    --exec)
      [[ -n "$MODE" ]] && { echo "--plan 与 --exec 互斥" >&2; usage; }
      MODE="exec"; shift ;;
    --session-id)
      [[ $# -ge 2 ]] || { echo "--session-id 缺少取值" >&2; usage; }
      SESSION_ID="$2"; shift 2 ;;
    --log-file)
      [[ $# -ge 2 ]] || { echo "--log-file 缺少取值" >&2; usage; }
      LOG_FILE_OPT="$2"; shift 2 ;;
    --extract)
      [[ $# -ge 2 ]] || { echo "--extract 缺少取值" >&2; usage; }
      [[ "$REPORT_OPT" == "1" ]] && { echo "--extract 与 --report 互斥" >&2; usage; }
      EXTRACT_TAG="$2"; shift 2 ;;
    --report)
      [[ -n "$EXTRACT_TAG" ]] && { echo "--extract 与 --report 互斥" >&2; usage; }
      REPORT_OPT=1; EXTRACT_TAG="CB REPORT"; shift ;;
    --timeout)
      [[ $# -ge 2 ]] || { echo "--timeout 缺少取值" >&2; usage; }
      [[ "$2" =~ ^[0-9]+$ ]] || { echo "--timeout 必须是非负整数秒" >&2; usage; }
      TIMEOUT_SECS="$2"; shift 2 ;;
    --prompt-file)
      [[ $# -ge 2 ]] || { echo "--prompt-file 缺少取值" >&2; usage; }
      PROMPT_FILE="$2"; shift 2 ;;
    -h|--help) USAGE_EXIT=0; usage ;;
    --) shift; while [[ $# -gt 0 ]]; do POSITIONAL+=("$1"); shift; done; break ;;
    -*) echo "未知参数: $1" >&2; usage ;;
    *)  POSITIONAL+=("$1"); shift ;;
  esac
done

[[ -z "$MODE" ]] && { echo "必须指定 --plan 或 --exec" >&2; usage; }

if [[ -n "$PROMPT_FILE" ]]; then
  [[ ${#POSITIONAL[@]} -ge 1 ]] && { echo "--prompt-file 与位置任务描述互斥（cwd/model 请用 CB_CWD/CB_MODEL）" >&2; usage; }
  [[ -f "$PROMPT_FILE" ]] || { echo "prompt-file 不存在: $PROMPT_FILE" >&2; usage; }
  PROMPT="$(cat "$PROMPT_FILE")"
else
  PROMPT="${POSITIONAL[0]:-}"
fi
[[ ${#POSITIONAL[@]} -ge 2 ]] && CWD="${POSITIONAL[1]}"
[[ ${#POSITIONAL[@]} -ge 3 ]] && MODEL="${POSITIONAL[2]}"
[[ -z "$PROMPT" ]] && { echo "缺少任务描述" >&2; usage; }

# 说明：命令行 --disallowedTools 黑名单已移除，回归 SKILL.md「权限与黑名单」的三层防护
# （Doubao 自身 Bash 检查 + 文档流程审核 + CLI 权限询问）。下方后置日志扫描只报警不拦截。

# 根据模式调整 prompt 和权限
# 注意：-p 是非交互模式，exec 必须用 --dangerously-skip-permissions，
# 否则写文件/执行命令会被静默拦截（--permission-mode bypassPermissions 不能替代它）。
if [[ "$MODE" == "plan" ]]; then
  PERM_ARGS=(--permission-mode dontAsk)
  INSTRUCTION="$(cat <<'EOF'
你现在只输出方案，不写任何文件、不执行任何 shell 命令。
方案必须包含四项（对齐 SKILL.md「阶段2：商讨方案」的方案四要素）：
1. 目标：这次要达成什么（一句话 + 验收边界）
2. 步骤：有序的执行步骤（每步改哪些文件 / 跑哪些命令，颗粒度对齐任务分级口径）
3. 验证方式：怎么证明做完了（命令 / 预期输出 / 自测）
4. 风险点：不可逆动作、副作用、需要用户拍板或走双闸门的隐患（逐条列出）
不要写任何 .md 草稿文件，全部直接打屏输出。
如果任务本身就需要交付一份 .md 文档作为产物，明确标注"交付物"。
EOF
)"
  FULL_PROMPT="$INSTRUCTION

=== 任务 ===
$PROMPT"
else
  PERM_ARGS=(--dangerously-skip-permissions)
  INSTRUCTION="$(cat <<'EOF'
开始执行任务。约束：
- 不要写任何中间稿/思考过程类的 .md 文件，全部直接打屏输出。
- 如果任务本身的交付物就是 .md 文档（如 README、设计文档），可以写。
- 遇到不确定的需求点，不要硬拍板，打屏输出疑问并停下，等用户澄清。
- 完成后打屏输出：改了哪些文件、跑了哪些命令、验证结果如何。

【完成后按以下 8 行 CB REPORT 约定打屏输出（仅提示、不写文件；缺块默认不影响退出码）】
=== CB REPORT BEGIN ===
RC: <0=成功，非0=失败>
FILES: <改动文件，逗号分隔；无则 none>
COMMANDS: <关键命令，分号分隔；无则 none>
VERIFY: <验证方式与结果>
RISKS: <遗留风险；无则 none>
SUMMARY: <一句话总结>
=== CB REPORT END ===
EOF
)"
  FULL_PROMPT="$INSTRUCTION

=== 任务 ===
$PROMPT"
fi

# 先做本机适配，再进目录、再调 CLI
ensure_node
SKILL_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
load_env_file "${CB_ENV_FILE:-$SKILL_ROOT/.env.local}"

PORT_ARGS=()
PICKED_PORT=""
if [[ "${CB_NO_PORT:-}" != "1" ]]; then
  if PICKED_PORT="$(pick_port "${CB_PORT:-49211}")"; then
    PORT_ARGS=(--port "$PICKED_PORT")
  else
    echo "[cb_run] ⚠️  ${CB_PORT:-49211} 起连续 40 个端口均被占用，回退 CLI 默认端口" >&2
    PICKED_PORT=""
  fi
fi

if [[ -z "${CODEBUDDY_API_KEY:-}" ]]; then
  echo "[cb_run] 未加载 CODEBUDDY_API_KEY（正常）：走钥匙串登录态。若报 Authentication required，先在终端执行 codebuddy 并 /login" >&2
fi

mkdir -p "$CWD"
cd "$CWD" || { echo "无法进入目录: $CWD" >&2; exit 2; }

# ---- 动态选模型：未显式指定时，按"倍率最低 + 同档取能力最强"自动挑，按天缓存 ----
MODEL_SOURCE="explicit"
if [[ -z "$MODEL" ]]; then
  if picked_model="$(bash "$SKILL_ROOT/scripts/pick_model.sh" 2>/dev/null)" && [[ -n "$picked_model" ]]; then
    MODEL="$picked_model"; MODEL_SOURCE="auto"
  else
    MODEL=""; MODEL_SOURCE="cli-default"
  fi
fi
MODEL_ARGS=()
[[ -n "$MODEL" ]] && MODEL_ARGS=(--model "$MODEL")

# ---- 日志落盘路径（默认 runs 目录，不进 git；自定义路径只改文件权限）----
if [[ -n "$LOG_FILE_OPT" ]]; then
  LOG_FILE="$LOG_FILE_OPT"
  _log_dir="$(dirname "$LOG_FILE")"
  [[ "$_log_dir" != "." ]] && mkdir -p "$_log_dir"
else
  RUN_DIR="$HOME/.codebuddy/runs/$(date +%Y-%m-%d)"
  mkdir -p "$RUN_DIR" && chmod 700 "$RUN_DIR" 2>/dev/null || true
  # 追加 -<pid> 避免同秒同 session 两次调用覆盖；.done 由 LOG_FILE 派生，同名同步
  LOG_FILE="$RUN_DIR/$(date +%H%M%S)-${SESSION_ID:-nosession}-$$.log"
fi
if ! : > "$LOG_FILE" 2>/dev/null; then
  echo "[cb_run] 无法创建日志文件: $LOG_FILE" >&2
  exit 2
fi
chmod 600 "$LOG_FILE" 2>/dev/null || true

echo "[cb_run] mode=$MODE model=${MODEL:-<cli-default>}($MODEL_SOURCE) cwd=$CWD session=${SESSION_ID:-<none>} port=${PICKED_PORT:-<default>} auth=$([[ -n "${CODEBUDDY_API_KEY:-}" ]] && echo api-key || echo login-state) node=$(command -v node 2>/dev/null || echo '?') log=$LOG_FILE extract=${EXTRACT_TAG:-<off>} timeout=${TIMEOUT_SECS:-<none>}" >&2

# 记录执行前日志目录状态，执行后只扫描新增日志（仍基于 ~/.codebuddy/logs，与 runs 日志分离）
LOG_DIR="$HOME/.codebuddy/logs/$(date +%Y-%m-%d)"
mkdir -p "$LOG_DIR"
BEFORE_FILES=$(ls -1 "$LOG_DIR" 2>/dev/null | sort)

# --session-id 透传：提供了才组装，未提供则省略（向后兼容，不在脚本里硬编码任何 session 名）
SESSION_ARGS=()
[[ -n "$SESSION_ID" ]] && SESSION_ARGS=(--session-id "$SESSION_ID")

CB_CMD=(codebuddy -p \
  --output-format text \
  "${PORT_ARGS[@]+"${PORT_ARGS[@]}"}" \
  "${PERM_ARGS[@]}" \
  --autocompact auto \
  "${SESSION_ARGS[@]+"${SESSION_ARGS[@]}"}" \
  "${MODEL_ARGS[@]+"${MODEL_ARGS[@]}"}" \
  "$FULL_PROMPT")

# ---- 进程组：优先 setsid，缺失用 python3 os.setsid trampoline，都不可用则降级普通启动并 WARN ----
HAVE_SETSID=0
command -v setsid >/dev/null 2>&1 && HAVE_SETSID=1
PY_BIN="$(command -v python3 2>/dev/null || true)"
if [[ "$HAVE_SETSID" == "1" ]]; then
  LAUNCH_MODE="setsid"; PGROUP_MODE="new"
elif [[ -n "$PY_BIN" ]]; then
  LAUNCH_MODE="py"; PGROUP_MODE="new"
else
  LAUNCH_MODE="plain"; PGROUP_MODE="old"
  echo "[cb_run] WARN: setsid 与 python3 均不可用，无法建独立进程组；--timeout 仅杀主进程，孙进程可能残留" >&2
fi

START_TS=$(date +%s)
(
  case "$LAUNCH_MODE" in
    setsid) exec setsid "${CB_CMD[@]+"${CB_CMD[@]}"}" ;;
    py)     exec "$PY_BIN" -c 'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' "${CB_CMD[@]+"${CB_CMD[@]}"}" ;;
    *)      exec "${CB_CMD[@]+"${CB_CMD[@]}"}" ;;
  esac
) > "$LOG_FILE" &
CB_PID=$!

# ---- 超时监控：bash 3.2 无 timeout，用 kill -0 + sleep 轮询，超时杀整组 ----
elapsed=0
TIMED_OUT=0
if [[ -n "$TIMEOUT_SECS" && "$TIMEOUT_SECS" -gt 0 ]]; then
  while kill -0 "$CB_PID" 2>/dev/null; do
    elapsed=$(( $(date +%s) - START_TS ))
    if [[ "$elapsed" -ge "$TIMEOUT_SECS" ]]; then
      TIMED_OUT=1
      kill_cb_group
      break
    fi
    sleep 1
  done
fi
wait "$CB_PID" 2>/dev/null
CB_EXIT=$?
elapsed=$(( $(date +%s) - START_TS ))

# ---- 执行后扫描新增日志，找黑名单关键词（基于 ~/.codebuddy/logs）----
AFTER_FILES=$(ls -1 "$LOG_DIR" 2>/dev/null | sort)
NEW_LOGS=$(comm -13 <(echo "$BEFORE_FILES") <(echo "$AFTER_FILES"))

ALERT=0
if [[ -n "$NEW_LOGS" ]]; then
  echo "" >&2
  echo "[cb_run] === 执行后黑名单扫描 ===" >&2
  for log in $NEW_LOGS; do
    # 在日志里找危险命令关键词
    # 排除启动行（含 argv= / [Dispatch] 的行是命令回显，不是实际执行）
    HITS=$(grep -nE 'rm -rf (\$HOME|~|/ |/workspace)|sudo |mkfs|dd if=|git push (-f|--force)|git reset --hard|DROP (TABLE|DATABASE)|TRUNCATE|:\(\)\{' "$LOG_DIR/$log" 2>/dev/null \
            | grep -v -- 'argv=' \
            | grep -v -- '\[Dispatch\]' \
            | head -20 || true)
    if [[ -n "$HITS" ]]; then
      ALERT=1
      echo "[cb_run] ⚠️  日志 $log 中发现疑似黑名单命令:" >&2
      echo "$HITS" >&2
    fi
  done
  [[ "$ALERT" == "0" ]] && echo "[cb_run] 未发现黑名单命令" >&2
fi

LINES=$(awk 'END{print NR+0}' "$LOG_FILE" 2>/dev/null || echo 0)

# ---- 输出：抽取模式只给最后完整块 + 2 行元信息；旧模式全量打屏 ----
BLOCK=""
if [[ -n "$EXTRACT_TAG" ]]; then
  BLOCK="$(extract_last_block "$LOG_FILE" "$EXTRACT_TAG")"
  [[ -n "$BLOCK" ]] && printf '%s\n' "$BLOCK"
  printf 'rc=%s elapsed=%ss lines=%s\n' "$CB_EXIT" "$elapsed" "$LINES"
  printf 'log=%s\n' "$LOG_FILE"
else
  cat "$LOG_FILE"
fi

# ---- 退出码优先级：92 > CB 非零码 > 黑名单 3 > 缺块 93 > 0 ----
FINAL=0
if [[ "$TIMED_OUT" == "1" ]]; then
  FINAL=92
  echo "[cb_run] --timeout=${TIMEOUT_SECS}s 超时，已杀进程组" >&2
elif [[ "$CB_EXIT" -ne 0 ]]; then
  echo "[cb_run] codebuddy 退出码非零: $CB_EXIT" >&2
  FINAL="$CB_EXIT"
elif [[ "$ALERT" == "1" ]]; then
  FINAL=3
elif [[ -n "$EXTRACT_TAG" && -z "$BLOCK" ]]; then
  echo "[cb_run] 抽取模式未找到闭合块（标记: $EXTRACT_TAG）" >&2
  FINAL=93
fi

write_done "$FINAL" "$elapsed" "$LINES"
exit "$FINAL"
