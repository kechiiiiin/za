#!/usr/bin/env python3
"""make snap 用の擬似の jsonl を Fixtures/state/ に書く（中身は作りもの。実在の人・場所は書かない）。
「いま」は 2026-12-05T02:12:00Z（JST 11:12）。走っている扱いのキーは state/alive.txt。"""
import json, os, struct, zlib

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, "state")
os.makedirs(OUT, exist_ok=True)


def _png_chunk(tag, data):
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xffffffff)


def write_sample_png(path, w=64, h=40):
    """依存なしの作りもの画像（添付つきの吹き出しを snap に出すためのダミー）。"""
    sig = b"\x89PNG\r\n\x1a\n"
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)  # 8bit RGB
    raw = bytearray()
    for y in range(h):
        raw.append(0)  # filter: none
        for x in range(w):
            raw += bytes([(x * 255) // max(1, w - 1), (y * 255) // max(1, h - 1), 180])
    idat = zlib.compress(bytes(raw))
    with open(path, "wb") as f:
        f.write(sig + _png_chunk(b"IHDR", ihdr) + _png_chunk(b"IDAT", idat) + _png_chunk(b"IEND", b""))


ATTACHMENTS = os.path.join(OUT, "attachments")
os.makedirs(ATTACHMENTS, exist_ok=True)
write_sample_png(os.path.join(ATTACHMENTS, "sample.png"))
# コミットする jsonl には実在のパス（手元の在りか）を書かない。make snap が読むとき
# Snapshot.swift がこの印を実際の Fixtures/state の在りかに置き換える
SAMPLE_PNG = "{{FIXTURES_STATE}}/attachments/sample.png"

def req(at, text): return {"type": "za-request", "key": "k", "sid": "s", "at": at, "text": text}
def text(at, s): return {"type": "assistant", "timestamp": at, "parent_tool_use_id": None,
                         "message": {"role": "assistant", "content": [{"type": "text", "text": s}]}}
def agents(at, lst): return {"type": "assistant", "timestamp": at, "parent_tool_use_id": None,
                             "message": {"role": "assistant", "content": [
                                 {"type": "tool_use", "id": i, "name": "Agent",
                                  "input": {"description": d, "prompt": p, "subagent_type": "general-purpose", "model": "sonnet"}}
                                 for i, d, p in lst]}}
def done(at, tid, s): return {"type": "user", "timestamp": at, "parent_tool_use_id": None,
                              "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": tid,
                                                                       "content": [{"type": "text", "text": s}]}]}}
def result(s, cost): return {"type": "result", "subtype": "success", "result": s, "total_cost_usd": cost, "session_id": "sess"}
def exit_(at): return {"type": "za-exit", "key": "k", "at": at, "code": 0}
def init(): return {"type": "system", "subtype": "init", "session_id": "sess"}
def tool_use(at, i, name, input_): return {"type": "assistant", "timestamp": at, "parent_tool_use_id": None,
                                           "message": {"role": "assistant", "content": [
                                               {"type": "tool_use", "id": i, "name": name, "input": input_}]}}
def tool_result(at, i, s, is_error=False): return {"type": "user", "timestamp": at, "parent_tool_use_id": None,
                                                    "message": {"role": "user", "content": [
                                                        {"type": "tool_result", "tool_use_id": i, "is_error": is_error,
                                                         "content": [{"type": "text", "text": s}]}]}}

def turn(reqat, reqtext, opening, workers, closing, endat, cost):
    lines = [req(reqat, reqtext), init(), text(bump(reqat, 20), opening)]
    for (i, d, p, start, end, out) in workers:
        lines.append(agents(start, [(i, d, p)]))
        if end: lines.append(done(end, i, out))
    if closing:
        lines += [text(endat, closing), result(closing, cost), exit_(endat)]
    return lines

def bump(at, sec):
    from datetime import datetime, timedelta, timezone
    d = datetime.strptime(at, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc) + timedelta(seconds=sec)
    return d.strftime("%Y-%m-%dT%H:%M:%SZ")

