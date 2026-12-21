#!/usr/bin/env bash
# best_model.sh — 取当前性价比最高（倍率最低）的 CodeBuddy 模型
#
# 用法:
#   best_model.sh              # 只输出首档，如: hy4flash-free x0.00
#   best_model.sh --list       # 按倍率升序输出全部候选，每行 "<id> x0.03"
#   best_model.sh --top N      # 只输出前 N 档，默认格式同 --list
#
# 数据来源（每次实时，不读缓存）:
#   1. 候选集: `codebuddy --help` 里 `--model` 行的 "Currently supported: (...)"
#      可用 CB_MODEL_WHITELIST="a,b,c" 覆盖，仅用于离线自测。
#   2. 倍率:   ~/.codebuddy/local_storage/entry_*.info 里 models[].credits，
#      形如 "x0.03 credits"；读不到倍率的模型排最后。
#
# 规则: 倍率升序，同倍率按 CLI 白名单原顺序；候选集取不到 → 退出码 1，
#       不回退到任何本地缓存的模型名。
# 退出码: 0 正常；1 取不到候选集；2 参数错误
#
# ===USAGE-END===

set -uo pipefail

exec python3 - "$@" <<'PY'
import glob
import json
import os
import re
import subprocess
import sys

args = sys.argv[1:]
if any(a in ("-h", "--help") for a in args):
    print("用法: best_model.sh [--list | --top N]")
    sys.exit(0)

MODE, TOP = "first", 1
i = 0
while i < len(args):
    a = args[i]
    if a == "--list":
        MODE = "list"
    elif a == "--top":
        if i + 1 >= len(args) or not args[i + 1].isdigit():
            print("--top 需要一个数字", file=sys.stderr)
            sys.exit(2)
        MODE, TOP = "top", int(args[i + 1])
        i += 1
    else:
        print("未知参数: %s" % a, file=sys.stderr)
        sys.exit(2)
    i += 1

# ---- 1. 候选集：实时白名单 ----
raw = os.environ.get("CB_MODEL_WHITELIST", "").strip()
if not raw:
    try:
        out = subprocess.run(
            ["codebuddy", "--help"],
            capture_output=True, text=True, timeout=30,
        ).stdout
    except Exception:
        out = ""
    line = next((l for l in out.splitlines() if "--model" in l), "")
    m = re.search(r"Currently supported:\s*\(([^)]*)\)", line)
    raw = m.group(1) if m else ""

ids = [x.strip() for x in raw.split(",") if x.strip()]
if not ids:
    print("取不到 codebuddy 实时模型白名单（--help 无 Currently supported）", file=sys.stderr)
    sys.exit(1)

# ---- 2. 倍率表：entry_*.info（读不到不阻断，只影响排序）----
store = os.environ.get("CB_LOCAL_STORAGE_DIR") or os.path.expanduser("~/.codebuddy/local_storage")
rate = {}


def walk(node):
    if isinstance(node, list):
        for v in node:
            walk(v)
        return
    if not isinstance(node, dict):
        return
    models = node.get("models")
    if isinstance(models, list):
        for item in models:
            if not isinstance(item, dict):
                continue
            mid = item.get("id")
            if not isinstance(mid, str) or not mid or mid in rate:
                continue
            hit = re.search(r"([0-9]+(?:\.[0-9]+)?)", str(item.get("credits") or ""))
            rate[mid] = float(hit.group(1)) if hit else None
    for v in node.values():
        walk(v)


for path in glob.glob(os.path.join(store, "entry_*.info")):
    try:
        with open(path, "r", encoding="utf-8", errors="ignore") as f:
            walk(json.load(f))
    except Exception:
        continue

# ---- 3. 排序：倍率升序，同倍率按白名单原顺序，无倍率最后 ----
ranked = sorted(
    ((rate.get(mid), idx, mid) for idx, mid in enumerate(ids)),
    key=lambda t: (t[0] is None, t[0] if t[0] is not None else 0.0, t[1]),
)

rows = ["%s %s" % (mid, "x%.2f" % r if r is not None else "x?") for r, _, mid in ranked]
n = 1 if MODE == "first" else (len(rows) if MODE == "list" else min(TOP, len(rows)))
print("\n".join(rows[:n]))
PY
