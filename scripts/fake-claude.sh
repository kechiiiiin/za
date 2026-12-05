#!/bin/bash
# 擬似の claude（テスト用・本物の使用量を使わない）。stream-json らしい行を数秒かけて出す。
#   FAKE_CLAUDE_DELAY  1歩の秒数（既定 1）
#   FAKE_CLAUDE_END    最後の目印（既定 【済み】擬似 0.0.1）
#   --include-partial-messages が渡されたら、文の前に stream_event（text_delta 数個）と
#   道具（Bash・Read）の tool_use/tool_result も出す
sid=""; prev=""; req=""; partial=0
for a in "$@"; do
  case "${prev}" in --session-id|--resume) sid="${a}" ;; esac
  [ "${a}" = "--include-partial-messages" ] && partial=1
  prev="${a}"; req="${a}"
done
d="${FAKE_CLAUDE_DELAY:-1}"
end="${FAKE_CLAUDE_END:-【済み】擬似 0.0.1}"
ts() { date -u +%FT%T.000Z; }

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
sleep "${d}"
stream_text "$(printf '出しましたわ。\n%s' "${end}")"
echo "{\"type\":\"result\",\"subtype\":\"success\",\"result\":\"出しましたわ。\\n${end}\",\"duration_ms\":4000,\"total_cost_usd\":0.12,\"is_error\":false,\"session_id\":\"${sid}\"}"
