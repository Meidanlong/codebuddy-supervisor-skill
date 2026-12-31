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
#   model-picker.sh --bin <path>   # 显式指定 CLI 路径；优先级 --bin > CODEBUDDY_BIN > "codebuddy"
#   model-picker.sh --exclude-file <path>
#                              # 从文件读剔除清单（一行一个档 id，# 开头为注释，空行忽略）
#                              # 也可用 CB_MODEL_EXCLUDE_FILE=<path> 环境变量传入。
#                              # 默认 <repo>/.harness-supervisor/limited.txt 存在时自动读取
#                              # （仓库根由 HNS_REPO_ROOT 提供，不依赖 $PWD）。
#                              # 与 --exclude 命中的档合并且去重剔除。
#
# 数据来源（每次实时，不读缓存）:
#   1. 候选集: 由 <ID>_BIN（codebuddy 平台即 CODEBUDDY_BIN）定位的 CLI --help 里
#      `--model` 行的 "Currently supported: (...)"；不假设 PATH 里有该命令。
#      可用 CB_MODEL_WHITELIST="<档id1>,<档id2>" 覆盖，仅用于离线自测。
#   2. 倍率:   ~/.codebuddy/local_storage/entry_*.info 里 models[].credits，
#      形如 "x<倍率> credits"；读不到倍率的模型排最后。
#
# 规则: 先按黑名单（含 exclude-file）剔除，再按倍率升序，同倍率按 CLI 白名单原顺序；
#       bin 不存在/不可执行 → 退出码 2 并提示可设 <ID>_BIN 或 --bin；
#       候选集取不到 → 有 <ID>_MODEL_FALLBACK 时输出 "<fallback> unknown" 退出 0，
#       否则退出码 1 并说明原因；黑名单把候选全剔光 → 退出码 3。
# 退出码: 0 正常或走兜底；1 取不到候选集且无兜底；2 参数/bin 错误；3 黑名单过滤后无可用模型
#
# ===USAGE-END===

set -uo pipefail

exec python3 - "$0" "$@" <<'PY'
import glob
import json
import os
import re
import shutil
import subprocess
import sys

SELF = sys.argv[1]
args = sys.argv[2:]
if any(a in ("-h", "--help") for a in args):
    print("用法: model-picker.sh [--bin path] [--list | --top N] [--exclude id1,id2 ...] [--exclude-file path]")
    sys.exit(0)

# <ID> 由 PLATFORM 推导，codebuddy 平台即 CODEBUDDY
PFX = os.environ.get("PLATFORM", "codebuddy").upper().replace("-", "_")
BIN_VAR = PFX + "_BIN"
FALLBACK_VAR = PFX + "_MODEL_FALLBACK"

MODE, TOP = "first", 1
BIN_ARG = ""
EXCLUDE = set(m.strip() for m in os.environ.get("CB_MODEL_EXCLUDE", "").split(",") if m.strip())
EXCLUDE_FILE = os.environ.get("CB_MODEL_EXCLUDE_FILE", "")
EXPLICIT_FILE = bool(EXCLUDE_FILE)
i = 0
while i < len(args):
    a = args[i]
    if a == "--bin" or a.startswith("--bin="):
        if a.startswith("--bin="):
            BIN_ARG = a.split("=", 1)[1]
        else:
            if i + 1 >= len(args):
                print("--bin 需要一个 CLI 路径", file=sys.stderr)
                sys.exit(2)
            BIN_ARG = args[i + 1]
            i += 1
        if not BIN_ARG:
            print("--bin 需要一个 CLI 路径", file=sys.stderr)
            sys.exit(2)
    elif a == "--list":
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

# ---- 0. 限额文件：默认读 <repo>/.harness-supervisor/limited.txt，一行一个档 id，# 为注释 ----
if not EXCLUDE_FILE:
    repo_root = os.environ.get("HNS_REPO_ROOT") or os.getcwd()
    EXCLUDE_FILE = os.path.join(repo_root, ".harness-supervisor", "limited.txt")
if os.path.isfile(EXCLUDE_FILE):
    with open(EXCLUDE_FILE, "r", encoding="utf-8", errors="ignore") as f:
        for line in f:
            s = line.strip()
            if s and not s.startswith("#"):
                EXCLUDE.add(s)
elif EXPLICIT_FILE:
    print("exclude-file 不存在: %s" % EXCLUDE_FILE, file=sys.stderr)
    sys.exit(2)

# ---- 1. 解析 bin：--bin > <ID>_BIN > 默认命令名；装在哪由 scripts/resolve-command.sh 本机找 ----
bin_name = BIN_ARG or os.environ.get(BIN_VAR, "").strip() or PFX.lower()
bin_path = None
if os.path.sep in bin_name:
    if os.path.isfile(bin_name) and os.access(bin_name, os.X_OK):
        bin_path = bin_name
else:
    bin_path = shutil.which(bin_name)
if not bin_path and BIN_ARG:
    print("--bin 指定的 CLI 不可用: %s" % BIN_ARG, file=sys.stderr)
    sys.exit(2)
if not bin_path:
    root = os.environ.get("ROOT") or os.path.dirname(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(SELF)))))
    resolver = os.path.join(root, "scripts", "resolve-command.sh")
    try:
        out = subprocess.run(["bash", resolver, "--name", PFX.lower(), "--hint", bin_name],
                             capture_output=True, text=True, timeout=60).stdout.strip()
        bin_path = out or None
    except Exception:
        bin_path = None
if not bin_path:
    print("未找到 CLI: %s，可设置 %s 或 --bin" % (bin_name, BIN_VAR), file=sys.stderr)
    sys.exit(2)

# ---- 1.1 候选集：实时白名单 ----
raw = os.environ.get("CB_MODEL_WHITELIST", "").strip()
if not raw:
    try:
        out = subprocess.run(
            [bin_path, "--help"],
            capture_output=True, text=True, timeout=30,
        ).stdout
    except Exception:
        out = ""
    line = next((l for l in out.splitlines() if "--model" in l), "")
    m = re.search(r"Currently supported:\s*\(([^)]*)\)", line)
    raw = m.group(1) if m else ""

ids = [x.strip() for x in raw.split(",") if x.strip()]
if not ids:
    fallback = os.environ.get(FALLBACK_VAR, "").strip()
    if not fallback:
        print(
            "取不到实时模型白名单（%s --help 无 Currently supported），且未设置 %s；"
            "无法提供档位，不编造模型或倍率。可设置 %s 或 --bin 后重试" % (bin_path, FALLBACK_VAR, BIN_VAR),
            file=sys.stderr,
        )
        sys.exit(1)
    print("取不到实时模型白名单，使用兜底档（可通过 %s 调整）" % FALLBACK_VAR, file=sys.stderr)
    print("%s unknown" % fallback)
    sys.exit(0)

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
