#!/usr/bin/env python3
"""~/.config/za/relay.json（url・phoneToken）から Secrets.xcconfig を作る（make secrets・make archive）。値は表示しない。
xcconfig では // がコメントになるので、URL は https:/$()/… の形にする。
環境変数: RELAY_JSON（読む relay.json）・OUT（書く xcconfig）"""
import json
import os
import sys

src = os.environ["RELAY_JSON"]
out = os.environ["OUT"]
if not os.path.exists(src):
    sys.exit(f"❌ {src} がありません（README「中継と iPhone」の初回の手順）")
try:
    with open(src, encoding="utf-8") as f:
        d = json.load(f)
except Exception:
    sys.exit(f"❌ {src} が読めません")
url = str(d.get("url") or "").strip().rstrip("/")
token = str(d.get("phoneToken") or "").strip()
if not url.startswith("https://") or not token:
    sys.exit("❌ relay.json に url（https）と phoneToken が要ります")
if any(c in token for c in "\n\r$/ "):
    sys.exit("❌ phoneToken に使えない文字が入っています（英数と - _ だけにしてください）")
fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8") as f:
    f.write("ZA_RELAY_URL = " + url.replace("//", "/$()/") + "\n")
    f.write("ZA_PHONE_TOKEN = " + token + "\n")
print(f"✅ {out} を生成した（値は表示しない・gitignore 済み）")
