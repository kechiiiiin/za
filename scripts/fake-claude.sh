#!/bin/bash
# 擬似の claude（テスト用・本物の使用量を使わない）。stream-json らしい行を数秒かけて出す。
#   FAKE_CLAUDE_DELAY  1歩の秒数（既定 1）
#   FAKE_CLAUDE_END    最後の目印（既定 【済み】擬似 0.0.1）
#   FAKE_SLEEP         途中（道具の tool_result の後、フックを呼ぶ前）にもう少し待つ秒数（既定 0）。
#                      受け箱にテストが2件目を置く時間を作るためのもの
#   FAKE_EOF_FILE・FAKE_LINGER  標準入力が閉じたらその印を置き、終わる前にもう少し待つ秒数（既定 0）
#   --include-partial-messages が渡されたら、文の前に stream_event（text_delta 数個）と
#   道具（Bash・Read）の tool_use/tool_result も出す
#   --settings '<JSON>' が渡されたら、PostToolUse の後と Stop の前にそのフックの command を呼ぶ
#   （座の inbox-hook.sh を本物の claude と同じ呼び方で擬似的に試す）
# FAKE_CLAUDE_ARGS_FILE が立っていたら、渡された引数をそのまま1行ずつ書き出す（--chrome が渡るかのテスト用）
# --input-format stream-json が渡されたら（runner はいつもこれ）、依頼を標準入力の user 行
# （{"type":"user","message":{"role":"user","content":…}}）で1行ずつ読み、1行ごとに1ターン回して result を出す。
# 標準入力が閉じたら終わる（exit 0）。渡されなければ最後の引数を依頼として1ターンだけ回す
# FAKE_PID_FILE が立っていたら、子（sleep）を1つ裏で起こし、「自分の pid 子の pid」を1行で書き出す
# （runner の止める処理が claude の子までグループごと止めるかのテスト用）
[ -n "${FAKE_CLAUDE_ARGS_FILE:-}" ] && printf '%s\n' "$@" > "${FAKE_CLAUDE_ARGS_FILE}"
if [ -n "${FAKE_PID_FILE:-}" ]; then
  sleep 120 </dev/null >/dev/null 2>&1 &
  echo "$$ $!" > "${FAKE_PID_FILE}"
fi
sid=""; prev=""; req=""; partial=0; settings=""; stream_in=0
for a in "$@"; do
  case "${prev}" in
    --session-id|--resume) sid="${a}" ;;
    --settings) settings="${a}" ;;
  esac
  [ "${a}" = "--include-partial-messages" ] && partial=1
  [ "${prev}" = "--input-format" ] && [ "${a}" = "stream-json" ] && stream_in=1
  prev="${a}"; req="${a}"
done
d="${FAKE_CLAUDE_DELAY:-1}"
end="${FAKE_CLAUDE_END:-【済み】擬似 0.0.1}"
ts() { date -u +%FT%T.000Z; }

# --settings の JSON から、そのイベントのフックの command を取り出す（無ければ空）
# FAKE_NO_HOOKS=1 のときは --settings を無視する（runner.sh が「claude が終わった後に受け箱へ
# 残った分」を拾って --resume で回すことを、競合なしに確かめるためのテスト用の切り替え）
hook_cmd() {
  [ "${FAKE_NO_HOOKS:-0}" != 1 ] || return 0
  [ -n "${settings}" ] || return 0
  SETTINGS_JSON="${settings}" HOOK_EVENT="$1" python3 -c '
import json, os
try:
    d = json.loads(os.environ["SETTINGS_JSON"])
    print(d["hooks"][os.environ["HOOK_EVENT"]][0]["hooks"][0]["command"])
except Exception:
    pass
'
}

# フックを本物の claude と同じ形（フック入力 JSON を標準入力）で呼ぶ。出力（1行 JSON）をそのまま返す
call_hook() { # event [extra-json-fields （先頭に , が要る）]
  local event="$1" extra="${2:-}"
  local cmd; cmd="$(hook_cmd "${event}")"
  [ -n "${cmd}" ] || return 0
  printf '{"hook_event_name":"%s"%s}' "${event}" "${extra}" | "${cmd}" 2>/dev/null
}

