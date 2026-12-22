#!/usr/bin/env bash
# OpenViking 异步记忆沉淀：后台调用 `ov add-memory`，不阻塞 Router 主进程。
# 兼容 macOS 自带 bash 3.2；UTF-8。
# 用法：
#   scripts/ov_memory_async.sh "<digest>"
#   printf '%s\n' "<digest>" | scripts/ov_memory_async.sh
# 环境变量：
#   OV_BIN             指定 ov 可执行文件路径（默认优先 PATH，找不到则用绝对路径）
#   OV_MEMORY_DRY_RUN  设为 1 时只写日志、返回 queued，不真正调用 ov（用于验证）
set -u

TEXT=""
if [ "$#" -gt 0 ]; then
  TEXT="$1"
elif [ ! -t 0 ]; then
  TEXT="$(cat)"
fi

# 空内容（含纯空白）直接跳过
if [ -z "$(printf '%s' "$TEXT" | tr -d '[:space:]')" ]; then
  echo "skipped"
  exit 0
fi

LOG_DIR="$HOME/.openviking/logs"
LOG_FILE="$LOG_DIR/router-memory.log"
mkdir -p "$LOG_DIR" 2>/dev/null || true

if [ "${OV_MEMORY_DRY_RUN:-0}" = "1" ]; then
  printf '[%s] dry-run: would queue memory (%s chars)\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" "${#TEXT}" >> "$LOG_FILE" 2>/dev/null || true
  echo "queued"
  exit 0
fi

DEFAULT_OV="/Users/meidanlong/.nvm/versions/node/v22.22.0/bin/ov"
OV_BIN="${OV_BIN:-}"
if [ -z "$OV_BIN" ]; then
  if command -v ov >/dev/null 2>&1; then
    OV_BIN="$(command -v ov)"
  else
    OV_BIN="$DEFAULT_OV"
  fi
fi

# 后台异步执行：脱离终端，输出追加日志，立即返回不等待
# 直接以参数传递 "$TEXT"，不拼接命令、不使用 eval，避免引号/特殊字符注入
(
  nohup "$OV_BIN" add-memory "$TEXT" >> "$LOG_FILE" 2>&1 &
) >/dev/null 2>&1

echo "queued"
exit 0
