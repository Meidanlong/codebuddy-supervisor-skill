#!/usr/bin/env bash
# pick_model.sh — 动态挑选当前账号下"性价比最高"的模型
#
# 用法:
#   pick_model.sh             # 每次都重新解析本机账号模型目录（不用任何缓存命中）
#   pick_model.sh --info      # 输出 "<id> rate=x0.00"（无倍率时 rate=?），供派发首行打屏
#   pick_model.sh --list      # 按倍率升序输出候选链，每行 "id rate=x.xx"（供逐级降级）
#   pick_model.sh --refresh   # 兼容旧调用；语义同默认（永远重新解析）
#   pick_model.sh --verbose   # 打印选型过程到 stderr
#
# 输出:
#   stdout = 模型 id（如 hy4flash-free）；--info 时为 "<id> rate=x0.00"；
#            --list 时为按倍率升序的候选链（每行 "id rate=x.xx"）
#   取不到时退出码 1、不输出任何内容 —— 调用方应省略 --model，让 CLI 用它自己的默认
#
# 数据源:
#   ~/.codebuddy/local_storage/entry_*.info（账号级模型目录，含每档倍率与能力）
#   该目录里同时存在多种 entry，只有部分含模型表，因此按 mtime 从新到旧逐个探测
#   不写死任何模型名：档位/命名随服务端调整，这里只做"按倍率取最优"的通用判断
#
# 选型规则:
#   1. 只保留倍率可解析的档位，取倍率最低的一档（x0.00 即免费档）
#   2. 同倍率内按：isDefault 优先 → 上下文窗口大者优先 → 支持工具调用者优先
#
# 缓存:
#   不再命中任何缓存（尤其隔日缓存不得跨任务复用）。<skill根>/.cache/model 仅作
#   当日解析结果的记录（日期 + 模型 + 倍率），供观测，不参与后续选型；可用
#   CB_MODEL_CACHE_DIR 改记录位置。同一任务多批次复用由派发方传 CB_MODEL_ID/CB_RATE 完成。
#
# ===USAGE-END===

set -uo pipefail

SKILL_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE_DIR="${CB_MODEL_CACHE_DIR:-$SKILL_ROOT/.cache}"
CACHE_FILE="$CACHE_DIR/model"
TODAY="$(date +%Y-%m-%d)"
LOCAL_STORAGE="${CB_LOCAL_STORAGE_DIR:-$HOME/.codebuddy/local_storage}"
VERBOSE=0
INFO=0
LIST=0
for a in "$@"; do
  case "$a" in
    --verbose) VERBOSE=1 ;;
    --info)    INFO=1 ;;
    --list)    LIST=1 ;;
    --refresh) : ;;   # 兼容旧调用：默认行为已是每次重新解析
  esac
done

mkdir -p "$CACHE_DIR" 2>/dev/null || true

[[ -d "$LOCAL_STORAGE" ]] || { [[ "$VERBOSE" == "1" ]] && echo "[pick_model] 模型目录不存在: $LOCAL_STORAGE" >&2; exit 1; }

# ---- 1. 每次重新解析本机账号模型目录（从不读取缓存，隔日缓存绝不命中）----
NODE_ERR=/dev/null
[[ "$VERBOSE" == "1" ]] && NODE_ERR=/dev/stderr
RESULT="$(node -e '
const fs = require("fs");
const path = require("path");
const dir = process.argv[1];
const verbose = process.argv[2] === "1";
const withInfo = process.argv[3] === "1";
const listMode = process.argv[4] === "1";
const log = (m) => { if (verbose) process.stderr.write(`[pick_model] ${m}\n`); };

let files;
try {
  files = fs.readdirSync(dir)
    .filter((f) => /^entry_.*\.info$/.test(f))
    .map((f) => {
      const p = path.join(dir, f);
      try { return { p, mtime: fs.statSync(p).mtimeMs }; } catch (e) { return null; }
    })
    .filter(Boolean)
    .sort((a, b) => b.mtime - a.mtime);
} catch (e) { process.exit(1); }

const rate = (m) => {
  const hit = String(m.credits ?? "").match(/([0-9]+(?:\.[0-9]+)?)/);
  return hit ? parseFloat(hit[1]) : NaN;
};

// 递归收集任意层级的 models 数组
const collect = (data) => {
  const found = new Map();
  (function walk(o) {
    if (!o || typeof o !== "object") return;
    if (Array.isArray(o)) { o.forEach(walk); return; }
    if (Array.isArray(o.models)) {
      for (const m of o.models) {
        if (m && typeof m.id === "string" && m.id && !found.has(m.id)) found.set(m.id, m);
      }
    }
    for (const v of Object.values(o)) walk(v);
  })(Array.isArray(data) ? data : [data]);
  return found;
};

for (const { p } of files) {
  let data;
  try { data = JSON.parse(fs.readFileSync(p, "utf8")); } catch (e) { continue; }

  const found = collect(data);
  if (!found.size) continue;

  const pool = [...found.values()]
    .map((m) => ({ ...m, _rate: rate(m) }))
    .filter((m) => !Number.isNaN(m._rate));
  if (!pool.length) { log(`${path.basename(p)}: 有模型但倍率不可解析`); continue; }

  const tie = (a, b) =>
    (b.isDefault ? 1 : 0) - (a.isDefault ? 1 : 0) ||
    (b.maxInputTokens || 0) - (a.maxInputTokens || 0) ||
    (b.supportsToolCall ? 1 : 0) - (a.supportsToolCall ? 1 : 0) ||
    String(a.id).localeCompare(String(b.id));
  const sorted = [...pool].sort((a, b) => a._rate - b._rate || tie(a, b));
  const first = sorted[0];
  const minRate = first._rate;

  if (listMode) {
    for (const m of sorted) process.stdout.write(`${m.id} rate=x${m._rate.toFixed(2)}\n`);
    process.exit(0);
  }

  log(`${path.basename(p)}: ${found.size} 个模型，最低倍率 x${minRate.toFixed(2)}，候选链 ${sorted.length} 档 → ${first.id}`);
  process.stdout.write(withInfo
    ? `${first.id} rate=x${minRate.toFixed(2)}`
    : first.id);
  process.exit(0);
}

log("所有 entry 缓存均无可用模型表");
process.exit(1);
' "$LOCAL_STORAGE" "$VERBOSE" "$INFO" "$LIST" 2>"$NODE_ERR")"

if [[ "$LIST" == "1" ]]; then
  printf '%s\n' "$RESULT"
  exit 0
fi

[[ -n "$RESULT" ]] || exit 1
if [[ "$INFO" == "1" ]]; then
  MODEL="${RESULT%% *}"
  RATE="${RESULT#*rate=}"
else
  MODEL="$RESULT"
  RATE=""
fi

# ---- 2. 当日记录（只写不读，仅供观测；选型绝不从此文件命中）----
CACHE_TMP="$CACHE_FILE.$$"
if printf '%s %s %s\n' "$TODAY" "$MODEL" "${RATE:-rate=?}" >"$CACHE_TMP" 2>/dev/null; then
  mv -f "$CACHE_TMP" "$CACHE_FILE" 2>/dev/null || rm -f "$CACHE_TMP" 2>/dev/null
else
  rm -f "$CACHE_TMP" 2>/dev/null
fi
[[ "$INFO" == "1" ]] && printf '%s rate=%s\n' "$MODEL" "${RATE:-?}" || printf '%s\n' "$MODEL"