# 文を流す: partial のときは stream_event の text_delta を数個（python3 で文字単位に切る。
# bash の ${v:a:b} は UTF-8 の文字の途中で切れることがあるため使わない）→ 完成版の assistant
stream_text() {
  local text="$1"
  if [ "${partial}" = 1 ]; then
    PYSID="${sid}" PYTEXT="${text}" python3 -c '
import json, os
sid = os.environ["PYSID"]; text = os.environ["PYTEXT"]
print(json.dumps({"type": "stream_event", "parent_tool_use_id": None, "session_id": sid,
                  "event": {"type": "message_start"}}, ensure_ascii=False))
n = 3
step = max(1, -(-len(text) // n))
for i in range(0, len(text), step):
    piece = text[i:i + step]
    print(json.dumps({"type": "stream_event", "parent_tool_use_id": None, "session_id": sid,
                      "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": piece}}},
                     ensure_ascii=False))
' | while IFS= read -r line; do echo "${line}"; sleep 0.2; done
  fi
  ZA_TXT="${text}" ZA_SID2="${sid}" ZA_TS2="$(ts)" python3 -c '
import json, os
print(json.dumps({"type": "assistant", "parent_tool_use_id": None, "session_id": os.environ["ZA_SID2"],
                  "timestamp": os.environ["ZA_TS2"],
                  "message": {"role": "assistant", "content": [{"type": "text", "text": os.environ["ZA_TXT"]}]}},
                 ensure_ascii=False))'
}

echo "{\"type\":\"system\",\"subtype\":\"init\",\"cwd\":\"$(pwd)\",\"session_id\":\"${sid}\"}"

# 1ターン: 依頼（$req）を受けて、最後に result を出す
turn() {
  local req="$1"
# 指示役のふり: 依頼に「【タスクにして】」があれば、Bash で za-task new を呼んでタスクを作り、すぐ終わる。
# タイトルは目印の後ろの文（無ければ「擬似のタスク」）。担当 id は runner が export する ZA_KEY
if [[ "${req}" == *"【タスクにして】"* ]]; then
  title="${req#*【タスクにして】}"; title="${title%%$'\n'*}"; [ -n "${title}" ] || title="擬似のタスク"
  stream_text "作業者に頼みますわね。"
  ZA_T="${title}" ZA_SID3="${sid}" ZA_TS3="$(ts)" python3 -c '
import json, os
cmd = "za-task new --tanto " + os.environ.get("ZA_KEY", "") + " --title \"" + os.environ["ZA_T"] + "\" --prompt-file /tmp/x.md"
print(json.dumps({"type": "assistant", "parent_tool_use_id": None, "session_id": os.environ["ZA_SID3"],
                  "timestamp": os.environ["ZA_TS3"],
                  "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "toolu_zatask", "name": "Bash",
                              "input": {"description": "タスクを作る", "command": cmd}}]}}, ensure_ascii=False))'
  out="$(za-task new --tanto "${ZA_KEY:-}" --title "${title}" --prompt "擬似の作業: ${title}。終わったら報告してください" 2>&1)"
  ZA_OUT="${out}" ZA_SID3="${sid}" ZA_TS3="$(ts)" python3 -c '
import json, os
print(json.dumps({"type": "user", "parent_tool_use_id": None, "session_id": os.environ["ZA_SID3"],
                  "timestamp": os.environ["ZA_TS3"],
                  "message": {"role": "user", "content": [{"type": "tool_result", "tool_use_id": "toolu_zatask",
                              "is_error": False, "content": [{"type": "text", "text": os.environ["ZA_OUT"]}]}]}},
                 ensure_ascii=False))'
  stream_text "タスクにしましたわ（${out}）。"
  ZA_R="タスクにしましたわ（${out}）。" ZA_SID3="${sid}" python3 -c '
import json, os
print(json.dumps({"type": "result", "subtype": "success", "result": os.environ["ZA_R"], "duration_ms": 500,
                  "total_cost_usd": 0.01, "is_error": False, "session_id": os.environ["ZA_SID3"]}, ensure_ascii=False))'
  return 0
