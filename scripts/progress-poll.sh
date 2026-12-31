#!/usr/bin/env bash
# progress_poll.sh — 轮询 progress.json，捞取未读事件并立即标已读
#
# 用法:
#   progress_poll.sh [--file <路径>]... [--dir <任务根目录>]...
#                    [--interval 5] [--timeout 900] [--stale 300]
#                    [--final-only] [--once]
#
#   --file        状态文件路径，可多次给
#   --dir         任务根目录，扫描 <dir>/*/progress.json，可多次给
#                 （--file / --dir 都不给时默认 --dir "$PWD/.harness-supervisor"）
#   --interval    轮询间隔秒数，默认 5
#   --timeout     总超时秒数，默认 900；0 表示不限时（传剩余秒数，别每次重新计满）
#   --stale       多久无新事件标记停滞，默认 300；0 表示关闭
#   --final-only  等到终态 / 超时 / 停滞才返回，中途有事件不打断、不标已读；
#                 返回时一次性捞出全部未读事件（每步的标准用法）
#   --once        只捞一次，立即退出
#
# 输出:
#   每条未读事件一行: [<task-id>] [HH:MM:SS] [session] [type] message [log=<log_path>]
#   终态一行:        [<task-id>] STATE=<success|failed|waiting_for_clarification>
#   停滞一行:        [<task-id>] STALE=<秒> state=<state>
#   超时一行:        TIMEOUT=<秒>（--final-only 时前面会先列出攒下的全部事件）
#
# 退出码: 0 = 拿到事件或到达终态（或 --once 完成）；2 = 超时；3 = 停滞；4 = 没有任何任务
#
# 说明: 标记 read 与写回是原子的（临时文件 + rename）；文件不存在或 JSON 不完整时静默等待。
#       --final-only 判定停滞用文件 mtime 变化做心跳，Worker 一直写事件就不会误判。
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
    p.add_argument("--timeout", type=float, default=900)
    p.add_argument("--stale", type=float, default=300)
    p.add_argument("--final-only", action="store_true")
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


def probe(path):
    """只读当前 state，不改文件、不标已读。"""
    data = load(path)
    return None if data is None else data.get("state")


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


def flush(files):
    """捞出所有未读事件并标已读，终态另起一行。返回 (事件条数, 是否含终态)。"""
    total = 0
    terminal = False
    for path in files:
        task = task_of(path)
        events, state = drain(path)
        for e in events:
            print(fmt_event(task, e), flush=True)
        total += len(events)
        if state in TERMINAL:
            print("[%s] STATE=%s" % (task, state), flush=True)
            terminal = True
    return total, terminal


def no_task(args):
    print("NO_TASK dir=%s" % ",".join(args.dir), flush=True)


def nap(a, start, last_seen):
    """睡一个间隔，但不超过距超时 / 距停滞的剩余时间，避免拖长一整轮。"""
    wait = a.interval
    if a.timeout:
        wait = min(wait, max(0.2, a.timeout - (time.time() - start)))
    if a.stale:
        wait = min(wait, max(0.2, a.stale - (time.time() - last_seen)))
    time.sleep(wait)


def main():
    a = parse_args()
    if not a.file and not a.dir:
        a.dir = [os.path.join(os.getcwd(), ".harness-supervisor")]

    files = targets(a)
    if not files and not a.file and not has_task_dirs(a):
        no_task(a)
        return 4
    if a.once:
        flush(files)
        return 0

    start = time.time()
    last_seen = start
    mtimes = {}

    while True:
        files = targets(a)
        if not files and not a.file and not has_task_dirs(a):
            no_task(a)
            return 4

        if not a.final_only:
            # 老行为：一有未读事件或终态就返回
            count, terminal = flush(files)
            if count or terminal:
                return 0
            now = time.time()
            if a.timeout and now - start >= a.timeout:
                print("TIMEOUT=%g" % a.timeout, flush=True)
                return 2
            if a.stale and now - last_seen >= a.stale:
                for path in files:
                    print("[%s] STALE=%g state=%s" % (task_of(path), a.stale, probe(path) or "unknown"), flush=True)
                return 3
            nap(a, start, last_seen)
            continue

        # --final-only：攒着不捞，等终态 / 超时 / 停滞再一次性返回
        terminal = any(probe(p) in TERMINAL for p in files)
        for path in files:
            try:
                m = os.path.getmtime(path)
            except OSError:
                continue
            if m > mtimes.get(path, 0):
                if path in mtimes:
                    last_seen = time.time()
                mtimes[path] = m

        now = time.time()
        reason = None
        if terminal:
            reason = "state"
        elif a.timeout and now - start >= a.timeout:
            reason = "timeout"
        elif a.stale and now - last_seen >= a.stale:
            reason = "stale"

        if reason:
            flush(files)
            if reason == "timeout":
                print("TIMEOUT=%g" % a.timeout, flush=True)
                return 2
            if reason == "stale":
                for path in files:
                    print("[%s] STALE=%g state=%s" % (task_of(path), a.stale, probe(path) or "unknown"), flush=True)
                return 3
            return 0
        nap(a, start, last_seen)


if __name__ == "__main__":
    sys.exit(main())
PY
