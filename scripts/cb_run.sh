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
#                        有块时：超 40 行截断，输出前 40 行 + 1 行标注（标注行不计入 40），
#                        标注形如 "…[已截断：原 N 行，仅显示前 40；完整内容见 log=<路径>]"。
#                        缺块时：不判 93，退化为日志尾 40 行 + 提示行，退出码沿用 CB 的。
#   --timeout <秒>        超过 N 秒杀进程组并返回 92；0/省略表示不限时。
#   --prompt-file <文件>  从文件读取任务描述（支持中文多行）；
#                        与位置任务描述互斥（此时 cwd/model 用 CB_CWD/CB_MODEL 传）。
#   --verdict             判决输出模式（显式开启；默认关闭=旧行为）：改用 --output-format json，
#                        stdout 给判决摘要（第 1 行始终是 model=/rate=，所有模式通用）：
#                          第 1 行 model=<id> rate=<x0.00|?>
#                          第 2 行 RC=<code> ELAPSED=<秒> TURNS=<num_turns> FILES=<改动文件数>
#                          第 3 行 MODEL=<id> rate=<x0.00|?> FALLBACK=<none|ratelimit|unavailable>
#                          其次 git status --short 改动清单（≤20 行）
#                          再次验证结论行（从 result 提取，≤5 行）
#                          失败（rc≠0 或 is_error=true）时追加失败摘要（尾 40 行）
#                          末行 LOG=<日志路径>
#                        FILES=<worktree> 表示 --worktree 场景（改动不在原目录，不统计）。
#                        解析失败（非 JSON/超时/模型异常）回退打屏日志尾 40 行，退出码按原逻辑。
#                        与 --extract/--report 互斥。
#   --name <名>           发射后不管：透传 --bg --name，派发即返回（成功 exit 0）；
#                        stdout 首行 BG=<名> LOG=<日志路径>；跳过判决/超时/.done/黑名单扫描；
#                        进度用 `codebuddy ps` 查询。派发本身失败时透传 CB 退出码。
#   --worktree <名>       透传 -w：git worktree 隔离；可与 --name 组合。
#
# 日志（默认）:
#   ~/.codebuddy/runs/<YYYY-MM-DD>/<HHMMSS>-<session|nosession>.log
#   目录 700、文件 600；不进任何 git。旧调用仍在 stdout 看到全量输出，同时多一份日志。
#   --extract/--report 时 stdout 只给最后一个完整块 + 两行元信息：
#     第 1 行 rc=<CB退出码> elapsed=<秒> lines=<行数>
#     第 2 行 log=<日志绝对路径>
#   完成后原子写 <日志>.done（rc/elapsed/lines；--verdict 时含 turns），供外部阻塞等待/判定，替代轮询 stdout。
#   CB 的 stderr 同步落盘为 <日志>.err（终端仍实时可见）；429/限流等错误通常在这里。
#   日志可能含敏感信息，不自动清理；定期手动清理（见 README）。
#
# 默认值:
#   cwd   = ~/workspace
#   model = 每次任务开始动态解析本机账号模型目录（~/.codebuddy/local_storage/entry_*.info），
#           取倍率最低一档（x0.00 免费优先），同倍率按 isDefault → 上下文大 → 支持工具调用排序；
#           不读隔日缓存（.cache/model 只写当日记录、不参与选型）；取不到时不传 --model。
#           同一任务多批次复用首行解析结果：后续批次传 CB_MODEL_ID/CB_RATE，不重复解析。
#           显式指定：CB_MODEL 环境变量 / 位置参数第 3 个（用户点名优先）。
#   限流/不可用：stderr 命中「使用量已超出频率限制」/^429 → RETRY=1 backoff=30s 同模型重试一次；
#           仍限流或 400 not allowed → FALLBACK=glm-5.3-flash reason=ratelimit|unavailable 重试一次。
#           退避秒数可用 CB_BACKOFF_SECS 覆盖（测试置 0，生产默认 30）。
#
# 本机适配（脚本自动处理，通常不用管）:
#   CB_ENV_FILE      凭证文件路径，默认 <skill根>/.env.local（已被 .gitignore 忽略）
#   CB_NO_PORT=1     不传 --port，回到上游原始行为（默认派发统一 --port 0，由 CLI 自动分配空闲端口）
#   CB_NODE_BIN_DIR  指定 node 的 bin 目录，默认自动优先用 nvm 最新版
#   CB_TOOLS         工具白名单：未设=注入 --tools "Read,Write,Edit,Grep,Glob,Bash"（省轮次）；
#                    =default 不加该参数（全量工具，旧行为）；其他值原样透传
#   CB_FORK=1        与 --session-id 同时使用时追加 --resume --fork-session：
#                    从该 session 分叉出一个新 session 继续跑，原 session 保持不动
#                    （适用于「前序探索很重、后续要多路互斥写」的场景——各路从同一探索成果分叉，
#                    互不污染；两个 flag 均已确认 CLI 支持，实测见 references/lessons-learned.md）；
#                    未设或未给 --session-id 时行为不变。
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
#   93      --extract 且 CB 退出码 0，但找不到任何闭合块（未闭合尾块忽略）；
#           --report 缺块不判 93，退化为日志尾 40 行 + 提示行，退出码沿用 CB 的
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
VERDICT_OPT=0
BG_NAME=""
WORKTREE=""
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
        echo "[cb_run] ⚠️  当前 node 来自 WorkBuddy 内置（${cur}），未找到 nvm node，可能出现认证失败" >&2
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

