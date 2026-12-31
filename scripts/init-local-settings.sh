#!/usr/bin/env bash
# 生成 local/local-settings.conf 初版（来自 assets/local-settings.template.conf）
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TEMPLATE="$ROOT/assets/local-settings.template.conf"
TARGET="$ROOT/local/local-settings.conf"
[ -f "$TEMPLATE" ] || { printf '模板不存在: %s\n' "$TEMPLATE" >&2; exit 1; }

if [ -e "$TARGET" ] && [ "${1:-}" != "--force" ]; then
  printf '已存在: %s（--force 覆盖）\n' "$TARGET"
  exit 0
fi
mkdir -p "$ROOT/local" || exit 1
cp "$TEMPLATE" "$TARGET" || exit 1
printf '已生成: %s\n' "$TARGET"
