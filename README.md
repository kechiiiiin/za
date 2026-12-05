# 座（za）

仕事ごとの「担当」（Claude Code の会話）に依頼し、Markdown のメモを読み書きする macOS アプリ。

- 左: ヘスティア（相談役・会話を複数持てる）と担当の一覧（確認待ち／動いている／そのほか）
- 真ん中: 選んだ相手との会話。指示役の言葉・作業者（サブエージェント）の行・依頼の欄（⌘Enter で送る）
- 右: メモ帳（Markdown ファイルをそのまま。⌘O・全文検索・`[[リンク]]` の ⌘クリック・自動保存）

依頼は同梱の `runner.sh` がアプリから切り離して `claude -p` に渡すので、アプリを終了しても仕事は続きます。

## 動かす

macOS 15 以上・Xcode・[xcodegen](https://github.com/yonaskolb/XcodeGen)。

```sh
make build    # ビルド
make unit     # 単体テスト
make snap     # 擬似データで主要画面を build/snap/*.png に書く
make install  # ~/Applications/za.app に入れて起動
```

`~/.config/za/config.json`:

```json
{
  "vaultRoot": "~/path/to/notes",
  "rulesDir": "~/path/to/notes/.claude/leaders",
  "stateDir": "~/.local/state/app-leader",
  "claudePath": "claude",
  "hestiaPage": "hestia/いま.md"
}
```

`~/.config/za/tanto.json`（担当の一覧）:

```json
[{ "id": "my-app", "name": "わたしのアプリ", "workdir": "~/work/my-app", "rules": ["common.md", "my-app.md"], "handoff": "projects/my-app・引き継ぎ.md" }]
```

署名の Team ID は `~/.config/kazoku-keijiban/team-id` から読みます（`make build TEAM=…` でも可）。

## 中継と iPhone（任意）

iPhone から既存の担当に依頼を出し、返事を読むための仕組みです。`~/.config/za/relay.json` が無ければ座は何もしません（今までどおり）。

```
iPhone（ios/）⇄ 中継（relay/・Cloudflare Worker＋D1）⇄ Mac の座（開いている間、数秒ごとに取りに行く）
```

- 座は担当の一覧・状態・会話（返事の全文・道具は件数・タスクの知らせ）を中継へ写します。ヘスティア本人の会話とタスクの会話は写しません
- iPhone から送った依頼は、座が受け取ると Mac の入力欄から送ったのと同じ経路に乗ります（走っていれば受け箱→次の区切り、止まっていれば同じ会話で `--resume`）。会話には「iPhone から」の印が付きます
- 座が閉じている間、依頼は中継に溜まり、座を開いたときに届きます
- 鍵は Bearer の合言葉2本（Mac 用・iPhone 用）。中継の secret とリポジトリ外の `relay.json` にだけ置きます

### 初回（1回だけ）

```sh
cd relay && npm install
npx wrangler d1 create za-relay            # 出力の database_id を relay/wrangler.toml に貼る
npx wrangler d1 migrations apply za-relay --remote
MAC=$(openssl rand -hex 32); PHONE=$(openssl rand -hex 32)
printf %s "$MAC"   | npx wrangler secret put MAC_TOKEN
printf %s "$PHONE" | npx wrangler secret put PHONE_TOKEN
npx wrangler deploy                         # 口は wrangler.toml の routes（custom_domain）
umask 077; printf '{"url":"https://<中継のホスト>","macToken":"%s","phoneToken":"%s"}\n' "$MAC" "$PHONE" > ~/.config/za/relay.json
```

`relay.json`（0600）の形: `{"url": "https://…", "macToken": "…", "phoneToken": "…"}`。座は url と macToken を、iPhone の archive は url と phoneToken を読みます。座を開き直すと行き来を始めます。

iPhone 版（`ios/`・iOS 18 以上）は App Store Connect にアプリ（bundle id `jp.kechiiiiin.za`）を登録してから:

```sh
make -C ios unit      # 決まりの単体テスト（Mac で直接）
make -C ios snap      # 擬似データで一覧と会話を ios/build/snap/*.png に
make -C ios release   # relay.json から合言葉を埋め込んで archive → TestFlight へ（ios/Release.local.env に ASC キー）
```

中継のテストは `cd relay && npm test`（D1 は node:sqlite のもどき）。