# ---- .done 原子写：临时文件 + mv，外部可靠判定"已完成"；--verdict 时附 turns ----
write_done() {
  local rc="$1" el="$2" ln="$3" tn="${4:-}"
  local t="${LOG_FILE}.done.tmp.$$"
  if [[ -n "$tn" ]]; then
    printf 'rc=%s elapsed=%ss lines=%s turns=%s\n' "$rc" "$el" "$ln" "$tn" > "$t" 2>/dev/null || return 0
  else
    printf 'rc=%s elapsed=%ss lines=%s\n' "$rc" "$el" "$ln" > "$t" 2>/dev/null || return 0
  fi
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
      [[ "$REPORT_OPT" == "1" || "$VERDICT_OPT" == "1" ]] && { echo "--verdict 与 --extract/--report 互斥" >&2; usage; }
      EXTRACT_TAG="$2"; shift 2 ;;
    --report)
      [[ -n "$EXTRACT_TAG" || "$VERDICT_OPT" == "1" ]] && { echo "--verdict 与 --extract/--report 互斥" >&2; usage; }
      REPORT_OPT=1; EXTRACT_TAG="CB REPORT"; shift ;;
    --verdict)
      [[ -n "$EXTRACT_TAG" ]] && { echo "--verdict 与 --extract/--report 互斥" >&2; usage; }
      VERDICT_OPT=1; shift ;;
    --name)
      [[ $# -ge 2 ]] || { echo "--name 缺少取值" >&2; usage; }
      BG_NAME="$2"; shift 2 ;;
    --worktree)
      [[ $# -ge 2 ]] || { echo "--worktree 缺少取值" >&2; usage; }
      WORKTREE="$2"; shift 2 ;;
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
PORT_DESC="auto"   # --port 0 由 CLI 自动分配空闲端口，无需本机探测
if [[ "${CB_NO_PORT:-}" != "1" ]]; then
  PORT_ARGS=(--port 0)
else
  PORT_DESC="<off>"
fi

if [[ -z "${CODEBUDDY_API_KEY:-}" ]]; then
  echo "[cb_run] 未加载 CODEBUDDY_API_KEY（正常）：走钥匙串登录态。若报 Authentication required，先在终端执行 codebuddy 并 /login" >&2
fi

mkdir -p "$CWD"
cd "$CWD" || { echo "无法进入目录: $CWD" >&2; exit 2; }

# ---- 模型：每次任务开始动态解析最低倍率档；不读隔日缓存；多批次可复用首行解析结果 ----
MODEL_SOURCE="explicit"
RATE="?"
if [[ -n "${CB_MODEL_ID:-}" ]]; then
  # 同一任务内后续批次复用首行 model=/rate=，不重复解析
  MODEL="$CB_MODEL_ID"; RATE="${CB_RATE:-?}"; MODEL_SOURCE="reuse"
elif [[ -z "$MODEL" ]]; then
  if picked_info="$(bash "$SKILL_ROOT/scripts/pick_model.sh" --info 2>/dev/null)" && [[ -n "$picked_info" ]]; then
    MODEL="${picked_info%% *}"; RATE="${picked_info#*rate=}"; MODEL_SOURCE="auto"
  else
    MODEL=""; RATE="?"; MODEL_SOURCE="cli-default"
  fi
fi
MODEL_ARGS=()
[[ -n "$MODEL" ]] && MODEL_ARGS=(--model "$MODEL")
# 派发首行：本次模型（所有输出模式统一，后续 FALLBACK 会另起一行说明切换）
printf 'model=%s rate=%s\n' "${MODEL:-<cli-default>}" "${RATE:-?}"

# ---- 工具白名单：默认注入 6 个（省轮次）；CB_TOOLS=default 不加参数（旧行为）；其他值透传 ----
TOOLS_DESC="<default-6>"
TOOLS_ARGS=()
case "${CB_TOOLS:-}" in
  default) TOOLS_DESC="<off>" ;;
  "")      TOOLS_ARGS=(--tools "Read,Write,Edit,Grep,Glob,Bash") ;;
  *)       TOOLS_ARGS=(--tools "$CB_TOOLS"); TOOLS_DESC="$CB_TOOLS" ;;
