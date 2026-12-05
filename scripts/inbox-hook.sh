#!/usr/bin/env python3
"""座（za）のフック: 走っている claude に、受け箱（<stateDir>/<キー>.inbox/）の依頼を途中から差し込む。

runner.sh が claude に --settings で渡す PostToolUse・Stop の両方からこのスクリプトを呼ぶ。
標準入力はフック入力 JSON。必要な値（ZA_STATE_DIR・ZA_KEY）は runner.sh が export した環境変数で受け取る。

- 入力に agent_id があれば（サブエージェントの中のツール呼び出し）何もしないで終わる。
  作業者に依頼を割り込ませたくない（作業者は自分の仕事を最後までやり切ってほしい）ため。
- 受け箱のファイルを古い順に `<キー>.inbox/delivered/` へ mv して取る（mv できたものだけ自分の物）。
  無ければ何も出さず exit 0。
- 取った依頼を jsonl に {"type":"za-inject",...} で1行ずつ足す（1回の write で追記）。
- PostToolUse: additionalContext を出す。
- Stop: 新しい依頼があるときだけ block（無ければ何も出さず止まらせる）。
  stop_hook_active が true でも新しい依頼があれば block してよい（受け箱が空になるので無限にならない）。
"""
import json
import os
import sys
import time
import uuid


def main() -> int:
    try:
        hook_input = json.load(sys.stdin)
    except Exception:
        hook_input = {}

    # サブエージェントの中のツール呼び出しには何もしない（作業者に依頼を渡さない）
    if hook_input.get("agent_id"):
        return 0

    state = os.environ.get("ZA_STATE_DIR")
    key = os.environ.get("ZA_KEY")
    if not state or not key:
        return 0

    event = hook_input.get("hook_event_name") or ""
    inbox_dir = os.path.join(state, f"{key}.inbox")
    delivered_dir = os.path.join(inbox_dir, "delivered")

    items = take_inbox(inbox_dir, delivered_dir)
    if not items:
        return 0  # 新しい依頼が無ければ何も出さず終わる（Stop はそのまま止まる）

    append_jsonl(state, key, items)
    text = format_text(items)

    if event == "PostToolUse":
        print(json.dumps(
            {"hookSpecificOutput": {"hookEventName": "PostToolUse", "additionalContext": text}},
            ensure_ascii=False,
        ))
    elif event == "Stop":
        print(json.dumps({"decision": "block", "reason": text}, ensure_ascii=False))
    return 0


def take_inbox(inbox_dir: str, delivered_dir: str) -> list:
    """受け箱のファイルを古い順に取る（mv できたものだけ自分の物）。"""
    if not os.path.isdir(inbox_dir):
        return []
    try:
        names = sorted(
            n for n in os.listdir(inbox_dir)
            if n.endswith(".txt") and not n.startswith(".")
        )
    except OSError:
        return []
    if not names:
        return []
    try:
        os.makedirs(delivered_dir, exist_ok=True)
    except OSError:
        return []
    taken = []
    for n in names:
        src = os.path.join(inbox_dir, n)
        dst = os.path.join(delivered_dir, n)
        try:
            os.rename(src, dst)
        except OSError:
            continue  # 取れなかった（他で取られた・消えた）。自分の物ではない
        try:
            with open(dst, "r", encoding="utf-8") as f:
                taken.append(f.read())
        except OSError:
            continue
    return taken


def append_jsonl(state: str, key: str, items: list) -> None:
    path = os.path.join(state, f"{key}.jsonl")
    lines = []
    for text in items:
        now = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
        lines.append(json.dumps(
            {"type": "za-inject", "key": key, "at": now, "text": text, "id": uuid.uuid4().hex},
            ensure_ascii=False,
        ))
    with open(path, "a", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def format_text(items: list) -> str:
    parts = [
        "啓輔さんから、作業の途中で次の依頼が届きました。今の作業との関係を考えて対応してください。\n---\n" + t
        for t in items
    ]
    return "\n\n".join(parts)


if __name__ == "__main__":
    sys.exit(main())
