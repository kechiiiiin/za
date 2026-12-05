#!/bin/bash
# 擬似の claude で、タスク（指示役が za-task で作る作業者の別の会話）を通す（make e2e の後半）。
# runner を起こすのはいつも座。za-task は起こし依頼（<設定>/launch/*.json）を書くだけ（sandbox の中から起こさない）。
#   1. 指示役に「【タスクにして】…」を送る → 指示役が za-task new を呼ぶ → 起こし依頼 → 座がタスクを起こす
#   2. タスクが走っている間に、指示役へ別の依頼を送れる・タスクに直接送った依頼は受け箱からタスクの会話に入る
#   3. タスクが終わると、指示役の会話に「タスク #1（…）が終わりました」がタスクからの知らせ（from: task）として届く
#   4. 座を閉じたまま指示役の runner だけで za-task new → 起こし依頼が溜まり、タスクは起きない。
#      座を開くと溜まった依頼でタスクを起こし、終わると指示役も座が起こして報告が届く（タスク #2）
#   5. 済んだタスクに座から直接送ると、そのタスクの会話に入る（--resume で起こす）
# 本物の claude・本物の設定（~/.config/za）・本物の stateDir には触らない。
set -euo pipefail
app="${1:?za.app の在りか}"
bin="${app}/Contents/MacOS/za"
res="${app}/Contents/Resources"
repo="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/za-e2e-task.XXXXXX")"
mkdir -p "${tmp}/config" "${tmp}/state" "${tmp}/work"
cat > "${tmp}/config/config.json" <<JSON
{"vaultRoot": "${repo}/Fixtures/vault", "rulesDir": "${repo}/Fixtures/rules", "stateDir": "${tmp}/state",
 "claudePath": "${repo}/scripts/fake-claude.sh"}
