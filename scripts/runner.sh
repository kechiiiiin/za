#!/bin/bash
# 座（za）の runner: 担当／ヘスティアの会話に依頼を1件渡す。座が切り離して起こす（座が終わっても走り続ける）。
#   runner.sh <会話キー> <workdir> <決まりファイル…> -- <依頼>
# 環境変数:
#   ZA_STATE_DIR  出来事の置き場（必須）。<キー>.jsonl に追記・<キー>.sid に会話 id・走っている間 <キー>.pid
#   ZA_VAULT      --add-dir に渡す（vault）
#   ZA_CLAUDE     claude の在りか（既定 claude）
#   ZA_MODEL      既定 opus
#   ZA_CHROME=1   claude に --chrome を足す（Claude in Chrome 拡張を使わせる）
#   ZA_NEW=1      会話を新しく始める（<キー>.new の目印があっても同じ）
#   ZA_FROM=task  最初の依頼がタスクの作業者からの知らせ（ZA_FROM_TASK に番号）。za-request に from・task を残し、
#                 座は利用者の吹き出しと分けて出す。claude には引き継がない
#   ZA_FROM=iphone 最初の依頼が iPhone から中継を通って届いたもの。za-request に from: iphone を残す（座が「iPhone から」と出す）
# 目印の行: {"type":"za-request",...,"text":依頼}・claude の stream-json・{"type":"za-exit","code":n}
# 決まりは会話の最初に記録され --resume では差し替わらない。決まりを直したら会話を始め直す。
#
# 走っている間に送った依頼（座 → <キー>.inbox/ の受け箱）は、inbox-hook.sh を PostToolUse・Stop の
# フックとして claude に渡し、走っている最中に「次の区切り」で受け取らせる（{"type":"za-inject",...}）。
# claude が終わった後に受け箱が残っていたら（フックが拾い損ねた分・agent_id 付きで素通りした分など）、
# それをまとめて新しい依頼として --resume で回し直す。pid ファイルはその間ずっと持つ。
#
# タスク（キーが <担当>-t<番号>・za-task が作る）は、終わったら za-task finished で報告を指示役の会話に渡す。
# runner を起こすのはいつも座（sandbox の外）。za-task は起こし依頼のファイルを書くだけ。

