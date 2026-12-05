#!/bin/bash
# 擬似の claude（テスト用・本物の使用量を使わない）。stream-json らしい行を数秒かけて出す。
#   FAKE_CLAUDE_DELAY  1歩の秒数（既定 1）
#   FAKE_CLAUDE_END    最後の目印（既定 【済み】擬似 0.0.1）
sid=""; prev=""; req=""
for a in "$@"; do
  case "${prev}" in --session-id|--resume) sid="${a}" ;; esac
  prev="${a}"; req="${a}"
done
d="${FAKE_CLAUDE_DELAY:-1}"
end="${FAKE_CLAUDE_END:-【済み】擬似 0.0.1}"
ts() { date -u +%FT%T.000Z; }
echo "{\"type\":\"system\",\"subtype\":\"init\",\"cwd\":\"$(pwd)\",\"session_id\":\"${sid}\"}"
sleep "${d}"
echo "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"引き継ぎを読みましたわ。作業者に頼みますわね。\"}]},\"parent_tool_use_id\":null,\"session_id\":\"${sid}\",\"timestamp\":\"$(ts)\"}"
echo "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"tool_use\",\"id\":\"toolu_fake1\",\"name\":\"Agent\",\"input\":{\"description\":\"擬似の作業\",\"prompt\":\"擬似の依頼\"}}]},\"parent_tool_use_id\":null,\"session_id\":\"${sid}\",\"timestamp\":\"$(ts)\"}"
sleep "${d}"; sleep "${d}"
echo "{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[{\"tool_use_id\":\"toolu_fake1\",\"type\":\"tool_result\",\"content\":[{\"type\":\"text\",\"text\":\"直しました。commit abc1234\"}]}]},\"parent_tool_use_id\":null,\"session_id\":\"${sid}\",\"timestamp\":\"$(ts)\"}"
sleep "${d}"
echo "{\"type\":\"assistant\",\"message\":{\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"出しましたわ。\\n${end}\"}]},\"parent_tool_use_id\":null,\"session_id\":\"${sid}\",\"timestamp\":\"$(ts)\"}"
echo "{\"type\":\"result\",\"subtype\":\"success\",\"result\":\"出しましたわ。\\n${end}\",\"duration_ms\":4000,\"total_cost_usd\":0.12,\"is_error\":false,\"session_id\":\"${sid}\"}"
