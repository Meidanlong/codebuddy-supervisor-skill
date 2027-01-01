#!/usr/bin/env bash
# 唯一入口：加载平台默认值 → local/local-settings.conf 覆盖 → 分发子命令
# 兼容 macOS bash 3.2：不用关联数组、不用大小写转换展开
set -u

export ROOT="$(cd "$(dirname "$0")" && pwd)"
LOCAL_SETTINGS="$ROOT/local/local-settings.conf"

# 平台由本机配置决定；环境变量 PLATFORM 可临时覆盖。仓库不内置任何平台实现。
PLATFORM_FORCE="${PLATFORM-}"
if [ -z "${PLATFORM-}" ] && [ -f "$LOCAL_SETTINGS" ]; then
  PLATFORM="$( set +u; . "$LOCAL_SETTINGS" >/dev/null 2>&1; printf '%s' "${PLATFORM-}" )"
fi
if [ -z "${PLATFORM-}" ]; then
  printf '未配置 PLATFORM：请先完成本机初始化（检测 harness、调研命令并写入 local/local-settings.conf）\n' >&2
  exit 2
fi
export PLATFORM

case "$PLATFORM" in
  ''|*[!a-z0-9-]*)
    printf '非法 PLATFORM: %s\n' "$PLATFORM" >&2
    exit 2
    ;;
esac
PFX="$(printf '%s' "$PLATFORM" | tr '[:lower:]-' '[:upper:]_')"

# 平台适配只从本机 local/platforms 加载，不随仓库提交
PLATFORM_SH="$ROOT/local/platforms/$PLATFORM/platform.sh"
if [ ! -f "$PLATFORM_SH" ]; then
  printf '未找到本机平台定义: %s（初始化时按 assets/platform-example.sh 创建，不提交仓库）\n' "$PLATFORM_SH" >&2
  exit 2
fi
# shellcheck disable=SC1090
source "$PLATFORM_SH"

CONTRACT_VARS="PLATFORM ${PFX}_BIN ${PFX}_RUN_TEMPLATE ${PFX}_MODEL_PICKER ${PFX}_MODEL_BLACKLIST ${PFX}_MODEL_FALLBACK ${PFX}_MODEL_LIMIT_TTL ${PFX}_PROCESS_MATCH ${PFX}_KILL_COMMAND EXPERIENCE_SINK"

snap_var() {
  eval "SNAP_$1=\"\${$1-}\""
}
for v in $CONTRACT_VARS; do
  snap_var "$v"
done

if [ -f "$LOCAL_SETTINGS" ]; then
  # shellcheck disable=SC1090
  source "$LOCAL_SETTINGS"
fi
if [ -n "$PLATFORM_FORCE" ]; then
  PLATFORM="$PLATFORM_FORCE"
  PFX="$(printf '%s' "$PLATFORM" | tr '[:lower:]-' '[:upper:]_')"
fi

# 命令解析：本机装在哪由脚本自己找，不要求本机配置里写死路径。
# 解析结果写回 <ID>_BIN 并导出，后续子命令、选档、kill 一律用这个绝对路径。
resolve_cli() {
  local bin_var="${PFX}_BIN" hint resolved
  eval "hint=\"\${$bin_var-}\""
  resolved="$(bash "$ROOT/scripts/resolve-command.sh" --name "$PLATFORM" --hint "$hint")" || resolved=""
  if [ -n "$resolved" ]; then
    eval "export $bin_var=\"\$resolved\""
  fi
}

OVERRIDES=""
for v in $CONTRACT_VARS; do
  eval "cur=\"\${$v-}\""
  eval "def=\"\${SNAP_$v-}\""
  if [ "$cur" != "$def" ]; then
    if [ -z "$OVERRIDES" ]; then
      OVERRIDES="$v"
    else
      OVERRIDES="$OVERRIDES,$v"
    fi
  fi
done

resolve_cli

usage() {
  cat <<'EOF'
用法: bash harness.sh <子命令> [参数]
子命令:
  info          打印 default / platform / overrides / bin 四行（bin 为本机解析出的 CLI 绝对路径）
  run           拼装并派发一次非交互任务（--prompt-file --session --out --err [--model] [--extra] [--dry-run]）
  model         输出当前可用最低单价档（有 picker 走 picker，否则兜底档）
  limit         记 / 查限额档：--model <档id> [--until <epoch>] 记一条，--list 看有效期
  session-file  输出会话落盘文件绝对路径（--session <id> [--project-root <path>]）
  ps            列出运行中的会话
  kill          终止指定会话 <id>
  compact       说明自动压缩机制
  experience    本机经验沉淀（add / info / find）
  result        只输出日志尾部 N 行（--out <file> [--lines 20]）
EOF
}

sh_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