S = {}
S["kakera-cho"] = (
    turn("2026-12-03T12:40:00Z", "予定はカレンダー名で絞って。仕事の分だけ出す\n\n添付: " + SAMPLE_PNG,
         "引き継ぎを読みましたわ。設定に「出すカレンダー」を足して、作業者に頼みますわね。",
         [("w-k1", "予定をカレンダー名で絞る", "ios/AGENTS.md を読み、CalendarFilter を Core に足す。受け入れ条件: make unit が通る",
           "2026-12-03T12:41:00Z", "2026-12-03T12:44:38Z", "ios/AGENTS.md を読んだ\nCalendarFilter を Core に追加\nmake unit → 51 passed\nmake snap SCENE=day.events → PNG\ncommit 7a7bec5")],
         "出しましたわ。\n【済み】20261203.2140", "2026-12-03T12:46:00Z", 0.92)
    + turn("2026-12-04T00:05:00Z", "写真の下の余白を少し詰めて",
           "引き継ぎを読みましたわ。12pt を 8pt にして作業者に頼みますわね。",
           [("w-k2", "写真の下の余白を 8pt に", "EditorView の photoBottomInset を 12 → 8 に。make snap SCENE=editor.pasted-photo で確かめる",
             "2026-12-04T00:06:00Z", "2026-12-04T00:08:40Z", "ios/AGENTS.md を読んだ\nmake doctor → OK\nEditorView.swift: photoBottomInset 12 → 8\nmake unit → 42 passed\nmake snap SCENE=editor.pasted-photo → build/snap/…png\ncommit 3f2a91c")],
           "PNG で確かめて、TestFlight に出しましたわ（依頼から入れられるまで 6分）。\n【済み】20261204.0912", "2026-12-04T00:11:00Z", 1.05))
S["gento"] = turn("2026-12-05T01:40:00Z", "目次ページを自動で作って",
    "目次の順を保存するには、本番の D1 に列を1つ足す必要がありますわ（いま 312 件）。まず作業者に作らせますわね。",
    [("w-g1", "目次ページの自動生成", "目次ページを作る。migration は作るだけで流さない",
      "2026-12-05T01:41:00Z", "2026-12-05T01:45:12Z", "migration 0014_add_toc_order.sql を作成（まだ流していない）\nnpm test → 18 passed\ncommit 9c1d2e0")],
    "作業者の分は確かめましたわ。**本番の D1 に migration を流してよいかしら？**（流す前後の件数を控えます）\n【確認待ち】本番 D1 に列を足す", "2026-12-05T01:46:00Z", 0.74)
S["podcast"] = [req("2026-12-05T02:00:00Z", "#42 の素材を通して。いつもの書き出しまで"), init(),
    text("2026-12-05T02:00:20Z", "引き継ぎを読みましたわ。2人の声の差を測る係と、無音を詰める係に分けて並べますわね。"),
    agents("2026-12-05T02:01:00Z", [("w-p1", "2人の声の差を測ってそろえる", "2人の声の大きさ（LUFS）を測り、小さい方を持ち上げる。聴き比べ用に30秒ずつ書き出す"),
                                    ("w-p2", "無音を詰めて書き出す", "1.2秒以上の無音を 0.6秒に詰め、いつもの設定で書き出す")])]
S["slide"] = turn("2026-12-05T00:10:00Z", "12/12 の LT、本の5章で10枚",
    "本の5章を読み直して、骨組みから作りますわ。",
    [("w-s1", "5章の要点を抜き出す", "5章の要点を箇条書きに", "2026-12-05T00:11:00Z", "2026-12-05T00:14:04Z", "プロセス管理（fork / exec / 終了）\nシグナル\nデーモン"),
     ("w-s2", "幻灯で10枚の下書き", "要点から10枚の下書き。本番には出さない", "2026-12-05T00:15:00Z", "2026-12-05T00:21:42Z", "幻灯に下書き 10枚（本番には出していない）")],
    "下書きを幻灯に置きましたわ。本番反映は合図をいただいてからにします。\n【済み】下書き 10枚", "2026-12-05T00:37:00Z", 1.31)
S["za"] = turn("2026-12-05T01:40:00Z", "確認待ちのカードをもう少し目立たせて",
    "引き継ぎを読みましたわ。色だけの直しなので作業者1人で足ります。",
    [("w-z1", "確認待ちの色を濃く", "BadgeView の確認待ちの色を濃く。make snap で確かめる", "2026-12-05T01:41:00Z", "2026-12-05T01:42:35Z", "Theme.swift の色を変更\nmake snap → PNG\ncommit 1b0c3d2")],
    "座の新しい版を入れ替えましたわ。\n【済み】0.1.1", "2026-12-05T01:52:00Z", 0.58)
