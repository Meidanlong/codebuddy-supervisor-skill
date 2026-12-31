#!/usr/bin/env bash
# model-picker.sh — 取当前可用的最低单价档（倍率最低）的 CodeBuddy 模型
# 由 harness.sh model 调用；仅在 CODEBUDDY_MODEL_PICKER 指向本文件时生效。
#
# 用法:
#   model-picker.sh            # 只输出首档，如: <档id> <倍率>
#   model-picker.sh --list     # 按倍率升序输出全部候选，每行 "<档id> <倍率>"
#   model-picker.sh --top N    # 只输出前 N 档，默认格式同 --list
#   model-picker.sh --exclude <档id1>,<档id2>
#                              # 黑名单：命中即从候选里剔除，可重复给多次，
#                              # 也可用 CB_MODEL_EXCLUDE="<档id1>,<档id2>" 环境变量传入。
#   model-picker.sh --exclude-file <path>
#                              # 从文件读剔除清单（一行一个档 id，# 开头为注释，空行忽略）
#                              # 也可用 CB_MODEL_EXCLUDE_FILE=<path> 环境变量传入。
#                              # 默认 <repo>/.cbs/limited.txt 存在时自动读取
#                              # （仓库根由 HNS_REPO_ROOT 提供，不依赖 $PWD）。
#                              # 与 --exclude 命中的档合并且去重剔除。
#
# 数据来源（每次实时，不读缓存）:
#   1. 候选集: `codebuddy --help` 里 `--model` 行的 "Currently supported: (...)"
#      可用 CB_MODEL_WHITELIST="<档id1>,<档id2>" 覆盖，仅用于离线自测。
#   2. 倍率:   ~/.codebuddy/local_storage/entry_*.info 里 models[].credits，
#      形如 "x<倍率> credits"；读不到倍率的模型排最后。
#
# 规则: 先按黑名单（含 exclude-file）剔除，再按倍率升序，同倍率按 CLI 白名单原顺序；
#       候选集取不到 → 退出码 1，不回退到任何本地缓存的模型名；
#       黑名单把候选全剔光 → 退出码 3。
# 退出码: 0 正常；1 取不到候选集；2 参数错误；3 黑名单过滤后无可用模型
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
    print("用法: model-picker.sh [--list | --top N] [--exclude id1,id2 ...] [--exclude-file path]")
    sys.exit(0)

MODE, TOP = "first", 1
EXCLUDE = set(m.strip() for m in os.environ.get("CB_MODEL_EXCLUDE", "").split(",") if m.strip())
EXCLUDE_FILE = os.environ.get("CB_MODEL_EXCLUDE_FILE", "")
EXPLICIT_FILE = bool(EXCLUDE_FILE)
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
    elif a == "--exclude" or a.startswith("--exclude="):
        if a.startswith("--exclude="):
            val = a.split("=", 1)[1]
        else:
            if i + 1 >= len(args):
                print("--exclude 需要一个逗号分隔的模型列表", file=sys.stderr)
                sys.exit(2)
            val = args[i + 1]
            i += 1
        EXCLUDE.update(x.strip() for x in val.split(",") if x.strip())
    elif a == "--exclude-file" or a.startswith("--exclude-file="):
        if a.startswith("--exclude-file="):
            EXCLUDE_FILE = a.split("=", 1)[1]
        else:
            if i + 1 >= len(args):
                print("--exclude-file 需要一个文件路径", file=sys.stderr)
                sys.exit(2)
            EXCLUDE_FILE = args[i + 1]
            i += 1
        if not EXCLUDE_FILE:
            print("--exclude-file 需要一个文件路径", file=sys.stderr)
            sys.exit(2)
        EXPLICIT_FILE = True
    else:
        print("未知参数: %s" % a, file=sys.stderr)
        sys.exit(2)
    i += 1

# ---- 0. 限额文件：默认读 <repo>/.cbs/limited.txt，一行一个档 id，# 为注释 ----
if not EXCLUDE_FILE:
    repo_root = os.environ.get("HNS_REPO_ROOT") or os.getcwd()
    EXCLUDE_FILE = os.path.join(repo_root, ".cbs", "limited.txt")
if os.path.isfile(EXCLUDE_FILE):
    with open(EXCLUDE_FILE, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            s = line.strip()
            if s and not s.startswith("#"):
                EXCLUDE.add(s)
elif EXPLICIT_FILE:
    print("exclude-file 不存在: %s" % EXCLUDE_FILE, file=sys.stderr)
    sys.exit(2)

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

# ---- 1.1 剔除黑名单（--exclude / CB_MODEL_EXCLUDE / exclude-file 合并；不在白名单里的名字静默忽略）----
if EXCLUDE:
    ids = [m for m in ids if m not in EXCLUDE]
    if not ids:
        print("剔除后无可用模型（已排除: %s）" % ",".join(sorted(EXCLUDE)), file=sys.stderr)
        sys.exit(3)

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