esac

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

# CB_FORK=1 + --session-id → 分叉：--resume 续该 session、--fork-session 落到新 session id，
# 原 session 历史不被污染（CLI --help 已确认两 flag 存在）；两者缺一则不加（旧行为）
FORK_ARGS=()
FORK_DESC="<off>"
if [[ "${CB_FORK:-}" == "1" && -n "$SESSION_ID" ]]; then
  FORK_ARGS=(--resume --fork-session)
  FORK_DESC="resume+fork"
fi

echo "[cb_run] mode=$MODE model=${MODEL:-<cli-default>}($MODEL_SOURCE) cwd=$CWD session=${SESSION_ID:-<none>} fork=$FORK_DESC port=$PORT_DESC auth=$([[ -n "${CODEBUDDY_API_KEY:-}" ]] && echo api-key || echo login-state) node=$(command -v node 2>/dev/null || echo '?') log=$LOG_FILE extract=${EXTRACT_TAG:-<off>} verdict=$([[ "$VERDICT_OPT" == "1" ]] && echo on || echo off) tools=$TOOLS_DESC bg=${BG_NAME:-<none>} wt=${WORKTREE:-<none>} timeout=${TIMEOUT_SECS:-<none>}" >&2

# 记录执行前日志目录状态，执行后只扫描新增日志（仍基于 ~/.codebuddy/logs，与 runs 日志分离）
LOG_DIR="$HOME/.codebuddy/logs/$(date +%Y-%m-%d)"
mkdir -p "$LOG_DIR"
BEFORE_FILES=$(ls -1 "$LOG_DIR" 2>/dev/null | sort)

# --session-id 透传：提供了才组装，未提供则省略（向后兼容，不在脚本里硬编码任何 session 名）
SESSION_ARGS=()
[[ -n "$SESSION_ID" ]] && SESSION_ARGS=(--session-id "$SESSION_ID")

# --worktree / --bg+--name 透传：提供了才组装
WORKTREE_ARGS=()
[[ -n "$WORKTREE" ]] && WORKTREE_ARGS=(--worktree "$WORKTREE")
BG_ARGS=()
[[ -n "$BG_NAME" ]] && BG_ARGS=(--bg --name "$BG_NAME")

# 输出格式：--verdict（且非 --bg）用 json 供判决解析，否则 text（旧行为）
OUT_FMT_ARGS=(--output-format text)
[[ "$VERDICT_OPT" == "1" && -z "$BG_NAME" ]] && OUT_FMT_ARGS=(--output-format json)

assemble_cb_cmd() {
  CB_CMD=(codebuddy -p \
    "${OUT_FMT_ARGS[@]}" \
    "${PORT_ARGS[@]+"${PORT_ARGS[@]}"}" \
    "${PERM_ARGS[@]}" \
    --autocompact auto \
    "${SESSION_ARGS[@]+"${SESSION_ARGS[@]}"}" \
    "${FORK_ARGS[@]+"${FORK_ARGS[@]}"}" \
    "${MODEL_ARGS[@]+"${MODEL_ARGS[@]}"}" \
    "${TOOLS_ARGS[@]+"${TOOLS_ARGS[@]}"}" \
    "${WORKTREE_ARGS[@]+"${WORKTREE_ARGS[@]}"}" \
    "${BG_ARGS[@]+"${BG_ARGS[@]}"}" \
    "$FULL_PROMPT")
}
assemble_cb_cmd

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