S["techou"] = (
    [req("2026-12-05T01:00:00Z", "ログを整理して直して"), init(),
     text(bump("2026-12-05T01:00:00Z", 20), "引き継ぎを読みましたわ。道具をいくつか使いますわね。"),
     tool_use(bump("2026-12-05T01:00:21Z", 0), "tu1", "Bash", {"description": "ログを確認", "command": "ls logs"}),
     tool_result("2026-12-05T01:00:22Z", "tu1", "2026-12-04.log\n2026-12-05.log"),
     tool_use("2026-12-05T01:00:23Z", "tu2", "Read", {"file_path": "logs/2026-12-05.log"}),
     tool_result("2026-12-05T01:00:24Z", "tu2", "[ERROR] 12:00 timeout\n[INFO] 12:01 retry\n[ERROR] 12:02 timeout"),
     tool_use("2026-12-05T01:00:25Z", "tu3", "Grep", {"pattern": "ERROR"}),
     tool_result("2026-12-05T01:00:26Z", "tu3", "3件見つかった"),
     tool_use("2026-12-05T01:00:27Z", "tu4", "Edit", {"file_path": "logs/cleanup.py"}),
     tool_result("2026-12-05T01:00:28Z", "tu4", "直した"),
     tool_use("2026-12-05T01:00:29Z", "tu5", "Bash", {"description": "make unit", "command": "make unit"}),
     tool_result("2026-12-05T01:00:30Z", "tu5", "51 passed"),
     text("2026-12-05T01:00:40Z", "整理しましたわ。\n【済み】20261205.0900"),
     result("整理しましたわ。\n【済み】20261205.0900", 0.3), exit_("2026-12-05T01:00:41Z")]
    + [req("2026-12-05T02:08:00Z", "続けて、重複したログも消して"),
       text("2026-12-05T02:08:10Z", "続きを見ますわね。"),
       tool_use("2026-12-05T02:08:15Z", "tu6", "Bash", {"description": "重複チェック", "command": "make dupcheck"}),
       tool_result("2026-12-05T02:08:40Z", "tu6", "3件の重複を見つけた"),
       tool_use("2026-12-05T02:08:45Z", "tu7", "Edit", {"file_path": "logs/cleanup.py"})])
S["tayori"] = turn("2026-11-29T02:00:00Z", "X タブの動画をアプリ内で再生したい",
    "引き継ぎを読みましたわ。作業者に頼みますわね。",
    [("w-t1", "X の動画をアプリ内で再生", "AVPlayer で再生する", "2026-11-29T02:01:00Z", "2026-11-29T02:09:53Z", "AVPlayer で再生\ncommit 4d2e8f1")],
    "出しましたわ。\n【済み】20261129.11102", "2026-11-29T02:15:00Z", 0.88)
S["hestia-0001"] = turn("2026-12-04T23:08:00Z", "今日の夜ごはん決めて",
    "冷蔵庫の記録を見ますわね。", [],
    "鶏むねの照り焼きと、ほうれん草のおひたし、豆腐の味噌汁にしますわ。\n買うものは鶏むね2枚とほうれん草1束だけです。", "2026-12-04T23:10:00Z", 0.21) \
    + turn("2026-12-04T23:12:00Z", "照り焼きのたれの分量も", "", [],
    "醤油・みりん・酒を大さじ2ずつ、砂糖を大さじ1ですわ。焼いた鶏に絡めて1分煮詰めれば出来上がりです。", "2026-12-04T23:13:00Z", 0.12)
S["hestia-0002"] = turn("2026-12-02T11:00:00Z", "筋トレの量を見直したい。スクワットがきつい",
    "続く量を正としましょう。", [],
    "スクワットを 5×3 から 5×2 に下げ、重さはそのままにしますわ。次の記録で様子を見ましょう。", "2026-12-02T11:01:00Z", 0.18)
S["hestia-0003"] = turn("2026-11-30T03:00:00Z", "年末の大掃除の分担を考えて",
    "去年の分担を見ますわね。", [],
    "換気扇はご自身、窓は子どもたち、冷蔵庫は空にする日を先に決めますわ。me/年末の大掃除 に書きました。", "2026-11-30T03:02:00Z", 0.2)

