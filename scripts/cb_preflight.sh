#!/usr/bin/env bash
# cb_preflight.sh — 派发前闸门：业务方向/模型/设备/教训/并发 5 查 + 结论
set -euo pipefail

usage() {
  cat <<'EOF'
用法: cb_preflight.sh --cwd <项目目录> --direction <业务方向中文关键词> [--ios-device <UDID>] [--max-jobs N]
输出固定 6 行（L1~L6）；阻断项以非零退出码表达：L1=2 / L2=3 / L3=4。
EOF
}

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

CWD=""; DIRECTION=""; IOS_DEVICE=""; MAX_JOBS=4
while [[ $# -gt 0 ]]; do
  case "$1" in
    --cwd)        CWD="${2:-}"; shift 2 ;;
    --direction)  DIRECTION="${2:-}"; shift 2 ;;
    --ios-device) IOS_DEVICE="${2:-}"; shift 2 ;;
    --max-jobs)   MAX_JOBS="${2:-}"; shift 2 ;;
    -h|--help)    usage; exit 0 ;;
    *) echo "[preflight] 未知参数: $1" >&2; usage >&2; exit 1 ;;
  esac
done
[[ -n "$CWD" && -n "$DIRECTION" ]] || { usage >&2; exit 1; }

EXIT_CODE=0
BLOCKS=()
mark_block() {
  local code="$1" reason="$2"
  BLOCKS+=("$reason")
  if [[ "$EXIT_CODE" -eq 0 ]]; then EXIT_CODE="$code"; fi
}

# L1 业务方向 → session 建议名：依次尝试，取第一个命中
#   ① 第一列同时包含 cwd basename 且包含 --direction 关键词的行（交集，最精确）
#   ② 第一列包含 --direction 关键词的行
#   ③ 第一列包含 cwd basename 的行
#   ④ 都没有 → UNMAPPED 需先问用户（退出码 2）
# 取第二列作为 session 名（去掉首尾反引号/星号/空白）
match_session() {
  # $1=必须包含的关键词；$2=可选交集关键词（非空时要求第一列同时包含两者）
  local kw="$1" kw2="${2:-}"
  awk -F'|' -v kw="$kw" -v kw2="$kw2" '
    $0 ~ /^[[:space:]]*\|/ {
      key = $2
      gsub(/^[[:space:]]+|[[:space:]]+$/, "", key)
      hit1 = index(tolower(key), tolower(kw)) > 0
      hit2 = (kw2 == "" || index(tolower(key), tolower(kw2)) > 0)
      if (hit1 && hit2) {
        v = $3
        gsub(/^[[:space:]`*]+|[[:space:]`*]+$/, "", v)
        print v
        exit
      }
    }' "$SKILL_ROOT/references/sessions.md" 2>/dev/null || true
}
L1_NAME="$(match_session "$(basename "$CWD")" "$DIRECTION")"
[[ -n "$L1_NAME" ]] || L1_NAME="$(match_session "$DIRECTION")"
[[ -n "$L1_NAME" ]] || L1_NAME="$(match_session "$(basename "$CWD")")"
if [[ -n "$L1_NAME" ]]; then
  printf 'session=%s\n' "$L1_NAME"
else
  printf 'session=UNMAPPED 需先问用户\n'
  mark_block 2 "session未映射"
fi

# L2 模型：阶梯前 3 档依次用 python3 subprocess(timeout=60) 探测（macOS 无 timeout 命令）
L2_LADDER="$(mktemp)"; trap 'rm -f "$L2_LADDER" "${L3_JSON:-}"' EXIT
bash "$SKILL_ROOT/scripts/pick_model.sh" --list >"$L2_LADDER" 2>/dev/null || true
L2_OUT="$(python3 - "$L2_LADDER" "$CWD" <<'PY'
import subprocess, sys
ladder, cwd = sys.argv[1], sys.argv[2]
with open(ladder, encoding="utf-8") as f:
    rows = [ln.strip() for ln in f if ln.strip()][:3]
for row in rows:
    mid = row.split()[0]
    rate = row.split("rate=", 1)[1] if "rate=" in row else "?"
    cmd = ["codebuddy", "-p", "--port", "0", "--output-format", "text",
           "--model", mid, "reply with exactly: OK"]
    try:
        p = subprocess.run(cmd, cwd=cwd, text=True,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=60)
    except subprocess.TimeoutExpired:
        continue
    except OSError:
        continue
    out = (p.stdout or "") + "\n" + (p.stderr or "")
    bad = ("使用量已超出频率限制" in out or "429 " in out
           or "not allowed" in out or "403" in out)
    if p.returncode == 0 and not bad:
        print(f"model={mid} rate={rate}")
        break
PY
)"
if [[ -n "$L2_OUT" ]]; then
  printf '%s\n' "$L2_OUT"
else
  printf 'model=UNAVAILABLE 阶梯前3档全不可用\n'
  mark_block 3 "模型阶梯全不可用"
fi

# L3 设备：仅传 --ios-device 时查 lockState（JSON 走 --json-output，python3 解析不依赖 jq）
if [[ -n "$IOS_DEVICE" ]]; then
  L3_JSON="$(mktemp)"
  L3_RAW="$(xcrun devicectl device info lockState --device "$IOS_DEVICE" --json-output "$L3_JSON" 2>&1 || true)"
  L3_LOCKED="$(python3 - "$L3_JSON" "$L3_RAW" <<'PY'
import json, sys
try:
    with open(sys.argv[1], encoding="utf-8") as f:
        r = (json.load(f).get("result") or {})
except Exception:
    r = {}
raw = sys.argv[2]
locked = (bool(r.get("passcodeRequired")) or bool(r.get("locked"))
          or str(r.get("lockState", "")).lower().startswith("locked")
          or "Locked" in raw or "passcodeRequired: true" in raw)
print("1" if locked else "0")
PY
)"
  if [[ "$L3_LOCKED" == "1" ]]; then
    printf 'ios=LOCKED 别派装机\n'
    mark_block 4 "设备锁定"
  else
    printf 'ios=UNLOCKED\n'
  fi
else
  printf 'ios=SKIP 未指定设备\n'
fi

# L4 按条目内日期取最新 5 条教训标题（识别 YYYY-MM-DD，倒序取前 5）
L4_TITLES="$(grep '^## ' "$SKILL_ROOT/references/lessons-local.md" 2>/dev/null \
  | awk '{ d=""; if (match($0, /[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]/)) d = substr($0, RSTART, RLENGTH); print d "\t" $0 }' \
  | sort -t "$(printf '\t')" -k1,1r \
  | head -5 \
  | cut -f2- \
  | awk '{a[NR]=$0} END{for(i=1;i<=NR;i++) printf "%s%s",(i>1?" | ":""),a[i]}' || true)"
printf 'lessons=%s\n' "$L4_TITLES"

# L5 当前 codebuddy 进程数 vs --max-jobs
L5_PROCS="$(pgrep -fc codebuddy 2>/dev/null || true)"
[[ -n "$L5_PROCS" ]] || L5_PROCS=0
printf 'codebuddy_procs=%s max_jobs=%s\n' "$L5_PROCS" "$MAX_JOBS"

# L6 结论
if [[ "$EXIT_CODE" -eq 0 ]]; then
  printf 'PREFLIGHT=OK 可以派发\n'
else
  printf 'PREFLIGHT=BLOCKED %s\n' "$(IFS=,; printf '%s' "${BLOCKS[*]}")"
fi
exit "$EXIT_CODE"