# ---- 单次派发（含超时监控）；重试时复用同一日志路径，覆盖为最后一次尝试 ----
launch_once() {
  : > "$LOG_FILE" 2>/dev/null || true
  : > "$LOG_FILE.err" 2>/dev/null || true
  START_TS=$(date +%s)
  (
    case "$LAUNCH_MODE" in
      setsid) exec setsid "${CB_CMD[@]+"${CB_CMD[@]}"}" ;;
      py)     exec "$PY_BIN" -c 'import os,sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' "${CB_CMD[@]+"${CB_CMD[@]}"}" ;;
      *)      exec "${CB_CMD[@]+"${CB_CMD[@]}"}" ;;
    esac
  ) > "$LOG_FILE" 2> >(tee "$LOG_FILE.err" >&2) &
  CB_PID=$!
  chmod 600 "$LOG_FILE.err" 2>/dev/null || true

  elapsed=0; TIMED_OUT=0
  # bash 3.2 无 timeout，用 kill -0 + sleep 轮询，超时杀整组；--bg 发射后不管，跳过
  if [[ -n "$TIMEOUT_SECS" && "$TIMEOUT_SECS" -gt 0 && -z "$BG_NAME" ]]; then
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
}

# 限流/不可用判定：stderr 优先，stderr 无内容才扫日志；只认真实文案，裸 429 子串会误伤 UUID
rate_limited() {
  if [[ -s "$LOG_FILE.err" ]]; then
    grep -qE '使用量已超出频率限制|^429 您的使用量' "$LOG_FILE.err" 2>/dev/null
  else
    grep -qE '使用量已超出频率限制|^429 您的使用量' "$LOG_FILE" 2>/dev/null
  fi
}
model_unavailable() {
  if [[ -s "$LOG_FILE.err" ]]; then
    grep -qE '400 .*not allowed|model \[[^]]+\] is not allowed' "$LOG_FILE.err" 2>/dev/null
  else
    grep -qE '400 .*not allowed|model \[[^]]+\] is not allowed' "$LOG_FILE" 2>/dev/null
  fi
}

launch_once

# ---- 限流/不可用自动处置：退避重试同模型一次 → 仍限流/不可用切 glm 兜底重试一次 ----
FALLBACK_REASON=""
RETRY_EXHAUSTED=0
if [[ -z "$BG_NAME" ]]; then
  if rate_limited; then
    printf 'RETRY=1 backoff=%ss\n' "${CB_BACKOFF_SECS:-30}"
    sleep "${CB_BACKOFF_SECS:-30}"
    launch_once
  fi
  if rate_limited || model_unavailable; then
    if model_unavailable && ! rate_limited; then FALLBACK_REASON="unavailable"; else FALLBACK_REASON="ratelimit"; fi
    printf 'FALLBACK=glm-5.3-flash reason=%s\n' "$FALLBACK_REASON"
    MODEL="glm-5.3-flash"; RATE="x0.08"; MODEL_SOURCE="fallback"
    MODEL_ARGS=(--model "$MODEL")
    assemble_cb_cmd
    launch_once
  fi
  if rate_limited || model_unavailable; then RETRY_EXHAUSTED=1; fi
fi

# ---- --name 发射后不管：派发即返回，不等待会话结果 ----
if [[ -n "$BG_NAME" ]]; then
  if [[ "$CB_EXIT" -ne 0 ]]; then
    echo "[cb_run] --bg 派发失败（退出码 ${CB_EXIT}），派发输出如下:" >&2
    cat "$LOG_FILE" >&2
    exit "$CB_EXIT"
  fi
  printf 'BG=%s LOG=%s\n' "$BG_NAME" "$LOG_FILE"
  echo "[cb_run] 已后台派发（发射后不管）；进度查询: codebuddy ps" >&2
  exit 0
fi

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

# ---- 抽取：取日志里最后一个完整块（--extract/--report 用；--verdict 不走此路径）----
BLOCK=""
[[ -n "$EXTRACT_TAG" ]] && BLOCK="$(extract_last_block "$LOG_FILE" "$EXTRACT_TAG")"

# ---- 退出码优先级：92 > CB 非零码 > 黑名单 3 > 缺块 93 > 0 ----
FINAL=0
if [[ "$TIMED_OUT" == "1" ]]; then
  FINAL=92
  echo "[cb_run] --timeout=${TIMEOUT_SECS}s 超时，已杀进程组" >&2
elif [[ "$CB_EXIT" -ne 0 ]]; then
  echo "[cb_run] codebuddy 退出码非零: $CB_EXIT" >&2
  FINAL="$CB_EXIT"