# いつまじラジオ: 指示役は作業者を裏で走らせ（run_in_background）、返事を締めた（result が出た）が、
# runner（claude）は作業者を待って生きている。作業者の中（parent_tool_use_id つき）は DaVinci を動かし続けている
def sub_tool(at, parent, i, name, input_): return {"type": "assistant", "timestamp": at, "parent_tool_use_id": parent,
                                                   "message": {"role": "assistant", "content": [
                                                       {"type": "tool_use", "id": i, "name": name, "input": input_}]}}
def sub_result(at, parent, i, s): return {"type": "user", "timestamp": at, "parent_tool_use_id": parent,
                                          "message": {"role": "user", "content": [
                                              {"type": "tool_result", "tool_use_id": i, "content": [{"type": "text", "text": s}]}]}}
S["radio"] = [
    req("2026-12-05T01:58:00Z", "#44 を書き出して。21分あたりの雑談はカットで"), init(),
    text("2026-12-05T01:58:20Z", "引き継ぎを読みましたわ。カットの範囲を確かめてから、作業者に書き出しを頼みますわね。"),
    tool_use("2026-12-05T01:58:30Z", "rt1", "Bash", {"description": "素材の場所を確かめる", "command": "ls"}),
    tool_result("2026-12-05T01:58:31Z", "rt1", "ep44.drp"),
    {"type": "assistant", "timestamp": "2026-12-05T01:59:00Z", "parent_tool_use_id": None,
     "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "w-r1", "name": "Agent",
       "input": {"description": "#44 を書き出す", "prompt": "21:00〜21:40 を切って、いつもの設定で書き出す", "run_in_background": True}}]}},
    tool_result("2026-12-05T01:59:01Z", "w-r1", "Async agent launched successfully."),
    text("2026-12-05T01:59:10Z", "書き出しは作業者に任せましたわ。終わったらお知らせしますね。"),
    result("書き出しは作業者に任せましたわ。終わったらお知らせしますね。", 0.4),
    sub_tool("2026-12-05T02:02:00Z", "w-r1", "rs1", "mcp__DaVinci_Resolve__run_script", {"script": "cut 21:00-21:40"}),
    sub_result("2026-12-05T02:02:05Z", "w-r1", "rs1", "ok"),
    sub_tool("2026-12-05T02:10:40Z", "w-r1", "rs2", "mcp__DaVinci_Resolve__run_script", {"script": "render status"}),
    sub_result("2026-12-05T02:10:50Z", "w-r1", "rs2", "rendering 64%"),
]

