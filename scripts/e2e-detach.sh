#!/bin/bash
# 擬似の claude で、座から切り離した runner が座の終了をまたいで走り続けることを確かめる（make e2e）。
#   1. 座（窓なし）を起こし、擬似の担当 demo に依頼を送る
#   2. 走っているのを見たら座を終了する。runner はまだ居る
#   3. 座を起こし直す。最初に見る状態が running で、追いかけを再開し、result で done に変わる
# 本物の claude・本物の設定（~/.config/za）・本物の stateDir には触らない。
set -euo pipefail
app="${1:?za.app の在りか}"
bin="${app}/Contents/MacOS/za"
repo="$(cd "$(dirname "$0")/.." && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/za-e2e.XXXXXX")"
mkdir -p "${tmp}/config" "${tmp}/state" "${tmp}/work"
cat > "${tmp}/config/config.json" <<JSON
{"vaultRoot": "${repo}/Fixtures/vault", "rulesDir": "${repo}/Fixtures/rules", "stateDir": "${tmp}/state",
 "claudePath": "${repo}/scripts/fake-claude.sh"}
JSON
cat > "${tmp}/config/tanto.json" <<JSON
[{"id": "demo", "name": "擬似の担当", "workdir": "${tmp}/work", "rules": ["common.md"]},
 {"id": "demo2", "name": "擬似の担当2", "workdir": "${tmp}/work", "rules": ["common.md"]}]
JSON
export ZA_CONFIG_DIR="${tmp}/config" ZA_HEADLESS=1 FAKE_CLAUDE_DELAY=1.5
st() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get(sys.argv[2],""))' "$1" "$2" 2>/dev/null || true; }
waitfor() { # ファイル キー 期待 秒
  local i=0; while [ $i -lt $(( $4 * 10 )) ]; do [ "$(st "$1" "$2")" = "$3" ] && return 0; sleep 0.1; i=$((i+1)); done; return 1; }
t0=$(date +%s)

# 0. 走っている最中に受け箱（<キー>.inbox/）へ2件目を置く → jsonl に za-inject が出る →
#    最後の result は1つで done（順番待ちで止めない・走り続ける）
ZA_STATUS_FILE="${tmp}/s0.json" ZA_DEBUG_SEND=$'demo2\t擬似の依頼（1件目・e2e）' FAKE_SLEEP=2 "${bin}" >/dev/null 2>&1 &
za0=$!
waitfor "${tmp}/s0.json" demo2 running 10 || { echo "NG: 受け箱の確認で running にならない"; kill $za0; exit 1; }
mkdir -p "${tmp}/state/demo2.inbox"
tmpfile="${tmp}/state/demo2.inbox/.e2e.tmp"
printf '%s' "擬似の依頼（2件目・走っている間に・e2e）" > "${tmpfile}"
mv "${tmpfile}" "${tmp}/state/demo2.inbox/$(date -u +%Y%m%dT%H%M%S)-e2e.txt"
echo "0a. 走っている間に受け箱へ2件目を置いた"
for _ in $(seq 150); do grep -q '"za-inject"' "${tmp}/state/demo2.jsonl" 2>/dev/null && break; sleep 0.1; done
grep -q '"za-inject"' "${tmp}/state/demo2.jsonl" || { echo "NG: za-inject が jsonl に出ない"; kill $za0; exit 1; }
echo "0b. jsonl に za-inject が出た"
waitfor "${tmp}/s0.json" demo2 done 20 || { echo "NG: 受け箱からの差し込み後に done にならない"; kill $za0; exit 1; }
exits="$(grep -c '"za-exit"' "${tmp}/state/demo2.jsonl" 2>/dev/null || echo 0)"
[ "${exits}" = 1 ] || { echo "NG: za-exit が1回だけでない（${exits}回）"; kill $za0; exit 1; }
echo "0c. 最後の result は1つで done・za-exit は1回だけ（順番待ちで止めずに走り続けた）"
kill $za0; wait $za0 2>/dev/null || true
for _ in $(seq 30); do [ -e "${tmp}/state/demo2.pid" ] || break; sleep 0.1; done

ZA_STATUS_FILE="${tmp}/s1.json" ZA_DEBUG_SEND=$'demo\t擬似の依頼（e2e）' "${bin}" >/dev/null 2>&1 &
za1=$!
waitfor "${tmp}/s1.json" demo running 10 || { echo "NG: 1回目の座で running にならない"; kill $za1; exit 1; }
runner="$(head -n1 "${tmp}/state/demo.pid")"
echo "1. 送った → running（runner pid ${runner}）"
kill $za1; wait $za1 2>/dev/null || true
kill -0 "${runner}" 2>/dev/null || { echo "NG: 座を終了したら runner も止まった"; exit 1; }
echo "2. 座を終了 → runner はまだ居る"

ZA_STATUS_FILE="${tmp}/s2.json" "${bin}" >/dev/null 2>&1 &
za2=$!
for _ in $(seq 50); do [ -s "${tmp}/s2.json" ] && break; sleep 0.1; done
first="$(st "${tmp}/s2.json" demo)"
[ "${first}" = running ] || { echo "NG: 起こし直した座が最初に見た状態が ${first}"; kill $za2; exit 1; }
echo "3. 座を起こし直す → 最初に見た状態 running"
waitfor "${tmp}/s2.json" demo done 30 || { echo "NG: result で done にならない（$(st "${tmp}/s2.json" demo)）"; kill $za2; exit 1; }
kill $za2; wait $za2 2>/dev/null || true
for _ in $(seq 30); do [ -e "${tmp}/state/demo.pid" ] || break; sleep 0.1; done
grep -q '"za-exit"' "${tmp}/state/demo.jsonl" || { echo "NG: za-exit が無い"; exit 1; }
[ ! -e "${tmp}/state/demo.pid" ] || { echo "NG: pid ファイルが残った"; exit 1; }
echo "4. result → done・za-exit あり・pid ファイル片づけ済み"
echo "e2e: ok（$(( $(date +%s) - t0 ))秒）"
rm -rf "${tmp}"