elif [[ "$RETRY_EXHAUSTED" == "1" ]]; then
  # 限流/不可用重试与兜底都失败（429 场景 CLI 自身仍返回 0，必须显式判失败）
  echo "[cb_run] 限流/不可用退避与兜底均失败" >&2
  FINAL=1
elif [[ "$ALERT" == "1" ]]; then
  FINAL=3
elif [[ -n "$EXTRACT_TAG" && -z "$BLOCK" ]]; then
  if [[ "$REPORT_OPT" == "1" ]]; then
    # --report 缺块退化为日志尾 40 行，不判 93（沿用 CB 自己的退出码，下方输出侧处理）
    :
  else
    # --extract 显式指定了标记却没找到：保持严格语义，报 93
    echo "[cb_run] 抽取模式未找到闭合块（标记: ${EXTRACT_TAG}）" >&2
    FINAL=93
  fi
fi

# ---- 输出：--verdict 判决摘要；--extract/--report 块+元信息；旧模式全量打屏 ----
if [[ "$VERDICT_OPT" == "1" ]]; then
  # FILES：worktree 场景改动不在原目录，按裁定标注 <worktree>，不做路径解析；
  # git 仓库用 git status --short；非 git 目录回退为「本次运行期间被修改的文件」
  FILES_VAL=0
  FILES_LIST=""
  if [[ -n "$WORKTREE" ]]; then
    FILES_VAL="<worktree>"
  elif git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    _full_list="$(git status --short 2>/dev/null || true)"
    if [[ -n "$_full_list" ]]; then
      FILES_VAL="$(printf '%s\n' "$_full_list" | awk 'END{print NR}')"
      FILES_LIST="$(printf '%s\n' "$_full_list" | head -20)"
    fi
  else
    # 非 git 目录：以脚本启动时间戳为界；取不到标 n/a，不写 0 冒充
    FILES_VAL="n/a"
    if _stamp="$(mktemp "${TMPDIR:-/tmp}/cb_run_stamp.XXXXXX" 2>/dev/null)" \
       && touch -t "$(date -r "$START_TS" +%Y%m%d%H%M.%S)" "$_stamp" 2>/dev/null \
       && _full_list="$(find . -newer "$_stamp" -type f \
            -not -path './.codebuddy/*' -not -path './.git/*' \
            -not -name '*.log' -not -name '*.err' -not -name '*.log.done' \
            2>/dev/null)"; then
      if [[ -n "$_full_list" ]]; then
        FILES_VAL="$(printf '%s\n' "$_full_list" | awk 'END{print NR}')"
        FILES_LIST="$(printf '%s\n' "$_full_list" | head -20)"
      else
        FILES_VAL=0
      fi
      rm -f "$_stamp" 2>/dev/null || true
    fi
  fi

  # 解析 json：取 result/is_error/num_turns；任何异常都按解析失败回退（打屏日志尾 40 行）
  PARSE_FAIL=0
  IS_ERROR=0
  NUM_TURNS=""
  RESULT_TEXT=""
  if [[ -n "$PY_BIN" ]]; then
    parsed="$(python3 - "$LOG_FILE" <<'PYEOF'
import json, sys
try:
    txt = open(sys.argv[1], encoding="utf-8", errors="replace").read()
except Exception:
    print("PARSE_FAIL"); raise SystemExit

def pick(items):
    for it in reversed(items):
        if isinstance(it, dict) and it.get("type") == "result":
            return it
    for it in reversed(items):
        if isinstance(it, dict):
            return it
    return None

d = None
for cand in (txt,
             txt[txt.find("{"):txt.rfind("}")+1] if txt.find("{") >= 0 else "",
             txt[txt.find("["):txt.rfind("]")+1] if txt.find("[") >= 0 else ""):
    if not cand:
        continue
    try:
        j = json.loads(cand)
    except Exception:
        continue
    if isinstance(j, dict):
        d = j; break
    if isinstance(j, list):
        d = pick(j)
        if isinstance(d, dict):
            break

if not isinstance(d, dict) or ("result" not in d and "is_error" not in d):
    print("PARSE_FAIL"); raise SystemExit
res = d.get("result")
if not isinstance(res, str):
    res = "" if res is None else str(res)
