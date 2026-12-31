#!/usr/bin/env bash
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ID_FILE="$ROOT/harness/current"
[ -f "$ID_FILE" ] || { printf 'harness/current 不存在\n' >&2; exit 2; }
ID="$(tr -d '[:space:]' < "$ID_FILE")"
[ -n "$ID" ] || { printf 'harness/current 为空\n' >&2; exit 2; }

PROV="$ROOT/harness/providers/$ID"
[ -d "$PROV" ] || { printf 'provider 目录不存在: %s\n' "$ID" >&2; exit 2; }
[ -f "$PROV/meta.sh" ] || { printf 'provider meta.sh 不存在: %s\n' "$ID" >&2; exit 2; }
# shellcheck disable=SC1091
source "$PROV/meta.sh"

CMD="${1:-}"
[ $# -gt 0 ] && shift
case "$CMD" in
  info|run|ps|kill|session-file|compact)
    "h_${CMD//-/_}" "$@"
    ;;
  model)
    if declare -F h_model >/dev/null 2>&1; then
      h_model "$@"
    else
      [ -f "$PROV/model.sh" ] || { printf 'model.sh 不存在: %s\n' "$ID" >&2; exit 2; }
      "$PROV/model.sh" "$@"
    fi
    ;;
  *)
    printf '未知子命令: %s\n' "$CMD" >&2
    exit 1
    ;;
esac