check_cli() {
  local bin_var="${PFX}_BIN"
  eval "CLI_BIN=\"\${$bin_var-}\""
  if [ -z "$CLI_BIN" ] || ! command -v "$CLI_BIN" >/dev/null 2>&1; then
    printf '未找到 CLI: %s，可设置 %s 指定路径\n' "${CLI_BIN:-<未设置>}" "$bin_var" >&2
    return 2
  fi
  return 0
}

h_info() {
  check_cli || return $?
  printf 'default=none\n'
  printf 'platform=%s\n' "$PLATFORM"
  printf 'overrides=%s\n' "${OVERRIDES:-none}"
  printf 'bin=%s\n' "$CLI_BIN"
}

h_run() {
  local prompt_file="" model="" session="" out="" err="" extra="" dry_run=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --prompt-file) prompt_file="${2:-}"; shift 2 ;;
      --model)       model="${2:-}"; shift 2 ;;
      --session)     session="${2:-}"; shift 2 ;;
      --out)         out="${2:-}"; shift 2 ;;
      --err)         err="${2:-}"; shift 2 ;;
      --extra)       extra="${2:-}"; shift 2 ;;
      --dry-run)     dry_run=1; shift ;;
      *) printf '未知参数: %s\n' "$1" >&2; return 1 ;;
    esac
  done
  local v
  for v in "$prompt_file" "$session" "$out" "$err"; do
    if [ -z "$v" ]; then
      printf 'run 缺少必选参数 --prompt-file / --session / --out / --err\n' >&2
      return 1
    fi
  done
  [ -f "$prompt_file" ] || { printf 'prompt 文件不存在: %s\n' "$prompt_file" >&2; return 1; }

  if [ "$dry_run" -eq 0 ]; then
    check_cli || return $?
  else
    eval "CLI_BIN=\"\${${PFX}_BIN-}\""
  fi

  local tmpl_var="${PFX}_RUN_TEMPLATE"
  eval "cmd=\"\${$tmpl_var-}\""
  if [ -z "$cmd" ]; then
    printf '未设置 %s\n' "$tmpl_var" >&2
    return 2
  fi

  local prompt_text
  prompt_text="$(cat "$prompt_file")"
  cmd="${cmd//\{bin\}/$(sh_quote "$CLI_BIN")}"
  cmd="${cmd//\{prompt\}/$(sh_quote "$prompt_text")}"
  cmd="${cmd//\{session\}/$(sh_quote "$session")}"
  if [ -n "$model" ]; then
    cmd="${cmd//\{model\}/$(sh_quote "$model")}"
  else
    # 不传 model 时，{model} 所在的整段参数一并省略
    cmd="${cmd//--model \{model\}/}"
    cmd="${cmd//--model=\{model\}/}"
    cmd="${cmd//\{model\}/}"
  fi

  if [ -n "$extra" ]; then
    local -a extra_args=()
    read -r -a extra_args <<< "$extra"
    local a
    for a in "${extra_args[@]}"; do
      cmd="$cmd $(sh_quote "$a")"
    done
  fi

  if [ "$dry_run" -eq 1 ]; then
    printf '%s\n' "$cmd"
    return 0
  fi

  mkdir -p "$(dirname "$out")" "$(dirname "$err")" || return 1
  eval "$cmd" >"$out" 2>"$err"
  local rc=$?
  printf 'rc=%s\n' "$rc" > "$(dirname "$out")/task.done"
  return "$rc"
}

h_model() {
  local picker_var="${PFX}_MODEL_PICKER"
  local fallback_var="${PFX}_MODEL_FALLBACK"
  local blacklist_var="${PFX}_MODEL_BLACKLIST"
  eval "picker=\"\${$picker_var-}\""
  eval "fallback=\"\${$fallback_var-}\""
  eval "blacklist=\"\${$blacklist_var-}\""

  if [ -n "$picker" ]; then
    [ -f "$picker" ] || picker="$ROOT/$picker"
    if [ -f "$picker" ]; then
      local -a margs=()
      [ $# -gt 0 ] && margs=("$@")
      local has_exclude=0 a
      for a in "$@"; do
        case "$a" in --exclude|--exclude=*) has_exclude=1 ;; esac
      done
      if [ -n "$blacklist" ] && [ "$has_exclude" -eq 0 ]; then
        margs=(--exclude "$blacklist" ${margs[@]+"${margs[@]}"})
      fi
      local ttl_var="${PFX}_MODEL_LIMIT_TTL" limit_file_var="${PFX}_MODEL_LIMIT_FILE"
      local ttl_val limit_file_val
      eval "ttl_val=\"\${$ttl_var-}\""
      eval "limit_file_val=\"\${$limit_file_var-}\""
      ttl_val="${ttl_val:-1800}"
      [ -n "$limit_file_val" ] || limit_file_val="${CB_MODEL_LIMIT_FILE:-$ROOT/local/limited.tsv}"
      eval "export $ttl_var=\"\$ttl_val\""
      eval "export $limit_file_var=\"\$limit_file_val\""
      eval "export MODEL_LIMIT_TTL=\"\$ttl_val\""
      export MODEL_LIMIT_FILE="$limit_file_val"
      eval "export MODEL_BLACKLIST=\"\${$blacklist_var-}\""
      eval "export ${PFX}_BIN=\"\${${PFX}_BIN-}\""
      eval "export ${PFX}_MODEL_FALLBACK=\"\${${PFX}_MODEL_FALLBACK-}\""
      HNS_REPO_ROOT="$ROOT" bash "$picker" "${margs[@]+"${margs[@]}"}"
      return $?
    fi
    printf '未找到选档脚本: %s，使用兜底档\n' "$picker" >&2
  fi
  if [ -z "$fallback" ]; then
    printf '未找到选档脚本: %s，且未设置 %s；无法提供档位，不编造模型或倍率\n' "$picker" "$fallback_var" >&2
    return 1
  fi
  printf '%s\n' "$fallback"
  return 0
}

