#!/usr/bin/env bash
# progress_poll.sh — 轮询 .task/progress.json，捞取未读事件并立即标已读
#
# 用法:
#   progress_poll.sh [--file <路径>] [--interval 5] [--timeout 900] [--stale 300] [--once]
#
#   --file      状态文件路径，默认 $PWD/.task/progress.json
#   --interval  轮询间隔秒数，默认 5
#   --timeout   总超时秒数，默认 900；0 表示不限时
#   --stale     多久无新事件标记一次停滞，默认 300；0 表示关闭
#   --once      只捞一次，立即退出
#
# 输出:
#   每条未读事件一行: [HH:MM:SS] [session] [type] message [log=<log_path>]
#   终态一行:        STATE=<success|failed|waiting_for_clarification>
#   超时一行:        TIMEOUT=<秒> state=<state>   （退出码 2）
#   停滞一行:        STALE=<秒> state=<state>
#
# 退出码: 0 = 到达终态或 --once 完成；2 = 超时
#
# 说明: 标记 read 与写回是原子的（临时文件 + rename）；文件尚未出现或 JSON 不完整时静默等待。
set -u
exec python3 - "$@" <<'PY'
import argparse
import json
import os
import sys
import time

TERMINAL = {"success", "failed", "waiting_for_clarification"}


def parse_args():
    p = argparse.ArgumentParser(add_help=True)
    p.add_argument("--file", default=os.path.join(os.getcwd(), ".task", "progress.json"))
    p.add_argument("--interval", type=float, default=5)
    p.add_argument("--timeout", type=float, default=900)
    p.add_argument("--stale", type=float, default=300)
    p.add_argument("--once", action="store_true")
    return p.parse_args()


def load(path):
    """读状态文件；不存在或 JSON 不完整返回 None（调用方静默等待）。"""
    try:
        with open(path, "r", encoding="utf-8") as f:
            data = json.load(f)
        return data if isinstance(data, dict) else None
    except Exception:
        return None


def save(path, data):
    """原子写回：同目录临时文件 + os.replace。"""
    tmp = "%s.tmp.%d" % (path, os.getpid())
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(data, f, ensure_ascii=False, indent=2)
    os.replace(tmp, path)


def drain(path):
    """捞出所有 read=false 的事件，按 time 升序返回，并立即标 read=true 写回。"""
    data = load(path)
    if data is None:
        return [], None
    events = data.get("events")
    if not isinstance(events, list):
        events = []
        data["events"] = events
    picked = [(i, e) for i, e in enumerate(events)
              if isinstance(e, dict) and e.get("read") is False]
    if not picked:
        return [], data.get("state")
    picked.sort(key=lambda p: (str(p[1].get("time") or ""), p[0]))
    for i, _ in picked:
        events[i]["read"] = True
    save(path, data)
    return [e for _, e in picked], data.get("state")


def fmt(e):
    t = str(e.get("time") or "")
    hhmmss = t[11:19] if len(t) >= 19 else (t or "--:--:--")
    line = "[%s] [%s] [%s] %s" % (
        hhmmss, e.get("session") or "main", e.get("type") or "progress", e.get("message") or "")
    if e.get("log_path"):
        line += " log=%s" % e["log_path"]
    return line


def main():
    a = parse_args()
    start = time.time()
    last_seen = start
    stale_printed = False

    while True:
        events, state = drain(a.file)
        if events:
            for e in events:
                print(fmt(e), flush=True)
            last_seen = time.time()
            stale_printed = False
        if state in TERMINAL:
            print("STATE=%s" % state, flush=True)
            return 0
        if a.once:
            return 0

        now = time.time()
        if a.timeout and now - start >= a.timeout:
            print("TIMEOUT=%g state=%s" % (a.timeout, state or "unknown"), flush=True)
            return 2
        if a.stale and not stale_printed and now - last_seen >= a.stale:
            print("STALE=%g state=%s" % (a.stale, state or "unknown"), flush=True)
            stale_printed = True
        time.sleep(a.interval)


if __name__ == "__main__":
    sys.exit(main())
PY