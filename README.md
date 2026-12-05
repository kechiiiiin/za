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