h_limit() {
  local model="" until="" do_list=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --model) model="${2:-}"; shift 2 ;;
      --until) until="${2:-}"; shift 2 ;;
      --list)  do_list=1; shift ;;
      *) printf '未知参数: %s\n' "$1" >&2; return 1 ;;
    esac
  done
  if [ -n "$until" ]; then
    case "$until" in
      ''|*[!0-9]*) printf -- '--until 需为正整数 epoch 秒\n' >&2; return 2 ;;
    esac
  fi
  local ttl_var="${PFX}_MODEL_LIMIT_TTL" ttl now limited
  eval "ttl=\"\${$ttl_var-}\""
  ttl="${ttl:-1800}"
  case "$ttl" in
    ''|*[!0-9]*) printf '%s 需为正整数秒\n' "$ttl_var" >&2; return 2 ;;
  esac
  now="$(date +%s)"
  local limit_file_var="${PFX}_MODEL_LIMIT_FILE"
  eval "limited=\"\${$limit_file_var-}\""
  [ -n "${limited:-}" ] || limited="${CB_MODEL_LIMIT_FILE:-$ROOT/local/limited.tsv}"

  # 与 model-picker.sh 同一套判定：有 until 就 until 与 now 比；无 until 用 ts+TTL
  local limit_awk='
function n(v) { return (v == "" ? 0 : v + 0) }
function eff(ts, until, now, ttl) {
  if (until > 0) return until > now
  return ts > 0 && (now - ts) < ttl
}
function left(ts, until, now, ttl) {
  if (until > 0) return until - now
  return ttl - (now - ts)
}
'

  if [ "$do_list" -eq 1 ]; then
    if [ ! -f "$limited" ]; then
      printf '无限额记录: %s\n' "$limited"
      return 0
    fi
    awk -F'\t' -v now="$now" -v ttl="$ttl" "$limit_awk"'
      /^[[:space:]]*#/ { print $0; next }
      NF == 0 { next }
      {
        ts = n($2); until = n($3)
        if (eff(ts, until, now, ttl)) printf "%s\teffective %ds left\n", $1, left(ts, until, now, ttl)
        else printf "%s\texpired\n", $1
      }' "$limited"
    return 0
  fi

  [ -n "$model" ] || { printf 'limit 缺少 --model <档id>，或加 --list 查看现有记录\n' >&2; return 1; }

  mkdir -p "$ROOT/local" || return 1
  local tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/hns-limit.XXXXXX")" || return 1
  if [ -f "$limited" ]; then
    awk -F'\t' -v id="$model" -v now="$now" -v ttl="$ttl" "$limit_awk"'
      /^[[:space:]]*#/ { print $0; next }
      NF == 0 { next }
      {
        ts = n($2); until = n($3)
        if ($1 == id) next
        if (eff(ts, until, now, ttl)) print $0
      }' "$limited" > "$tmp" || { rm -f "$tmp"; return 1; }
  else
    : > "$tmp" || return 1
  fi
  if [ -n "$until" ]; then
    printf '%s\t%s\t%s\n' "$model" "$now" "$until" >> "$tmp" || { rm -f "$tmp"; return 1; }
    mv "$tmp" "$limited" || return 1
    printf 'recorded %s\t%s\t%s（--until %ss 到期自动恢复）\n' "$model" "$now" "$until" "$until"
  else
    printf '%s\t%s\n' "$model" "$now" >> "$tmp" || { rm -f "$tmp"; return 1; }
    mv "$tmp" "$limited" || return 1
    printf 'recorded %s\t%s（TTL %ss 内不选它，过期自动恢复）\n' "$model" "$now" "$ttl"
  fi
}

