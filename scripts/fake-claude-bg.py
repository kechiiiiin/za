#!/usr/bin/env python3
"""擬似の claude（テスト用・本物の使用量を使わない）: 指示役が裏の作業（run_in_background）を起こしてターンを終える形。

runner.sh と同じく --input-format stream-json で起こされ、標準入力の user 行を1行ずつ読む。
- 最初の依頼: background_tasks_changed（tasks=[1件]）と result を出してターンを終える。
  FAKE_BG_SECONDS 秒（既定 5）後に、tasks=[] → task_notification → 自分で1ターン回して result（「裏の作業が終わりました」）
- それ以外の依頼: すぐ「受け取り: <本文>」の result を返す（裏の作業中でも）
- 標準入力が閉じたら、裏の作業の終わりを待ってから exit 0
"""
import json
import sys
import threading
import time

sid = ""
args = sys.argv[1:]
for i, a in enumerate(args[:-1]):
    if a in ("--session-id", "--resume"):
        sid = args[i + 1]

lock = threading.Lock()


def emit(*objs):
    with lock:
        for o in objs:
            sys.stdout.write(json.dumps(o, ensure_ascii=False) + "\n")
        sys.stdout.flush()


def text(s):
    return {"type": "assistant", "parent_tool_use_id": None, "session_id": sid,
            "message": {"role": "assistant", "content": [{"type": "text", "text": s}]}}


def result(s):
    return {"type": "result", "subtype": "success", "result": s, "duration_ms": 100,
            "total_cost_usd": 0.01, "is_error": False, "session_id": sid}


def background(seconds):
    time.sleep(seconds)
    emit({"type": "system", "subtype": "background_tasks_changed", "tasks": [], "session_id": sid},
         {"type": "system", "subtype": "task_notification", "task_id": "bg1", "status": "completed",
          "session_id": sid})
    time.sleep(0.3)
    emit(text("裏の作業が終わりましたわ。"), result("裏の作業が終わりました"))


def main():
    import os
    seconds = float(os.environ.get("FAKE_BG_SECONDS") or 5)
    emit({"type": "system", "subtype": "init", "session_id": sid})
    worker = None
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            c = json.loads(line).get("message", {}).get("content", "")
        except Exception:
            c = ""
        if isinstance(c, list):
            c = "".join(b.get("text", "") for b in c if isinstance(b, dict))
        if worker is None:
            emit(text("裏で作業を起こしますわ。"),
                 {"type": "system", "subtype": "background_tasks_changed", "session_id": sid,
                  "tasks": [{"id": "bg1", "type": "local_agent", "description": "擬似の裏の作業"}]},
                 result("裏で作業を起こしました"))
            worker = threading.Thread(target=background, args=(seconds,))
            worker.start()
        else:
            emit(text("受け取りましたわ。"), result("受け取り: " + c))
    if worker is not None:
        worker.join()
    return 0


if __name__ == "__main__":
    sys.exit(main())
