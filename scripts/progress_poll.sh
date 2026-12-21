#!/usr/bin/env bash
# progress_poll.sh — 轮询 progress.json，捞取未读事件并立即标已读
#
# 用法:
#   progress_poll.sh [--file <路径>]... [--dir <任务根目录>]...
#                    [--interval 5] [--timeout 60] [--stale 300] [--once]
#
#   --file      状态文件路径，可多次给
#   --dir       任务根目录，扫描 <dir>/*/progress.json，可多次给
#                （--file / --dir 都不给时默认 --dir "$PWD/.cbs"）
#   --interval  轮询间隔秒数，默认 5
#   --timeout   单次调用最长等待秒数，默认 60；0 表示不限时（Router 应短轮询，不要传大值）
#   --stale     多久无新事件标记停滞，默认 300；0 表示关闭
#   --once      只捞一次，立即退出
#
# 输出:
#   每条未读事件一行: [<task-id>] [HH:MM:SS] [session] [type] message [log=<log_path>]
#   终态一行:        [<task-id>] STATE=<success|failed|waiting_for_clarification>
#   停滞一行:        [<task-id>] STALE=<秒> state=<state>
#   超时一行:        TIMEOUT=<秒>
#
# 退出码: 0 = 捞到新事件或到达终态（或 --once 完成）；2 = 超时；3 = 停滞；4 = 没有任何任务
#
# 说明: 标记 read 与写回是原子的（临时文件 + rename）；文件不存在或 JSON 不完整时静默等待。
set -u
exec python3 - "$@" <<'PY'
import argparse
import glob
import json
import os
import sys
import time

TERMINAL = {"success", "failed", "waiting_for_clarification"}


def parse_args():
    p = argparse.ArgumentParser(add_help=True)
    p.add_argument("--file", action="append", default=[])
    p.add_argument("--dir", action="append", default=[])
    p.add_argument("--interval", type=float, default=5)
    p.add_argument("--timeout", type=float, default=60)
    p.add_argument("--stale", type=float, default=300)
    p.add_argument("--once", action="store_true")
    return p.parse_args()


def task_of(path):
    """task-id 取 progress.json 所在目录名。"""
    return os.path.basename(os.path.dirname(os.path.abspath(path))) or "task"


def targets(args):
    files = list(args.file)
    for d in args.dir:
        files += sorted(glob.glob(os.path.join(d, "*", "progress.json")))
    return files


def has_task_dirs(args):
    """--dir 下已经建了任务目录（哪怕 progress.json 还没落盘）。"""
    for d in args.dir:
        if os.path.isdir(d) and any(os.path.isdir(x) for x in glob.glob(os.path.join(d, "*"))):
            return True
    return False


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
    """捞出 read=false 的事件（按 time 升序）并立即标 read=true 写回。"""
    data = load(path)
    if data is None:
        return [], None
    events = data.get("events")
    if not isinstance(events, list):
        events = []
        data["events"] = events
    picked = [(i, e) for i, e in enumerate(events)
              if isinstance(e, dict) and e.get("read") is False]
    if picked:
        picked.sort(key=lambda p: (str(p[1].get("time") or ""), p[0]))
        for i, _ in picked:
            events[i]["read"] = True
        save(path, data)
    return [e for _, e in picked], data.get("state")


def fmt_event(task, e):
    t = str(e.get("time") or "")
    hhmmss = t[11:19] if len(t) >= 19 else (t or "--:--:--")
    line = "[%s] [%s] [%s] [%s] %s" % (
        task, hhmmss, e.get("session") or "main", e.get("type") or "progress", e.get("message") or "")
    if e.get("log_path"):
        line += " log=%s" % e["log_path"]
    return line


def main():
    a = parse_args()
    default_dir = os.path.join(os.getcwd(), ".cbs")
    if not a.file and not a.dir:
        a.dir = [default_dir]
    start = time.time()
    last_seen = start

    while True:
        files = targets(a)
        if not files and not a.file and not has_task_dirs(a):
            print("NO_TASK dir=%s" % ",".join(a.dir), flush=True)
            return 4
        got = False
        terminal = False
        for path in files:
            task = task_of(path)
            events, state = drain(path)
            for e in events:
                print(fmt_event(task, e), flush=True)
                got = True
            if state in TERMINAL:
                print("[%s] STATE=%s" % (task, state), flush=True)
                terminal = True
        if got or terminal:
            return 0
        if a.once:
            return 0

        now = time.time()
        if a.timeout and now - start >= a.timeout:
            print("TIMEOUT=%g" % a.timeout, flush=True)
            return 2
        if a.stale and now - last_seen >= a.stale:
            if not files:
                print("STALE=%g state=unknown" % a.stale, flush=True)
            for path in files:
                task = task_of(path)
                data = load(path)
                print("[%s] STALE=%g state=%s" % (task, a.stale, (data or {}).get("state") or "unknown"), flush=True)
            return 3
        time.sleep(a.interval)


if __name__ == "__main__":
    sys.exit(main())
PY