# かけら帳のタスク（指示役が za-task で作った作業者の会話）。#3 は動いている・#2 は 10分前に済んだ
S["kakera-cho-t2"] = [
    req("2026-12-05T01:48:00Z", "設定画面の「出すカレンダー」の並びを名前順にしてください。\n受け入れ条件: make unit が通る・make snap SCENE=settings の PNG で名前順。AGENTS.md を読み、日本語で報告"),
    init(), text("2026-12-05T01:48:20Z", "AGENTS.md を読みましたわ。CalendarFilter の並びを直します。"),
    tool_use("2026-12-05T01:49:00Z", "tk2a", "Edit", {"file_path": "ios/Core/CalendarFilter.swift"}),
    tool_result("2026-12-05T01:50:00Z", "tk2a", "ok"),
    tool_use("2026-12-05T01:51:00Z", "tk2b", "Bash", {"description": "make unit", "command": "make unit"}),
    tool_result("2026-12-05T01:58:00Z", "tk2b", "52 passed"),
    text("2026-12-05T02:01:00Z", "直しました。make unit → 52 passed・make snap SCENE=settings → PNG・commit 5c8e2a1"),
    result("直しました。make unit → 52 passed・make snap SCENE=settings → PNG・commit 5c8e2a1", 0.31),
    exit_("2026-12-05T02:02:00Z"),
]
S["kakera-cho-t3"] = [
    req("2026-12-05T02:05:00Z", "写真の読み込み中に灰色の枠を出す。\n決めたこと: 枠の色は既存の placeholder 色・角丸 8pt\n受け入れ条件: make unit・make snap SCENE=editor.loading-photo の PNG。AGENTS.md を読み、日本語で報告"),
    init(), text("2026-12-05T02:05:30Z", "AGENTS.md を読みましたわ。EditorView の読み込み中の表示を探しています。"),
    tool_use("2026-12-05T02:06:00Z", "tk3a", "Grep", {"pattern": "isLoadingPhoto"}),
    tool_result("2026-12-05T02:06:10Z", "tk3a", "ios/App/EditorView.swift"),
    req("2026-12-05T02:08:00Z", "枠は点線にしてほしい"),
    text("2026-12-05T02:08:20Z", "承知しましたわ。点線の枠にします。"),
    tool_use("2026-12-05T02:09:00Z", "tk3b", "Edit", {"file_path": "ios/App/EditorView.swift"}),
    tool_result("2026-12-05T02:09:30Z", "tk3b", "ok"),
    tool_use("2026-12-05T02:10:00Z", "tk3c", "Bash", {"description": "make unit", "command": "make unit"}),
]
# #4 は依頼主が座の「止める」で止めた（za-stopped）。止めたのは 40分前なので、選んだときだけ一覧に出る
S["kakera-cho-t4"] = [
    req("2026-12-05T01:20:00Z", "一覧の並び替えをドラッグでできるようにする。\n受け入れ条件: make unit・make snap の PNG。AGENTS.md を読み、日本語で報告"),
    init(), text("2026-12-05T01:20:30Z", "AGENTS.md を読みましたわ。一覧の並びを持っている所を探しています。"),
    tool_use("2026-12-05T01:21:00Z", "tk4a", "Grep", {"pattern": "onMove"}),
    tool_result("2026-12-05T01:21:10Z", "tk4a", "ios/App/ListScreen.swift"),
    text("2026-12-05T01:28:00Z", "ListScreen に onMove を足すところですわ。並びの保存先を決めています。"),
    tool_use("2026-12-05T01:31:00Z", "tk4b", "Edit", {"file_path": "ios/App/ListScreen.swift"}),
    {"type": "za-stopped", "key": "kakera-cho-t4", "at": "2026-12-05T01:32:00Z", "by": "user"},
    {"type": "za-exit", "key": "kakera-cho-t4", "at": "2026-12-05T01:32:00Z", "code": 143},
]
# 指示役の会話にも、タスク #2 の報告（座が指示役を起こした・from: task）と、
# za-task を呼んだ Bash の行と「タスクにしましたわ」を足す
S["kakera-cho"] = S["kakera-cho"] + [
    dict(req("2026-12-05T02:02:05Z", "タスク #2（出すカレンダーを名前順に）が終わりました。報告:\n直しました。make unit → 52 passed・make snap SCENE=settings → PNG・commit 5c8e2a1"),
         **{"from": "task", "task": 2}),
    init(), text("2026-12-05T02:02:20Z", "タスク #2 の報告を受け取りましたわ。名前順になったのを PNG で確かめました。"),
    result("タスク #2 の報告を受け取りましたわ。名前順になったのを PNG で確かめました。", 0.05),
    exit_("2026-12-05T02:02:30Z"),
    req("2026-12-05T02:04:00Z", "写真の読み込み中が真っ白で不安。何か出して"),
    init(), text("2026-12-05T02:04:20Z", "引き継ぎを読みましたわ。灰色の枠を出すよう作業者に頼みますわね。"),
    tool_use("2026-12-05T02:04:40Z", "lk1", "Bash", {"description": "タスクを作る（読み込み中の枠）", "command": "za-task new --tanto kakera-cho --title \"写真の読み込み中に枠を出す\" --prompt-file /tmp/t3.md"}),
    tool_result("2026-12-05T02:04:41Z", "lk1", "タスク #3 を作りました（kakera-cho-t3）"),
    text("2026-12-05T02:04:50Z", "タスクにしましたわ（左の一覧から開けます）。作業者が動いている間も、ここで話しかけてくださって大丈夫です。"),
    result("タスクにしましたわ（左の一覧から開けます）。作業者が動いている間も、ここで話しかけてくださって大丈夫です。", 0.12),
    exit_("2026-12-05T02:05:00Z"),
]

for key, lines in S.items():
    # 空の opening（続きの依頼）は落とす
    lines = [l for l in lines if not (l.get("type") == "assistant" and l["message"]["content"][0].get("text") == "")]
    with open(os.path.join(OUT, f"{key}.jsonl"), "w") as f:
        for l in lines: f.write(json.dumps(l, ensure_ascii=False) + "\n")
with open(os.path.join(OUT, "alive.txt"), "w") as f:
    f.write("podcast\ntechou\nkakera-cho-t3\nradio\n")
print("wrote", len(S), "files to", OUT)