main() {
  set -uo pipefail
  local key="${1:?会話キー}"; shift
  local workdir="${1:?workdir}"; shift
  local rules=()
  while [ $# -gt 0 ] && [ "$1" != "--" ]; do rules+=("$1"); shift; done
  [ "${1:-}" = "--" ] && shift
  local req="${1:?依頼の本文}"

  local state="${ZA_STATE_DIR:?ZA_STATE_DIR}"
  # 送り手（最初の依頼だけに付く）。claude の Bash（za-task など）へは引き継がない
  local from="${ZA_FROM:-}" from_task="${ZA_FROM_TASK:-}"
  unset ZA_FROM ZA_FROM_TASK
  mkdir -p "${state}"
  export PATH="${HOME}/.local/bin:${HOME}/.anyenv/bin:${HOME}/.anyenv/envs/nodenv/shims:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

  local log="${state}/${key}.jsonl"
  ZA_PIDFILE="${state}/${key}.pid"   # trap は main を抜けた後に走るので local にしない
  local pidfile="${ZA_PIDFILE}"
  local sidfile="${state}/${key}.sid"
  local newflag="${state}/${key}.new"
  local inboxdir="${state}/${key}.inbox"

  # 同じキーで二重に走らせない
  if [ -s "${pidfile}" ] && kill -0 "$(head -n1 "${pidfile}")" 2>/dev/null; then
    echo "走っています: ${key}" >&2; exit 3
  fi
  echo "$$" > "${pidfile}"
  trap 'rm -f "${ZA_PIDFILE}"' EXIT

  local how=() sid
  if [ "${ZA_NEW:-0}" = 1 ] || [ -e "${newflag}" ] || [ ! -s "${sidfile}" ]; then
    sid="$(uuidgen | tr 'A-Z' 'a-z')"; echo "${sid}" > "${sidfile}"; how=(--session-id "${sid}")
    rm -f "${newflag}"
  else
    sid="$(head -n1 "${sidfile}")"; how=(--resume "${sid}")
  fi

  # フック（受け箱 → 走っている claude への差し込み）。runner と同じ場所にアプリに同梱される
  local hookdir hook settings
  hookdir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  hook="${hookdir}/inbox-hook.sh"
  settings="$(ZA_HOOK="${hook}" python3 -c '
import json, os
hook = os.environ["ZA_HOOK"]
cmd = {"type": "command", "command": hook}
print(json.dumps({"hooks": {
    "PostToolUse": [{"matcher": "*", "hooks": [cmd]}],
    "Stop": [{"hooks": [cmd]}],
}}, ensure_ascii=False))')"

  export ZA_STATE_DIR="${state}" ZA_KEY="${key}"
  # 同梱の za-task（タスクを作る受け口）を、指示役が Bash から名前だけで呼べるようにする
  export PATH="${hookdir}:${PATH}"

  local code=0 logged=0
  while :; do
    # 依頼の行（受け箱の残りから回すときは inbox-hook.sh --drain が書き済み）
    if [ "${logged}" = 0 ]; then
      ZA_KEY="${key}" ZA_SID="${sid}" ZA_REQ="${req}" ZA_AT="$(date -u +%FT%TZ)" \
        ZA_FROM_="${from}" ZA_FROM_TASK_="${from_task}" python3 -c '
import json, os
o = {"type": "za-request", "key": os.environ["ZA_KEY"], "sid": os.environ["ZA_SID"],
     "at": os.environ["ZA_AT"], "text": os.environ["ZA_REQ"]}
if os.environ.get("ZA_FROM_") == "task":
    o["from"] = "task"
    try:
        o["task"] = int(os.environ.get("ZA_FROM_TASK_") or 0)
    except ValueError:
        o["task"] = 0
elif os.environ.get("ZA_FROM_") == "iphone":
    o["from"] = "iphone"
print(json.dumps(o, ensure_ascii=False))' >> "${log}"
    fi

    local args=(-p "${how[@]}" --model "${ZA_MODEL:-opus}" --permission-mode auto --settings "${settings}")
    [ -n "${ZA_VAULT:-}" ] && args+=(--add-dir "${ZA_VAULT}")
    [ "${ZA_CHROME:-0}" = 1 ] && args+=(--chrome)
    if [ "${#rules[@]}" -gt 0 ]; then
      args+=(--append-system-prompt "$(cat "${rules[@]}")")
    fi
    # 依頼は -- の後ろに置く（「--task …」のように -- で始まる依頼をオプションと読ませない）
    args+=(--output-format stream-json --verbose --include-partial-messages -- "${req}")

    code=0
    cd "${workdir}" || code=97
    if [ "${code}" = 0 ]; then
      # stream_event は文の断片（最上位の text_delta）だけ残す。thinking_delta・input_json_delta・
      # 下位（作業者の中）の分・message_start/stop などは jsonl を太らせるだけなので書かない
      "${ZA_CLAUDE:-claude}" "${args[@]}" < /dev/null 2>> "${state}/${key}.err.log" | python3 -u -c '
import json, sys
for line in sys.stdin:
    s = line.rstrip("\n")
    if not s:
        continue
    try:
        obj = json.loads(s)
    except Exception:
        print(s, flush=True)
        continue
    if obj.get("type") == "stream_event":
        event = obj.get("event") or {}
        delta = event.get("delta") or {}
        if (event.get("type") == "content_block_delta" and delta.get("type") == "text_delta"
                and obj.get("parent_tool_use_id") is None):
            print(s, flush=True)
        continue
    print(s, flush=True)
' >> "${log}"
      code="${PIPESTATUS[0]}"
    fi

    # claude が終わった後、受け箱に残りがあれば（フックが拾い損ねた分）まとめて新しい依頼にして --resume で回す。
    # 取り出しと jsonl への記録（1件目は za-request・2件目からは za-inject、送り手の区別つき）は inbox-hook.sh --drain
    local combined=""
    if [ -n "$(find "${inboxdir}" -maxdepth 1 -type f -name '*.txt' ! -name '.*' 2>/dev/null | head -n1)" ]; then
      combined="$(ZA_SID="${sid}" python3 "${hook}" --drain 2>> "${state}/${key}.err.log" || true)"
    fi
    if [ -z "${combined}" ]; then
      break
    fi
    req="${combined}"
    logged=1
    how=(--resume "${sid}")
  done

  printf '{"type":"za-exit","key":"%s","at":"%s","code":%d}\n' "${key}" "$(date -u +%FT%TZ)" "${code}" >> "${log}"

  # タスク（<担当>-t<番号>）なら、終わりの報告を指示役の会話に渡す。za-task finished は runner を直接起こさず、
  # 走っていれば受け箱へ・いなければ座への起こし依頼（~/.config/za/launch/）を書くだけ（sandbox の中から起こさない）
  if [[ "${key}" =~ -t[0-9]+$ ]] && [ -f "${hookdir}/za-task" ]; then
    python3 "${hookdir}/za-task" finished --key "${key}" --code "${code}" >> "${state}/${key}.err.log" 2>&1 || true
  fi
}

main "$@"