ie = 1 if d.get("is_error") else 0
nt = d.get("num_turns")
sys.stdout.write("FIELDS|%d|%s\n" % (ie, "" if nt is None else nt))
sys.stdout.write(res)
PYEOF
)" || PARSE_FAIL=1
    first="$(printf '%s\n' "$parsed" | sed -n '1p')"
    if [[ -z "$parsed" || "$first" == "PARSE_FAIL" ]]; then
      PARSE_FAIL=1
    else
      IS_ERROR="${first#FIELDS|}"; IS_ERROR="${IS_ERROR%%|*}"
      _nt="${first#*|}"; NUM_TURNS="${_nt#*|}"
      RESULT_TEXT="$(printf '%s\n' "$parsed" | sed -n '2,$p')"
    fi
  else
    PARSE_FAIL=1
  fi

  # 复用上面定义的 rate_limited()：stderr 优先、只认真实限流文案（裸 429 子串会误伤 UUID）
  RATE_LIMITED=0
  rate_limited && RATE_LIMITED=1

  if [[ "$PARSE_FAIL" == "1" ]]; then
    echo "[cb_run] verdict 解析失败（非 JSON/超时/模型异常），回退日志尾 40 行" >&2
    tail -40 "$LOG_FILE"
    if [[ -s "$LOG_FILE.err" ]]; then
      echo "---- stderr 尾 40 行 ----"
      tail -40 "$LOG_FILE.err"
    fi
    if [[ "$RATE_LIMITED" == "1" ]]; then
      echo "HINT=限流（已按口径退避重试/兜底）"
    fi
    printf 'LOG=%s\n' "$LOG_FILE"
  else
    printf 'RC=%s ELAPSED=%s TURNS=%s FILES=%s%s\n' "$FINAL" "$elapsed" "${NUM_TURNS:-?}" "$FILES_VAL" "$([[ "$RATE_LIMITED" == "1" ]] && echo " HINT=限流（已退避重试/兜底）")"
    printf 'MODEL=%s rate=%s FALLBACK=%s\n' "${MODEL:-<cli-default>}" "${RATE:-?}" "${FALLBACK_REASON:-none}"
    [[ -n "$FILES_LIST" ]] && printf '%s\n' "$FILES_LIST"
    if [[ -n "$RESULT_TEXT" ]]; then
      printf '%s\n' "$RESULT_TEXT" | grep -E '通过|失败|(^|[^A-Za-z])OK([^A-Za-z]|$)|Ran [0-9]+ tests?' | cut -c1-200 | head -5 || true
    fi
    if [[ "$FINAL" -ne 0 || "$IS_ERROR" == "1" ]]; then
      echo "---- 失败摘要（尾 40 行）----"
      if [[ -n "$RESULT_TEXT" ]]; then
        printf '%s\n' "$RESULT_TEXT" | tail -40
      else
        tail -40 "$LOG_FILE"
      fi
    fi
    printf 'LOG=%s\n' "$LOG_FILE"
  fi
elif [[ -n "$EXTRACT_TAG" ]]; then
  if [[ -z "$BLOCK" && "$REPORT_OPT" == "1" ]]; then
    # --report 缺块退化：日志尾 40 行 + 提示行（退出码沿用 CB 自己的）
    printf '…[未检测到 CB REPORT 块，以下为日志尾部 40 行；完整内容见 log=%s]\n' "$LOG_FILE"
    tail -40 "$LOG_FILE"
  elif [[ -n "$BLOCK" ]]; then
    if [[ "$REPORT_OPT" == "1" ]]; then
      # --report：40 行硬上限；--extract 自定义标记保持全量旧行为
      block_lines="$(printf '%s\n' "$BLOCK" | awk 'END{print NR}')"
      if [[ "$block_lines" -gt 40 ]]; then
        printf '%s\n' "$BLOCK" | head -40
        printf '…[已截断：原 %s 行，仅显示前 40；完整内容见 log=%s]\n' "$block_lines" "$LOG_FILE"
      else
        printf '%s\n' "$BLOCK"
      fi
    else
      printf '%s\n' "$BLOCK"
    fi
  fi
  printf 'rc=%s elapsed=%ss lines=%s\n' "$CB_EXIT" "$elapsed" "$LINES"
  printf 'log=%s\n' "$LOG_FILE"
else
  cat "$LOG_FILE"
fi

# ---- .done：--verdict 时附带 turns，其余保持原三字段格式 ----
write_done "$FINAL" "$elapsed" "$LINES" "${NUM_TURNS:-}"
exit "$FINAL"
