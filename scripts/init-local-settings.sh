#!/usr/bin/env bash
# 初始化本机 HNS 配置：生成 local/local-settings.conf 初版并写入平台/CLI 信息。
# 平台选择、命令调研由 Agent 在本机探测后传入，脚本不预设任何平台、不询问用户。
#
# 用法:
#   bash scripts/init-local-settings.sh --platform <id> [--cli <命令名>] [--experience-sink <id>] [--force]
# 前置:
#   local/platforms/<id>/platform.sh 已按 assets/platform-example.sh 创建（本机维护，不提交）
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="$ROOT/assets/local-settings.template.conf"
TARGET="$ROOT/local/local-settings.conf"
PLATFORM="" CLI_NAME="" SINK="" FORCE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1; shift ;;
    --platform) PLATFORM="${2:-}"; shift 2 ;;
    --platform=*) PLATFORM="${1#*=}"; shift ;;
    --cli) CLI_NAME="${2:-}"; shift 2 ;;
    --cli=*) CLI_NAME="${1#*=}"; shift ;;
    --experience-sink) SINK="${2:-}"; shift 2 ;;
    --experience-sink=*) SINK="${1#*=}"; shift ;;
    -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
    *) printf '未知参数: %s\n' "$1" >&2; exit 1 ;;
  esac
done

[ -n "$PLATFORM" ] || { printf '缺少 --platform <id>：由初始化探测本机 harness 后传入，脚本不预设平台\n' >&2; exit 1; }
case "$PLATFORM" in
  ''|*[!a-z0-9-]*) printf '非法平台名: %s\n' "$PLATFORM" >&2; exit 1 ;;
esac
[ -f "$ROOT/local/platforms/$PLATFORM/platform.sh" ] || {
  printf '未找到本机平台适配: %s\n请先按 assets/platform-example.sh 创建（本机维护，不提交仓库）\n' "$ROOT/local/platforms/$PLATFORM/platform.sh" >&2
  exit 1
}
if [ -n "$SINK" ]; then
  case "$SINK" in ''|*[!a-z0-9-]*) printf '非法 sink 名: %s\n' "$SINK" >&2; exit 1 ;; esac
  [ -f "$ROOT/local/experience-sinks/$SINK/experience-sink.sh" ] || {
    printf '未找到本机 experience sink: %s\n请先按 assets/experience-sink-example.sh 创建（本机维护，不提交仓库）\n' "$ROOT/local/experience-sinks/$SINK/experience-sink.sh" >&2
    exit 1
  }
fi
[ -f "$TEMPLATE" ] || { printf '模板不存在: %s\n' "$TEMPLATE" >&2; exit 1; }

PFX="$(printf '%s' "$PLATFORM" | tr '[:lower:]-' '[:upper:]_')"
BIN_VAR="${PFX}_BIN"
CLI_NAME="${CLI_NAME:-$PLATFORM}"

if [ -e "$TARGET" ] && [ "$FORCE" -eq 0 ]; then
  printf '已存在: %s（--force 覆盖）\n' "$TARGET"
  exit 0
fi

mkdir -p "$ROOT/local" || exit 1
cp "$TEMPLATE" "$TARGET" || exit 1

RESOLVED="$(bash "$ROOT/scripts/resolve-command.sh" --name "$CLI_NAME" 2>/dev/null)" || RESOLVED=""
{
  printf '\n# 以下由 scripts/init-local-settings.sh 按本机探测结果写入（不进仓库）\n'
  printf 'PLATFORM=%s\n' "$PLATFORM"
  if [ -n "$RESOLVED" ]; then
    printf '%s=%s\n' "$BIN_VAR" "$RESOLVED"
  else
    printf '# %s=<未探测到 CLI，可填命令名或绝对路径>\n' "$BIN_VAR"
  fi
  if [ -n "$SINK" ]; then
    printf 'EXPERIENCE_SINK=%s\n' "$SINK"
  fi
} >> "$TARGET"

printf '已生成: %s\nPLATFORM=%s\n' "$TARGET" "$PLATFORM"
if [ -n "$RESOLVED" ]; then printf '%s=%s\n' "$BIN_VAR" "$RESOLVED"; else printf '未探测到 %s 的 CLI，可手填 %s\n' "$CLI_NAME" "$BIN_VAR"; fi
