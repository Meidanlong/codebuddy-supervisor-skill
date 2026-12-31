#!/usr/bin/env bash
# 本机 experience sink 模板（不参与运行）
# 使用方法：复制到 local/experience-sinks/<id>/experience-sink.sh，
# 在 local/local-settings.conf 设置 EXPERIENCE_SINK=<id>。
# 仓库只保留此模板，具体实现与数据都留在 gitignored 的 local/。

sink_info() {
  printf 'current=local-files\n'
  printf 'dir=%s/local/experience\n' "$ROOT"
  printf 'pattern=%s/local/experience/YYYYMMDD-HHMMSS-<slug>.md\n' "$ROOT"
}

sink_add() {
  local title="" scene="" judge="" how="" counter="" tag=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --title)   title="${2:-}"; shift 2 ;;
      --scene)   scene="${2:-}"; shift 2 ;;
      --judge)   judge="${2:-}"; shift 2 ;;
      --how)     how="${2:-}"; shift 2 ;;
      --counter) counter="${2:-}"; shift 2 ;;
      --tag)     tag="${2:-}"; shift 2 ;;
      *) printf '未知参数: %s\n' "$1" >&2; return 1 ;;
    esac
  done
  local missing=""
  [ -n "$title" ]   || missing="$missing --title"
  [ -n "$scene" ]   || missing="$missing --scene"
  [ -n "$judge" ]   || missing="$missing --judge"
  [ -n "$how" ]     || missing="$missing --how"
  [ -n "$counter" ] || missing="$missing --counter"
  if [ -n "$missing" ]; then
    printf 'experience add 缺少必填参数:%s\n' "$missing" >&2
    return 1
  fi
  local slug
  slug="$(printf '%s' "$title" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9-' '-' | sed 's/^-*//; s/-*$//')"
  [ -n "$slug" ] || slug="item"
  local dir="$ROOT/local/experience"
  mkdir -p "$dir" || return 1
  local path="$dir/$(date +%Y%m%d-%H%M%S)-$slug.md"
  {
    printf '# %s\n\n' "$title"
    printf '## 触发场景\n%s\n\n' "$scene"
    printf '## 判据\n%s\n\n' "$judge"
    printf '## 做法\n%s\n\n' "$how"
    printf '## 反例\n%s\n\n' "$counter"
    printf 'tag: %s\n' "${tag:-无}"
  } >"$path" || return 1
  printf '%s\n' "$path"
}

# 可选：实现 sink_find 后支持 `bash harness.sh experience find --query <词> [--limit N]`
sink_find() {
  local query="" limit=10
  while [ $# -gt 0 ]; do
    case "$1" in
      --query) query="${2:-}"; shift 2 ;;
      --limit) limit="${2:-}"; shift 2 ;;
      *) printf '未知参数: %s\n' "$1" >&2; return 1 ;;
    esac
  done
  [ -n "$query" ] || { printf 'find 缺少 --query <关键词>\n' >&2; return 1; }
  grep -Ril --include='*.md' -- "$query" "$ROOT/local/experience" 2>/dev/null | head -n "$limit"
}
