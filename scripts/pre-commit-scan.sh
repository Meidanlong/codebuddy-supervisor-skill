#!/usr/bin/env bash
# 敏感信息扫描：真实 token 形态 / 内网域名 / 绝对 home 路径
# 命中即打印文件:行 并以非 0 退出；仓库自身必须扫过
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT" || exit 1

TOKEN_RE='(sk-[A-Za-z0-9]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9-]{20,})'
DOMAIN_RE='([A-Za-z0-9-]+\.(internal|corp|team|local|lan|woa\.com|tencent\.com)|(10|192\.168)\.[0-9]+\.[0-9]+(\.[0-9]+)?|172\.(1[6-9]|2[0-9]|3[01])\.[0-9]+\.[0-9]+)'
HOME_RE='/(Users|home)/[A-Za-z0-9._-]+'
COMBINED="$TOKEN_RE|$DOMAIN_RE|$HOME_RE"

HITS=0
scan_file() {
  local f="$1" name lineno content
  while IFS=: read -r name lineno content; do
    [ -n "${lineno:-}" ] || continue
    HITS=$((HITS + 1))
    printf '%s:%s:%s\n' "$name" "$lineno" "$(printf '%s' "$content" | cut -c1-200)"
  done < <(grep -nHIE "$COMBINED" -- "$f" 2>/dev/null || true)
}

if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  while IFS= read -r -d '' f; do
    scan_file "$f"
  done < <(git ls-files -z --cached --others --exclude-standard)
else
  while IFS= read -r -d '' f; do
    scan_file "$f"
  done < <(find . -type f -not -path './.git/*' -not -path './.harness-supervisor/*' -not -path './local/*' -print0)
fi

if [ "$HITS" -gt 0 ]; then
  printf '敏感信息扫描命中 %s 处\n' "$HITS" >&2
  exit 1
fi
printf '敏感信息扫描通过\n'
