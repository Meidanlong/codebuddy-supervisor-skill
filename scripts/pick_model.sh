#!/usr/bin/env bash
# pick_model.sh — 动态挑选当前账号下"性价比最高"的模型
#
# 用法:
#   pick_model.sh             # 用当日缓存；缓存过期则重新解析
#   pick_model.sh --refresh   # 强制重新解析
#   pick_model.sh --verbose   # 打印选型过程到 stderr
#
# 输出:
#   stdout = 模型 id（如 hy4flash-free）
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
#   默认 <skill根>/.cache/model，内容为「日期 模型名」，当日有效（每天只解析一次）
#   可用 CB_MODEL_CACHE_DIR 改位置
#
# ===USAGE-END===

set -uo pipefail

SKILL_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE_DIR="${CB_MODEL_CACHE_DIR:-$SKILL_ROOT/.cache}"
CACHE_FILE="$CACHE_DIR/model"
TODAY="$(date +%Y-%m-%d)"
LOCAL_STORAGE="${CB_LOCAL_STORAGE_DIR:-$HOME/.codebuddy/local_storage}"
VERBOSE=0
FORCE_REFRESH=0
for a in "$@"; do
  case "$a" in
    --verbose) VERBOSE=1 ;;
    --refresh) FORCE_REFRESH=1 ;;
  esac
done

mkdir -p "$CACHE_DIR" 2>/dev/null || true

# ---- 1. 当日缓存命中即用 ----
if [[ "$FORCE_REFRESH" == "0" && -f "$CACHE_FILE" ]]; then
  read -r c_date c_model _ <"$CACHE_FILE" 2>/dev/null || true
  if [[ "${c_date:-}" == "$TODAY" && -n "${c_model:-}" ]]; then
    printf '%s\n' "$c_model"
    exit 0
  fi
fi

[[ -d "$LOCAL_STORAGE" ]] || { [[ "$VERBOSE" == "1" ]] && echo "[pick_model] 模型目录不存在: $LOCAL_STORAGE" >&2; exit 1; }

# ---- 2. 一次 node 调用：按 mtime 从新到旧扫描，取第一个能选出来的模型 ----
NODE_ERR=/dev/null
[[ "$VERBOSE" == "1" ]] && NODE_ERR=/dev/stderr
MODEL="$(node -e '
const fs = require("fs");
const path = require("path");
const dir = process.argv[1];
const verbose = process.argv[2] === "1";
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

  const minRate = Math.min(...pool.map((m) => m._rate));
  const same = pool
    .filter((m) => m._rate === minRate)
    .sort((a, b) =>
      (b.isDefault ? 1 : 0) - (a.isDefault ? 1 : 0) ||
      (b.maxInputTokens || 0) - (a.maxInputTokens || 0) ||
      (b.supportsToolCall ? 1 : 0) - (a.supportsToolCall ? 1 : 0) ||
      String(a.id).localeCompare(String(b.id))
    );

  log(`${path.basename(p)}: ${found.size} 个模型，最低倍率 x${minRate.toFixed(2)}，同档 ${same.length} 个 → ${same[0].id}`);
  process.stdout.write(same[0].id);
  process.exit(0);
}

log("所有 entry 缓存均无可用模型表");
process.exit(1);
' "$LOCAL_STORAGE" "$VERBOSE" 2>"$NODE_ERR")"

[[ -n "$MODEL" ]] || exit 1

# ---- 3. 写当日缓存（临时文件 + mv，原子替换，防并发写出半截） ----
CACHE_TMP="$CACHE_FILE.$$"
if printf '%s %s\n' "$TODAY" "$MODEL" >"$CACHE_TMP" 2>/dev/null; then
  mv -f "$CACHE_TMP" "$CACHE_FILE" 2>/dev/null || rm -f "$CACHE_TMP" 2>/dev/null
else
  rm -f "$CACHE_TMP" 2>/dev/null
fi
printf '%s\n' "$MODEL"