JSON
cat > "${tmp}/config/tanto.json" <<JSON
[{"id": "demo", "name": "擬似の担当", "workdir": "${tmp}/work", "rules": ["common.md"]}]
JSON
export ZA_CONFIG_DIR="${tmp}/config" ZA_HEADLESS=1 FAKE_CLAUDE_DELAY=1
S="${tmp}/state"
za=""
cleanup() {
  [ -n "${za}" ] && kill "${za}" 2>/dev/null || true
  for f in "${S}"/*.pid; do [ -e "$f" ] && kill "$(head -n1 "$f")" 2>/dev/null || true; done
}
fail() { echo "NG: $*"; cleanup; exit 1; }
st() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2],""))' "$1" "$2" 2>/dev/null || true; }
waitst() { # ファイル キー 期待 秒
  local i=0; while [ $i -lt $(( $4 * 10 )) ]; do [ "$(st "$1" "$2")" = "$3" ] && return 0; sleep 0.1; i=$((i+1)); done; return 1; }
waitgrep() { # 文字列 ファイル 秒
  local i=0; while [ $i -lt $(( $3 * 10 )) ]; do grep -qF -- "$1" "$2" 2>/dev/null && return 0; sleep 0.1; i=$((i+1)); done; return 1; }
launches() { find "${tmp}/config/launch" -maxdepth 1 -name '*.json' ! -name '.*' 2>/dev/null | wc -l | tr -d ' '; }
# 報告の行（本文に $1 を含む za-request／za-inject）が from: task・task: $2 か
fromtask() {
  python3 - "${S}/demo.jsonl" "$1" "$2" <<'PY'
import json, sys
path, needle, n = sys.argv[1], sys.argv[2], int(sys.argv[3])
for line in open(path, encoding="utf-8"):
    try:
        o = json.loads(line)
    except ValueError:
        continue
    if o.get("type") in ("za-request", "za-inject") and needle in (o.get("text") or ""):
        sys.exit(0 if o.get("from") == "task" and o.get("task") == n else 1)
sys.exit(1)
PY
}
alive() { [ -s "${S}/$1.pid" ] && kill -0 "$(head -n1 "${S}/$1.pid")" 2>/dev/null; }
exits() { grep -c '"za-exit"' "${S}/$1.jsonl" 2>/dev/null || echo 0; }
t0=$(date +%s)

# 1. 座から指示役に送る → za-task new → 指示役はすぐ終わる・タスクは走っている
ZA_STATUS_FILE="${tmp}/s1.json" ZA_DEBUG_SEND=$'demo\t【タスクにして】一つ目の作業' FAKE_SLEEP=3 "${bin}" >/dev/null 2>&1 &
za=$!
waitgrep 'タスク #1 を作りました（demo-t1）' "${S}/demo.jsonl" 15 || fail "指示役が za-task new を呼んでいない"
waitgrep '"za-exit"' "${S}/demo.jsonl" 10 || fail "指示役のターンが終わらない"
alive demo-t1 || fail "指示役が終わったとき、タスクの runner が走っていない"
echo "1. 指示役が za-task new を呼び、ターンはすぐ終わった（タスク demo-t1 はまだ走っている）"
waitst "${tmp}/s1.json" demo-t1 running 5 || fail "座がタスクを running と見ない（$(st "${tmp}/s1.json" demo-t1)）"
echo "   座の状態: demo-t1 running"

# 2. タスクが走っている間に、指示役へ別の依頼・タスクへ直接の依頼を送る
kill "${za}"; wait "${za}" 2>/dev/null || true; za=""
ZA_STATUS_FILE="${tmp}/s2.json" ZA_DEBUG_SEND=$'demo\t別の依頼（タスクが走っている間に）' \
  ZA_DEBUG_SEND2=$'demo-t1\t直接の依頼（走っている作業者へ）' FAKE_SLEEP=3 "${bin}" >/dev/null 2>&1 &
za=$!
waitgrep '別の依頼（タスクが走っている間に）' "${S}/demo.jsonl" 10 || fail "指示役に別の依頼が届かない"
alive demo-t1 || fail "別の依頼を送ったとき、タスクがもう終わっていた（試し方の時間が足りない）"
echo "2a. タスクが走っている間に、指示役へ別の依頼を送れた（指示役が走り出した）"
waitgrep '直接の依頼（走っている作業者へ）' "${S}/demo-t1.jsonl" 15 || fail "タスクへの直接の依頼がタスクの会話に入らない"
grep -q '"za-inject"' "${S}/demo-t1.jsonl" || fail "直接の依頼が za-inject になっていない"
echo "2b. タスクへ直接送った依頼は、受け箱からタスクの会話に入った（za-inject）"

# 3. タスクが終わる → 指示役の会話に報告が届く・座は done
waitst "${tmp}/s2.json" demo-t1 done 30 || fail "タスクが done にならない（$(st "${tmp}/s2.json" demo-t1)）"
waitgrep 'タスク #1（一つ目の作業）が終わりました。報告:' "${S}/demo.jsonl" 30 || fail "指示役の会話に報告が届かない"
fromtask 'タスク #1（一つ目の作業）が終わりました' 1 || fail "報告の行に from: task が無い（利用者の発言として出てしまう）"
echo "3. タスクが終わり、指示役の会話に「タスク #1（一つ目の作業）が終わりました」がタスクからの知らせ（from: task）として届いた・座は done"
for _ in $(seq 300); do alive demo || alive demo-t1 || break; sleep 0.1; done
kill "${za}"; wait "${za}" 2>/dev/null || true; za=""

# 4. 座を閉じたまま: 指示役の runner を直接起こす → za-task new は起こし依頼を書くだけ（タスクは起きない）
#    → 座を開くと溜まった依頼でタスクを起こし、終わったら指示役も座が起こして報告が届く
pgrep -f "${bin}" >/dev/null && fail "座が残っている"
ZA_STATE_DIR="${S}" ZA_CLAUDE="${repo}/scripts/fake-claude.sh" ZA_MODEL=opus \
  nohup /bin/bash "${res}/runner.sh" demo "${tmp}/work" "${repo}/Fixtures/rules/common.md" -- '【タスクにして】二つ目の作業' \
  >/dev/null 2>&1 < /dev/null &
waitgrep 'タスク #2 を作りました（demo-t2）' "${S}/demo.jsonl" 15 || fail "座なしで za-task new が呼ばれない"
for _ in $(seq 100); do alive demo || break; sleep 0.1; done
alive demo && fail "座なしで指示役のターンが終わらない"
sleep 2
[ "$(launches)" = 1 ] || fail "起こし依頼が溜まっていない（$(launches) 件）"
[ -e "${S}/demo-t2.jsonl" ] && fail "座が閉じているのにタスクが起きた（za-task が runner を直接起こしている）"
echo "4a. 座を閉じたまま: 指示役が za-task new を呼び、起こし依頼が1件溜まった（タスクはまだ起きない）"
ZA_STATUS_FILE="${tmp}/s4.json" "${bin}" >/dev/null 2>&1 &
za=$!
waitgrep '"za-request"' "${S}/demo-t2.jsonl" 10 || fail "座を開いても溜まった依頼でタスクが起きない"
echo "4b. 座を開くと、溜まった起こし依頼でタスク #2 が起きた"
waitgrep 'タスク #2（二つ目の作業）が終わりました。報告:' "${S}/demo.jsonl" 40 || fail "指示役に報告が届かない"
fromtask 'タスク #2（二つ目の作業）が終わりました' 2 || fail "報告の行に from: task が無い"
echo "4c. タスク #2 が終わり、座が指示役を起こして報告が届いた（from: task）"
for _ in $(seq 300); do alive demo || alive demo-t2 || break; sleep 0.1; done
[ "$(launches)" = 0 ] || fail "起こし依頼が残っている（$(launches) 件）"
kill "${za}"; wait "${za}" 2>/dev/null || true; za=""

# 5. 済んだタスクに座から直接送る → --resume でそのタスクの会話に入る
before="$(grep -c '"za-request"' "${S}/demo-t2.jsonl")"
ZA_STATUS_FILE="${tmp}/s5.json" ZA_DEBUG_SEND=$'demo-t2\t済んだ作業者に直接の依頼' "${bin}" >/dev/null 2>&1 &
za=$!
waitgrep '済んだ作業者に直接の依頼' "${S}/demo-t2.jsonl" 10 || fail "済んだタスクへの直接の依頼が会話に入らない"
after="$(grep -c '"za-request"' "${S}/demo-t2.jsonl")"
[ "${after}" -gt "${before}" ] || fail "直接の依頼が za-request として入っていない"
sid1="$(head -n1 "${S}/demo-t2.sid")"
waitst "${tmp}/s5.json" demo-t2 done 30 || fail "直接の依頼の後 done に戻らない"
[ "$(head -n1 "${S}/demo-t2.sid")" = "${sid1}" ] || fail "会話が続きになっていない（sid が変わった）"
echo "5. 済んだタスクに直接送った依頼が、同じ会話（--resume）に入り done に戻った"
for _ in $(seq 300); do alive demo || alive demo-t2 || break; sleep 0.1; done
kill "${za}"; wait "${za}" 2>/dev/null || true; za=""

cleanup
[ -z "$(ls "${S}"/*.pid 2>/dev/null)" ] || { sleep 2; [ -z "$(ls "${S}"/*.pid 2>/dev/null)" ] || fail "pid ファイルが残った: $(ls "${S}"/*.pid)"; }
echo "e2e-task: ok（$(( $(date +%s) - t0 ))秒）"
rm -rf "${tmp}"
