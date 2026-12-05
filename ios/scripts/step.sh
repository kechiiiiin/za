#!/bin/bash
# iOS のビルドの1段を「順番待ち（flock）＋時間の記録」つきで流す（かけら帳 ios/scripts/step.sh と同じ形）。
#   scripts/step.sh <段の名前> [--nolock] -- <コマンド...>
# - 錠: ほかのアプリ（かけら帳）の iOS ビルドと同じ錠ファイルを使い、Mac 全体で iOS のビルドを同時に1本にする。
#   既定は ~/work/kakera-cho/ios/build/ios-build.lock（そのフォルダが無ければ ios/build/ios-build.lock）。IOS_BUILD_LOCK で差し替え
# - 記録: build/timing.jsonl に1行（段・開始・終了・秒・待った秒・終了コード・ビルド番号）
set -uo pipefail
IOS="$(cd "$(dirname "$0")/.." && pwd)"
STAGE="${1:?段の名前}"; shift
LOCK=1
[ "${1:-}" = "--nolock" ] && { LOCK=0; shift; }
[ "${1:-}" = "--" ] && shift
mkdir -p "$IOS/build"
LOG="$IOS/build/timing.jsonl"
SHARED="${HOME}/work/kakera-cho/ios/build"
if [ -n "${IOS_BUILD_LOCK:-}" ]; then LOCKFILE="$IOS_BUILD_LOCK"
elif [ -d "$SHARED" ]; then LOCKFILE="$SHARED/ios-build.lock"
else LOCKFILE="$IOS/build/ios-build.lock"; fi
wait_s=0
if [ "$LOCK" = 1 ]; then
  exec 9>"$LOCKFILE"
  if ! flock -n 9; then
    t0=$(date +%s)
    echo "⏳ ほかの iOS ビルドが動いています。順番を待ちます（${STAGE}）…"
    flock 9
    wait_s=$(( $(date +%s) - t0 ))
    echo "⏳ ${wait_s} 秒待ちました。${STAGE} を始めます"
  fi
fi
start=$(date +%s); start_iso=$(date -u +%Y-%m-%dT%H:%M:%SZ)
"$@"; rc=$?
end=$(date +%s); end_iso=$(date -u +%Y-%m-%dT%H:%M:%SZ)
printf '{"stage":"%s","start":"%s","end":"%s","seconds":%s,"wait_seconds":%s,"rc":%s,"build":"%s","config":"%s"}\n' \
  "$STAGE" "$start_iso" "$end_iso" "$(( end - start ))" "$wait_s" "$rc" "${BUILD_NUMBER:-}" "${CONF_NAME:-}" >> "$LOG"
echo "⏱  ${STAGE}: $(( end - start )) 秒（記録 build/timing.jsonl）"
exit $rc
