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
# claude は stream-json の入出力（--input-format stream-json）で起こし、標準入力を開けたままにする。
# 依頼は stdin に user 行（{"type":"user","message":{...}}）で渡す。世話役（runner の中の python）が
# claude の stdout を jsonl に足しながら、次のように受け箱（座 → <キー>.inbox/）の依頼を渡す:
#   - ターン中（最後の result の後に assistant・user・stream_event などが来た）は、inbox-hook.sh を
#     PostToolUse・Stop のフックとして渡してあるので「次の区切り」で受け取らせる（{"type":"za-inject",...}）
#   - 手が空いている（result の後に新しいターンが始まっていない）間は、世話役が 0.5 秒ごとに受け箱を見て、
#     あれば inbox-hook.sh --drain で取り出し、新しい user 行として stdin へ書く。指示役が Agent・Bash を
#     run_in_background で起こしてターンを終えた後（裏の作業はまだ走っていて、届く PostToolUse は
#     サブエージェントの分なのでフックは素通りする）も、受け箱の依頼がすぐ指示役に届く
#   - 手が空いている・裏の作業（background_tasks_changed の tasks）が 0・受け箱が空、が続けて 3 秒
#     保たれたら stdin を閉じる。claude はそれで終わり、その終了コードが runner の code になる
# claude が終わった後にまだ受け箱が残っていたら（閉じた後に届いた分など）、それをまとめて新しい依頼として
# --resume で回し直す（同じ世話役で）。pid ファイルはその間ずっと持つ。
#
# 止める: 座が runner の pid に SIGTERM を送ると、claude とその子（claude は自分のプロセスグループで起こすので
# グループごと）を止め、jsonl に {"type":"za-stopped","key":…,"at":…,"by":"user"} を足し、受け箱の残りは
# <キー>.inbox/stopped/ へ除けて（--resume で回し直さない）、za-exit を書いて終わる（pid ファイルは trap で消える）。
#
# タスク（キーが <担当>-t<番号>・za-task が作る）は、終わったら za-task finished で報告を指示役の会話に渡す。
# runner を起こすのはいつも座（sandbox の外）。za-task は起こし依頼のファイルを書くだけ。

# 世話役: claude を stream-json の入出力で起こし、stdout を jsonl に足し、手が空いている間は受け箱を stdin へ渡し、
# 用が無くなったら stdin を閉じる。引数は claude の在りかと引数。終了コードは claude のもの。
# 環境: ZA_REQ（最初の依頼）・ZA_LOG・ZA_ERRLOG・ZA_HOOK（inbox-hook.sh）・ZA_INBOX・ZA_STATE_DIR・ZA_KEY・ZA_SID
# shellcheck disable=SC2016
SUPERVISOR='
import json, os, queue, signal, subprocess, sys, threading, time

POLL = 0.5          # 手が空いている間に受け箱を見る間隔
QUIET = 3          # stdin を閉じるまでに静かであってほしい秒数
NOTICE_WAIT = 60    # 裏の作業の終わりの知らせ（task_notification）の後、ターンが始まらないまま待つ上限

log_path = os.environ["ZA_LOG"]
inbox = os.environ["ZA_INBOX"]
hook = os.environ["ZA_HOOK"]

errlog = open(os.environ["ZA_ERRLOG"], "ab")

# 止める（runner から SIGTERM）: claude を自分のプロセスグループで起こしてあるので、グループごと止める
# （Bash の道具・作業者など claude の子も一緒に）。5秒で終わらなければ SIGKILL
proc = None
stopping = None     # 止め始めた時刻
def kill_group(sig):
    if proc is None:
        return
    try:
        os.killpg(proc.pid, sig)
    except OSError:
        pass
def on_term(signum, frame):
    global stopping
    if stopping is not None:
        return
    stopping = time.monotonic()
    kill_group(signal.SIGTERM)
    def hard():
        time.sleep(5)
        kill_group(signal.SIGKILL)
    threading.Thread(target=hard, daemon=True).start()
signal.signal(signal.SIGTERM, on_term)

