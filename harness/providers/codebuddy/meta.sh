# codebuddy provider 实现，供 harness/h.sh source

h_info() {
  printf 'id=codebuddy\n'
  printf 'bin=%s\n' "$(command -v codebuddy)"
  printf 'version=%s\n' "$(codebuddy --version)"
}

h_run() {
  local prompt_file="" model="" session="" out="" err="" extra=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --prompt-file) prompt_file="${2:-}"; shift 2 ;;
      --model)       model="${2:-}"; shift 2 ;;
      --session)     session="${2:-}"; shift 2 ;;
      --out)         out="${2:-}"; shift 2 ;;
      --err)         err="${2:-}"; shift 2 ;;
      --extra)       extra="${2:-}"; shift 2 ;;
      *) printf '未知参数: %s\n' "$1" >&2; return 1 ;;
    esac
  done
  local v
  for v in "$prompt_file" "$model" "$session" "$out" "$err"; do
    [ -n "$v" ] || { printf 'run 缺少必选参数 --prompt-file / --model / --session / --out / --err\n' >&2; return 1; }
  done
  [ -f "$prompt_file" ] || { printf 'prompt 文件不存在: %s\n' "$prompt_file" >&2; return 1; }

  local done_file="${out%/*}/task.done"
  local -a extra_args=()
  [ -n "$extra" ] && read -r -a extra_args <<< "$extra"
  codebuddy -p "$(cat "$prompt_file")" --model "$model" --port 0 --autocompact auto \
    --dangerously-skip-permissions --output-format text --session-id "$session" \
    ${extra_args[@]+"${extra_args[@]}"} >"$out" 2>"$err"
  rc=$?
  printf 'rc=%s\n' "$rc" >"$done_file"
  return "$rc"
}

h_model() {
  local dir
  dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  bash "$dir/model.sh" "$@"
}

h_session_file() {
  local session=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --session) session="${2:-}"; shift 2 ;;
      *) printf '未知参数: %s\n' "$1" >&2; return 1 ;;
    esac
  done
  [ -n "$session" ] || { printf '缺少 --session\n' >&2; return 1; }
  local slug="${PWD#/}"
  slug="${slug//\//-}"
  printf '%s\n' "$HOME/.codebuddy/projects/$slug/$session.jsonl"
}

h_ps() {
  codebuddy ps
}

h_kill() {
  [ $# -ge 1 ] || { printf '缺少会话 id\n' >&2; return 1; }
  codebuddy kill "$1"
}

h_compact() {
  printf 'codebuddy 由 --autocompact 自动压缩，无需手动触发\n'
}