fi
sleep "${d}"
stream_text "引き継ぎを読みましたわ。まず道具を使い、それから作業者に頼みますわね。"
if [ "${partial}" = 1 ]; then
  echo "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"toolu_bash1\",\"name\":\"Bash\",\"input\":{\"description\":\"make build\",\"command\":\"make build\"}}]},\"parent_tool_use_id\":null,\"session_id\":\"${sid}\",\"timestamp\":\"$(ts)\"}"
  sleep "${d}"
  echo "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"tool_use_id\":\"toolu_bash1\",\"type\":\"tool_result\",\"is_error\":false,\"content\":[{\"type\":\"text\",\"text\":\"build: ok\"}]}]},\"parent_tool_use_id\":null,\"session_id\":\"${sid}\",\"timestamp\":\"$(ts)\"}"
  echo "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"toolu_read1\",\"name\":\"Read\",\"input\":{\"file_path\":\"AGENTS.md\"}}]},\"parent_tool_use_id\":null,\"session_id\":\"${sid}\",\"timestamp\":\"$(ts)\"}"
  sleep "${d}"
  echo "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"tool_use_id\":\"toolu_read1\",\"type\":\"tool_result\",\"is_error\":false,\"content\":[{\"type\":\"text\",\"text\":\"# 決まり\"}]}]},\"parent_tool_use_id\":null,\"session_id\":\"${sid}\",\"timestamp\":\"$(ts)\"}"
fi
echo "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"toolu_fake1\",\"name\":\"Agent\",\"input\":{\"description\":\"擬似の作業\",\"prompt\":\"擬似の依頼\"}}]},\"parent_tool_use_id\":null,\"session_id\":\"${sid}\",\"timestamp\":\"$(ts)\"}"
sleep "${d}"; sleep "${d}"
echo "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"tool_use_id\":\"toolu_fake1\",\"type\":\"tool_result\",\"content\":[{\"type\":\"text\",\"text\":\"直しました。commit abc1234\"}]}]},\"parent_tool_use_id\":null,\"session_id\":\"${sid}\",\"timestamp\":\"$(ts)\"}"

# ここが「次の区切り」（道具の tool_result の後）。FAKE_SLEEP で少し延ばしてから PostToolUse を呼ぶ
sleep "${FAKE_SLEEP:-0}"
post_out="$(call_hook PostToolUse)"
if [ -n "${post_out}" ]; then
  ctx="$(POST_JSON="${post_out}" python3 -c '
import json, os
try:
    d = json.loads(os.environ["POST_JSON"])
    print(d.get("hookSpecificOutput", {}).get("additionalContext", ""))
except Exception:
    pass
')"
  if [ -n "${ctx}" ]; then
    stream_text "次の依頼を途中で受け取りましたわ。\n${ctx}"
  fi
fi

sleep "${d}"

# 止まる前に Stop フックを呼ぶ。block なら受け取った旨を出して、もう一度呼ぶ（二度目は block されない想定）
stop_out="$(call_hook Stop ',"stop_hook_active":false')"
if [ -n "${stop_out}" ]; then
  decision="$(STOP_JSON="${stop_out}" python3 -c '
import json, os
try:
    print(json.loads(os.environ["STOP_JSON"]).get("decision", ""))
except Exception:
    pass
')"
  if [ "${decision}" = "block" ]; then
    reason="$(STOP_JSON="${stop_out}" python3 -c '
import json, os
try:
    print(json.loads(os.environ["STOP_JSON"]).get("reason", ""))
except Exception:
    pass
')"
    stream_text "止まる前に受け取りましたわ。\n${reason}"
    call_hook Stop ',"stop_hook_active":true' >/dev/null
  fi
fi

stream_text "$(printf '出しましたわ。\n%s' "${end}")"
echo "{\"type\":\"result\",\"subtype\":\"success\",\"result\":\"出しましたわ。\\n${end}\",\"duration_ms\":4000,\"total_cost_usd\":0.12,\"is_error\":false,\"session_id\":\"${sid}\"}"
}

if [ "${stream_in}" = 1 ]; then
  # 依頼は標準入力から。ターンの中の子（フック・za-task など）に標準入力を読ませないよう fd 3 に移す
  exec 3<&0 0</dev/null
  while IFS= read -r line <&3; do
    [ -n "${line}" ] || continue
    req="$(LINE="${line}" python3 -c '
import json, os
try:
    c = json.loads(os.environ["LINE"]).get("message", {}).get("content", "")
except Exception:
    c = ""
if isinstance(c, list):
    c = "".join(b.get("text", "") for b in c if isinstance(b, dict))
print(c, end="")
')"
    turn "${req}"
  done
  # 標準入力が閉じた。FAKE_EOF_FILE があれば印を置き、FAKE_LINGER 秒待ってから終わる
  # （閉じた後・終わる前に受け箱へ届いた分を runner が --resume で回し直すことを試すため）
  [ -n "${FAKE_EOF_FILE:-}" ] && : > "${FAKE_EOF_FILE}"
  sleep "${FAKE_LINGER:-0}"
  exit 0
fi
turn "${req}"
