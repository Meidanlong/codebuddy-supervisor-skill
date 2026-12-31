#!/usr/bin/env bash
# 生成本机配置 local/local-settings.conf：拷模板 + 自动探测本机 CLI 路径并写入
#
# 用法:
#   bash scripts/init-local-settings.sh                     # 首次生成；已存在则只提示
#   bash scripts/init-local-settings.sh --force             # 覆盖重生成
#   bash scripts/init-local-settings.sh --platform claude   # 指定平台（默认 codebuddy）
#
# 只写与平台默认值不同的项；探测到的路径是提示不是束缚，可手改 <ID>_BIN。
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="$ROOT/assets/local-settings.template.conf"
TARGET="$ROOT/local/local-settings.conf"
PLATFORM="${PLATFORM:-codebuddy}"
FORCE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --force) FORCE=1; shift ;;
    --platform) PLATFORM="${2:-}"; shift 2 ;;
    --platform=*) PLATFORM="${1#*=}"; shift ;;
    -h|--help) sed -n '2,12p' "$0"; exit 0 ;;
    *) printf '未知参数: %s\n' "$1" >&2; exit 1 ;;
  esac
done

case "$PLATFORM" in
  ''|*[!a-z0-9-]*) printf '非法平台名: %s\n' "$PLATFORM" >&2; exit 1 ;;
esac
[ -f "$TEMPLATE" ] || { printf '模板不存在: %s\n' "$TEMPLATE" >&2; exit 1; }

PFX="$(printf '%s' "$PLATFORM" | tr '[:lower:]-' '[:upper:]_')"
BIN_VAR="${PFX}_BIN"

if [ -e "$TARGET" ] && [ "$FORCE" -eq 0 ]; then
  printf '已存在: %s（--force 覆盖）\n' "$TARGET"
  exit 0
fi

mkdir -p "$ROOT/local" || exit 1
cp "$TEMPLATE" "$TARGET" || exit 1

# 自动探测本机 CLI：找到就写成绝对路径，找不到就提示手填
RESOLVED="$(bash "$ROOT/scripts/resolve-command.sh" --name "$PLATFORM" 2>/dev/null)" || RESOLVED=""
if [ -n "$RESOLVED" ]; then
  {
    printf '\n# 以下由 scripts/init-local-settings.sh 自动探测写入（本机绝对路径，不进仓库）\n'
    printf '%s=%s\n' "$BIN_VAR" "$RESOLVED"
  } >> "$TARGET"
  printf '已生成: %s\n%s=%s\n' "$TARGET" "$BIN_VAR" "$RESOLVED"
else
  printf '已生成: %s\n未探测到 %s 的 CLI，可手填 %s=<路径>\n' "$TARGET" "$PLATFORM" "$BIN_VAR"
fi