try:
    proc = subprocess.Popen(sys.argv[1:], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errlog,
                            start_new_session=True)
except OSError as e:
    errlog.write(("claude を起こせません: %s\n" % e).encode()); errlog.flush()
    sys.exit(127)
if stopping is not None:   # 起こす前に止められた
    stopping = None
    on_term(signal.SIGTERM, None)

lines = queue.Queue()
def reader():
    for raw in proc.stdout:
        lines.put(raw)
    lines.put(None)
threading.Thread(target=reader, daemon=True).start()

out = open(log_path, "a", encoding="utf-8")
def keep(s):
    out.write(s + "\n"); out.flush()

stdin_open = True
def send(text):
    global stdin_open
    msg = {"type": "user", "message": {"role": "user", "content": text}}
    try:
        proc.stdin.write((json.dumps(msg, ensure_ascii=False) + "\n").encode("utf-8"))
        proc.stdin.flush()
        return True
    except (BrokenPipeError, OSError, ValueError):
        stdin_open = False
        return False

def close_stdin():
    global stdin_open
    stdin_open = False
    try:
        proc.stdin.close()
    except (BrokenPipeError, OSError):
        pass

def inbox_has():
    try:
        return any(n.endswith(".txt") and not n.startswith(".") for n in os.listdir(inbox))
    except OSError:
        return False

def drain():
    try:
        r = subprocess.run([sys.executable, hook, "--drain"], stdout=subprocess.PIPE, stderr=errlog)
        return r.stdout.decode("utf-8", "replace")
    except OSError:
        return ""

idle = False          # 最後の result の後に新しいターンが始まっていない
bg = 0                # 裏の作業の数（background_tasks_changed の tasks の長さ）
notice_at = None      # task_notification を受けてターンの始まりを待っている（その時刻）
quiet_since = None
send(os.environ["ZA_REQ"])

while True:
    try:
        raw = lines.get(timeout=POLL)
    except queue.Empty:
        raw = b""
    if raw is None:
        break
    if stopping is not None and time.monotonic() - stopping > 7:
        break   # claude の外へ逃げた子が stdout を握ったままでも、いつまでも待たない
    s = raw.decode("utf-8", "replace").rstrip("\n") if raw else ""
    if s:
        try:
            obj = json.loads(s)
        except Exception:
            obj = None
        if not isinstance(obj, dict):
            keep(s)
        else:
            t = obj.get("type")
            sub = obj.get("subtype")
            if t == "result":
                idle = True; notice_at = None
            elif t == "system" and sub == "background_tasks_changed":
                tasks = obj.get("tasks")
                bg = len(tasks) if isinstance(tasks, list) else 0
            elif t == "task_notification" or (t == "system" and sub == "task_notification"):
                # この後 claude が自分で1ターン回す。始まるまでは手が空いているとみなさない
                if idle:
                    idle = False; notice_at = time.monotonic()
            elif t in ("assistant", "user", "stream_event"):
                idle = False; notice_at = None
            # stream_event は文の断片（最上位の text_delta）だけ残す。thinking_delta・input_json_delta・
            # 下位（作業者の中）の分・message_start/stop などは jsonl を太らせるだけなので書かない
            if t == "stream_event":
                event = obj.get("event") or {}
                delta = event.get("delta") or {}
                if (event.get("type") == "content_block_delta" and delta.get("type") == "text_delta"
                        and obj.get("parent_tool_use_id") is None):
                    keep(s)
            else:
                keep(s)
    if stopping is not None:
        if stdin_open:
            close_stdin()
        continue
    if not stdin_open:
        continue
    now = time.monotonic()
    if notice_at is not None and not idle and now - notice_at > NOTICE_WAIT:
        idle = True; notice_at = None   # 知らせの後ターンが始まらなかった。閉じられなくならないように戻す
    if not idle:
        quiet_since = None
        continue
    # 手が空いている: 受け箱を見る（ターン中はフックに任せ、触らない）
    if inbox_has():
        quiet_since = None
        text = drain()   # jsonl に za-request／za-inject を書き、本文を返す
        if text and send(text):
            idle = False
        continue
    if bg > 0:
        quiet_since = None
        continue
    if quiet_since is None:
        quiet_since = now
    elif now - quiet_since >= QUIET:
        close_stdin()

