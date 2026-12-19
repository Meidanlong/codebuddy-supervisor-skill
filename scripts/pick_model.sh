#!/usr/bin/env bash
# pick_model.sh — 实时白名单（唯一候选集）+ 倍率排序
#
# 候选链唯一来源：`codebuddy --help` 中 `--model <model>` 行的
#   `Currently supported: ( ... )` 括号内逗号分隔的模型 id。
#   取不到实时列表 → 输出空、退出码 1（调用方退回 CLI 默认），
#   禁止回退到本地缓存模型名。
# 倍率：仍读 ~/.codebuddy/local_storage/entry_*.info，但只用于排序、
#   不参与过滤：有倍率按倍率升序在前，无倍率按白名单原顺序殿后（rate=?）。
#
# 用法:
#   pick_model.sh             # 输出首档模型 id
#   pick_model.sh --info      # 输出 "<id> rate=x0.00"（无倍率时 rate=?）
#   pick_model.sh --list      # 按上述规则输出候选链，每行 "id rate=x?.??|?"
#   pick_model.sh --refresh   # 兼容旧调用；语义同默认（每次实时解析）
#
# ===USAGE-END===

set -uo pipefail

LOCAL_STORAGE="${CB_LOCAL_STORAGE_DIR:-$HOME/.codebuddy/local_storage}"
VERBOSE=0
INFO=0
LIST=0
for a in "$@"; do
  case "$a" in
    --verbose) VERBOSE=1 ;;
    --info)    INFO=1 ;;
    --list)    LIST=1 ;;
    --refresh) : ;;   # 兼容旧调用：默认行为已是每次实时解析
  esac
done

# ---- 1. 实时白名单（唯一候选集）----
HELP_OUT="$(codebuddy --help 2>/dev/null || true)"
WHITELIST_RAW="$(printf '%s\n' "$HELP_OUT" | grep -m1 -- '--model' | sed -n 's/.*Currently supported: *(\([^)]*\)).*/\1/p' || true)"
[[ -n "$WHITELIST_RAW" ]] || {
  [[ "$VERBOSE" == "1" ]] && echo "[pick_model] 实时白名单取不到（codebuddy --help 无 Currently supported）" >&2
  exit 1
}

# ---- 2. 倍率表（entry_*.info，仅排序用；读不到不阻断）----
RATE_FILE="$(mktemp)"; LIST_TMP="$(mktemp)"
trap 'rm -f "$RATE_FILE" "$LIST_TMP"' EXIT
if [[ -d "$LOCAL_STORAGE" ]]; then
node -e '
const fs = require("fs");
const path = require("path");
const dir = process.argv[1];
const rate = (m) => {
  const hit = String(m.credits ?? "").match(/([0-9]+(?:\.[0-9]+)?)/);
  return hit ? parseFloat(hit[1]) : NaN;
};
const found = new Map();
let files = [];
try { files = fs.readdirSync(dir).filter((f) => /^entry_.*\.info$/.test(f)); } catch (e) { process.exit(0); }
for (const f of files) {
  let data;
  try { data = JSON.parse(fs.readFileSync(path.join(dir, f), "utf8")); } catch (e) { continue; }
  (function walk(o) {
    if (!o || typeof o !== "object") return;
    if (Array.isArray(o)) { o.forEach(walk); return; }
    if (Array.isArray(o.models)) {
      for (const m of o.models) {
        if (m && typeof m.id === "string" && m.id && !found.has(m.id)) found.set(m.id, rate(m));
      }
    }
    for (const v of Object.values(o)) walk(v);
  })(data);
}
for (const [id, r] of found) {
  if (Number.isFinite(r)) process.stdout.write(id + "\t" + r + "\n");
}
' "$LOCAL_STORAGE" > "$RATE_FILE" 2>/dev/null || true
fi

# ---- 3. 组装候选链：有倍率升序在前（同倍率按白名单原顺序），无倍率按白名单原顺序殿后 ----
IDX=0
while IFS= read -r id; do
  id="$(printf '%s' "$id" | awk '{$1=$1;print}')"
  [[ -z "$id" ]] && continue
  r="$(awk -F'\t' -v id="$id" '$1==id{print $2; exit}' "$RATE_FILE" 2>/dev/null || true)"
  if [[ -n "$r" ]]; then
    printf '%s\t%s\t%s\n' "$r" "$IDX" "$id" >> "$LIST_TMP"
  else
    printf '999999\t%s\t%s\t?\n' "$IDX" "$id" >> "$LIST_TMP"
  fi
  IDX=$((IDX + 1))
done <<< "$(printf '%s\n' "$WHITELIST_RAW" | tr ',' '\n' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | grep -v '^$' || true)"

[[ -s "$LIST_TMP" ]] || exit 1

# ---- 4. 输出 ----
OUT=""
while IFS=$'\t' read -r r idx id miss; do
  [[ -z "$id" ]] && continue
  if [[ -n "${miss:-}" ]]; then
    OUT+="${id} rate=?"$'\n'
  else
    OUT+="${id} rate=$(printf 'x%.2f' "$r")"$'\n'
  fi
done <<< "$(sort -t$'\t' -k1,1g -k2,2n "$LIST_TMP")"

[[ -n "$OUT" ]] || exit 1

if [[ "$LIST" == "1" ]]; then
  printf '%s' "$OUT"
  exit 0
fi

FIRST_ID="$(printf '%s' "$OUT" | head -1 | awk '{print $1}')"
FIRST_RATE="$(printf '%s' "$OUT" | head -1 | awk '{print $2}' | sed 's/^rate=//')"
[[ -n "$FIRST_ID" ]] || exit 1
if [[ "$INFO" == "1" ]]; then
  printf '%s rate=%s\n' "$FIRST_ID" "${FIRST_RATE:-?}"
else
  printf '%s\n' "$FIRST_ID"
fi
