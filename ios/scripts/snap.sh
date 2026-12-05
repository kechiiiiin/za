#!/bin/bash
# 擬似データ（App/Demo.swift）で一覧と会話を開き、シミュレータの画面を build/snap/*.png に撮る。中継にはつながない。
# 撮り終えたらシミュレータを止める。  SIM=名前 APP=.app の在りか BUNDLE=id
set -uo pipefail
IOS="$(cd "$(dirname "$0")/.." && pwd)"
: "${SIM:?}" "${APP:?}" "${BUNDLE:?}"
OUT="$IOS/build/snap"
mkdir -p "$OUT"
for f in "$OUT"/*.png; do [ -e "$f" ] && rm -f "$f"; done
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b > /dev/null
xcrun simctl status_bar "$SIM" override --time "16:40" --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 2>/dev/null || true
xcrun simctl install "$SIM" "$APP"
# 起動直後はシステムの知らせ（初回の案内など）が上に重なるので、少し待ってから撮る
sleep 8
rc=0
for scene in conv working photos list folders; do
  xcrun simctl launch --terminate-running-process "$SIM" "$BUNDLE" -zaDemo "$scene" > /dev/null || rc=1
  sleep 4
  xcrun simctl io "$SIM" screenshot "$OUT/$scene.png" > /dev/null 2>&1 || rc=1
  echo "snap: $OUT/$scene.png"
done
xcrun simctl terminate "$SIM" "$BUNDLE" 2>/dev/null || true
xcrun simctl status_bar "$SIM" clear 2>/dev/null || true
xcrun simctl shutdown "$SIM" 2>/dev/null || true
echo "シミュレータ $SIM を止めました"
exit $rc