if stdin_open:
    close_stdin()
try:
    rc = proc.wait(timeout=8 if stopping is not None else None)
except subprocess.TimeoutExpired:
    kill_group(signal.SIGKILL)
    rc = proc.wait()
if stopping is not None:
    kill_group(signal.SIGKILL)   # グループに残った子（claude が先に終わった後の道具など）も
    sys.exit(143)
sys.exit(128 - rc if rc < 0 else rc)
'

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
  # 止める（座から SIGTERM）: 世話役に伝えて claude をグループごと止めさせ、起こし直しのループに入らない
  ZA_STOPPED=0; ZA_SUP=""
  trap 'ZA_STOPPED=1; [ -n "${ZA_SUP}" ] && kill -TERM "${ZA_SUP}" 2>/dev/null' TERM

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
  while [ "${ZA_STOPPED}" = 0 ]; do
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
    # 依頼は引数に置かず stdin で渡す（「--task …」のように -- で始まる依頼もオプションと読まれない）
    args+=(--input-format stream-json --output-format stream-json --verbose --include-partial-messages)

    code=0
    cd "${workdir}" || code=97
    if [ "${code}" = 0 ]; then
      # 裏で起こして wait する（前で走らせると、終わるまで SIGTERM の trap が動かない）
      ZA_SID="${sid}" ZA_REQ="${req}" ZA_LOG="${log}" ZA_ERRLOG="${state}/${key}.err.log" ZA_HOOK="${hook}" \
        ZA_INBOX="${inboxdir}" python3 -u -c "${SUPERVISOR}" "${ZA_CLAUDE:-claude}" "${args[@]}" &
      ZA_SUP=$!
      [ "${ZA_STOPPED}" = 1 ] && kill -TERM "${ZA_SUP}" 2>/dev/null
      wait "${ZA_SUP}"; code=$?
      # trap で wait が途中で戻ったら、世話役が本当に終わるまで待ち直す
      while kill -0 "${ZA_SUP}" 2>/dev/null; do wait "${ZA_SUP}"; code=$?; done
      ZA_SUP=""
    fi
    [ "${ZA_STOPPED}" = 1 ] && break

    # claude が終わった後、受け箱に残りがあれば（stdin を閉じた後に届いた分など・取りこぼしの保険）まとめて
    # 新しい依頼にして --resume で回す（同じ世話役で）。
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

  if [ "${ZA_STOPPED}" = 1 ]; then
    code=143
    printf '{"type":"za-stopped","key":"%s","at":"%s","by":"user"}\n' "${key}" "$(date -u +%FT%TZ)" >> "${log}"
    # 受け箱の残りは渡さない（座が起こし直さないよう除けておく・消さない）
    if [ -d "${inboxdir}" ]; then
      find "${inboxdir}" -maxdepth 1 -type f -name '*.txt' ! -name '.*' 2>/dev/null | while IFS= read -r f; do
        mkdir -p "${inboxdir}/stopped" && mv "${f}" "${inboxdir}/stopped/" 2>/dev/null
      done
    fi
  fi
  printf '{"type":"za-exit","key":"%s","at":"%s","code":%d}\n' "${key}" "$(date -u +%FT%TZ)" "${code}" >> "${log}"

  # タスク（<担当>-t<番号>）なら、終わりの報告を指示役の会話に渡す。za-task finished は runner を直接起こさず、
  # 走っていれば受け箱へ・いなければ座への起こし依頼（~/.config/za/launch/）を書くだけ（sandbox の中から起こさない）
  if [[ "${key}" =~ -t[0-9]+$ ]] && [ -f "${hookdir}/za-task" ]; then
    python3 "${hookdir}/za-task" finished --key "${key}" --code "${code}" >> "${state}/${key}.err.log" 2>&1 || true
  fi
}

main "$@"
