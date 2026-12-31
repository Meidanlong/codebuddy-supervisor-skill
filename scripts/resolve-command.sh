#!/usr/bin/env bash
# resolve-command.sh — 唯一职责：把一个命令名或路径解析成可直接执行的绝对路径
#
# 平台适配层只声明「命令叫什么、怎么运行」，不写死任何机器的安装位置；
# 装在哪由本脚本在本机自己找。解析顺序：
#   1. --hint 是可执行路径 → 直接用（本机配置已固化的情况）；路径失效则降级继续找
#   2. nvm 多版本共存时取版本号最大的（各种 nvm/n 版本管理器的常规布局）
#   3. PATH 里命中的
#   4. 常见安装位置（volta、bun、npm-global、asdf、~/.local/bin、~/bin、
#      /opt/homebrew/bin、/usr/local/bin、/opt/local/bin、$HARNESS_BIN_SEARCH_DIRS）
#
# 用法:
#   bash scripts/resolve-command.sh --name codebuddy
#   bash scripts/resolve-command.sh --name codebuddy --hint /path/to/codebuddy
#   bash scripts/resolve-command.sh --name codebuddy --hint stale/path   # 失效则自动重探
# 退出码: 0 找到（stdout 一行绝对路径）；2 找不到（stderr 说明原因）
# 环境变量: HARNESS_BIN_SEARCH_DIRS（冒号分隔的额外探测目录，可选）

set -u

NAME=""
HINT=""
QUIET=0

while [ $# -gt 0 ]; do
  case "$1" in
    --name) NAME="${2:-}"; shift 2 ;;
    --name=*) NAME="${1#*=}"; shift ;;
    --hint) HINT="${2:-}"; shift 2 ;;
    --hint=*) HINT="${1#*=}"; shift ;;
    --quiet) QUIET=1; shift ;;
    -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
    *) printf '未知参数: %s\n' "$1" >&2; exit 2 ;;
  esac
done

[ -n "$NAME" ] || NAME="${HINT:-}"
if [ -z "$NAME" ]; then
  printf '需要 --name 或 --hint\n' >&2
  exit 2
fi

say() { [ "$QUIET" = 1 ] || printf '%s\n' "$*" >&2; }
is_exec() { [ -f "$1" ] && [ -x "$1" ]; }

# 1. hint 是可执行路径
case "$HINT" in
  */*)
    if is_exec "$HINT"; then
      printf '%s\n' "$(cd "$(dirname "$HINT")" && pwd)/$(basename "$HINT")"
      exit 0
    fi
    say "本机配置里的路径不可用: ${HINT}，改为自动查找 ${NAME}"
    ;;
esac

BASE_NAME="${NAME##*/}"

# 2. nvm 布局：取版本号最大的
NVM_HITS=""
for v in "$HOME"/.nvm/versions/node/*/bin; do
  [ -x "$v/$BASE_NAME" ] && NVM_HITS="$NVM_HITS$v/$BASE_NAME
"
done
if [ -n "$NVM_HITS" ]; then
  PICKED="$(printf '%s' "$NVM_HITS" | sed '/^$/d' | sort -V | tail -1)"
  printf '%s\n' "$PICKED"
  exit 0
fi

# 3. PATH
if command -v "$BASE_NAME" >/dev/null 2>&1; then
  printf '%s\n' "$(command -v "$BASE_NAME")"
  exit 0
fi

# 4. 其它常见安装位置，按目录顺序命中即用
DIRS="$HOME/.volta/bin
$HOME/.bun/bin
$HOME/.npm-global/bin
$HOME/.asdf/shims
$HOME/.local/bin
$HOME/bin
/opt/homebrew/bin
/usr/local/bin
/opt/local/bin"
if [ -n "${HARNESS_BIN_SEARCH_DIRS:-}" ]; then
  _OLD_IFS="$IFS"
  IFS=:
  for d in $HARNESS_BIN_SEARCH_DIRS; do DIRS="$DIRS
$d"; done
  IFS="$_OLD_IFS"
fi

while IFS= read -r d; do
  [ -n "$d" ] || continue
  if [ -x "$d/$BASE_NAME" ]; then
    printf '%s\n' "$d/$BASE_NAME"
    exit 0
  fi
done <<EOF
$DIRS
EOF

printf '未找到命令: %s（PATH 与常见安装位置都没有）。可设 <ID>_BIN 指定路径，或把安装目录加进 HARNESS_BIN_SEARCH_DIRS\n' "$BASE_NAME" >&2
exit 2