h_session_file() {
  local session="" project_root=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --session)      session="${2:-}"; shift 2 ;;
      --project-root) project_root="${2:-}"; shift 2 ;;
      *) printf '未知参数: %s\n' "$1" >&2; return 1 ;;
    esac
  done
  [ -n "$session" ] || { printf '缺少 --session\n' >&2; return 1; }
  if [ -n "$project_root" ]; then
    [ -d "$project_root" ] || { printf '项目根不存在: %s\n' "$project_root" >&2; return 1; }
    project_root="$(cd "$project_root" && pwd)"
  else
    project_root="$(git rev-parse --show-toplevel 2>/dev/null)" || {
      printf '无法确定项目根：请传 --project-root 或在 git 仓库内运行\n' >&2
      return 1
    }
  fi
  if declare -F platform_session_file >/dev/null 2>&1; then
    platform_session_file "$session" "$project_root"
  else
    printf '当前平台未实现 platform_session_file 钩子\n' >&2
    return 1
  fi
}

h_ps() {
  local pat_var="${PFX}_PROCESS_MATCH"
  eval "pat=\"\${$pat_var-}\""
  [ -n "$pat" ] || { printf '未设置 %s\n' "$pat_var" >&2; return 1; }
  ps -eo pid,args | grep -F -- "$pat" | grep -v grep || true
}

h_kill() {
  [ $# -ge 1 ] || { printf '缺少会话 id\n' >&2; return 1; }
  check_cli || return $?
  local kill_var="${PFX}_KILL_COMMAND"
  eval "kill_cmd=\"\${$kill_var-}\""
  [ -n "$kill_cmd" ] || { printf '未设置 %s\n' "$kill_var" >&2; return 1; }
  kill_cmd="${kill_cmd//\{bin\}/$(sh_quote "$CLI_BIN")}"
  kill_cmd="${kill_cmd//\{session\}/$(sh_quote "$1")}"
  eval "$kill_cmd"
}

h_compact() {
  if declare -F platform_compact >/dev/null 2>&1; then
    platform_compact
  else
    printf '压缩由当前 harness 引擎自动处理，无需手动触发\n'
  fi
}

h_experience() {
  local sink_var="EXPERIENCE_SINK"
  eval "sink=\"\${$sink_var-}\""
  sink="${sink:-local-files}"
  local sink_sh="$ROOT/local/experience-sinks/$sink/experience-sink.sh"
  [ -f "$sink_sh" ] || { printf '未找到本机 experience sink: %s（按 assets/experience-sink-example.sh 在 local/experience-sinks/%s/ 创建，不提交仓库）\n' "$sink_sh" "$sink" >&2; return 2; }
  # shellcheck disable=SC1090
  source "$sink_sh"
  local sub="${1:-}"
  [ $# -gt 0 ] && shift
  case "$sub" in
    add)  sink_add "$@" ;;
    info) sink_info "$@" ;;
    find)
      if declare -F sink_find >/dev/null 2>&1; then
        sink_find "$@"
      else
        printf '当前 sink 不支持 find: %s\n' "$sink" >&2
        return 1
      fi
      ;;
    *) printf '未知 experience 子命令: %s\n' "$sub" >&2; usage; return 1 ;;
  esac
}

h_result() {
  local out="" lines=20
  while [ $# -gt 0 ]; do
    case "$1" in
      --out)   out="${2:-}"; shift 2 ;;
      --lines) lines="${2:-}"; shift 2 ;;
      *) printf '未知参数: %s\n' "$1" >&2; return 1 ;;
    esac
  done
  [ -n "$out" ] || { printf 'result 缺少 --out\n' >&2; return 1; }
  [ -f "$out" ] || { printf '文件不存在: %s\n' "$out" >&2; return 1; }
  case "$lines" in
    ''|*[!0-9]*) printf '--lines 需为正整数\n' >&2; return 1 ;;
  esac
  [ "$lines" -ge 1 ] || { printf '--lines 需为正整数\n' >&2; return 1; }
  tail -n "$lines" "$out"
}

CMD="${1:-}"
[ $# -gt 0 ] && shift
case "$CMD" in
  info)          h_info "$@" ;;
  run)           h_run "$@" ;;
  model)         h_model "$@" ;;
  limit)         h_limit "$@" ;;
  session-file)  h_session_file "$@" ;;
  ps)            h_ps "$@" ;;
  kill)          h_kill "$@" ;;
  compact)       h_compact "$@" ;;
  experience)    h_experience "$@" ;;
  result)        h_result "$@" ;;
  *)
    [ -n "$CMD" ] && printf '未知子命令: %s\n' "$CMD" >&2
    usage
    exit 1
    ;;
esac
exit $?
