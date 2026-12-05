# 座（za）— 担当（座担当の指示役・作業者）が読む地図

macOS アプリ。仕事ごとの「担当」（Claude Code の会話）とヘスティア本人に依頼し、Markdown のメモ（vault）を読み書きする作業の拠点。画面は SwiftUI（エディタと依頼の欄だけ NSTextView を包む）。WebView は使わない。

## 構成

| 場所 | 中身 |
|---|---|
| `ZaCore/` | 画面に依らない決まり（Swift Package・`swift test`）。jsonl の読み取り（`Transcript`）・状態（`StateRules`・`Badge`・`WorkerRow`）・順番待ち（`RequestQueue`）・ヘスティアの会話（`HestiaThreadStore`）・メモ帳の除外と検索とリンク（`Vault`）・色づけ（`MarkdownHighlighter`）・runner の起こし方（`RunnerLauncher`・`PidFile`・`JsonlTail`）・設定（`ConfigStore`） |
| `App/` | 画面。`main.swift`（起動・メニュー）・`AppModel`（会話の側）・`MemoModel`（メモ帳）・`RootView`（3列・⌘O・名前を聞く小窓）・`SidebarView`・`ConversationView`・`MemoView`・`TextViews`（NSTextView）・`Snapshot`（make snap） |
| `scripts/runner.sh` | 依頼1件を claude に渡す。座が切り離して起こす（新しいセッション）ので、座が終わっても走り続ける。アプリに同梱される |
| `scripts/za-task` | タスクの受け口（python3）。指示役が Bash で `za-task new` を呼ぶと番号を振り、起こし依頼（`~/.config/za/launch/*.json`）を書く。`finished` は runner がタスクの終わりに呼び、報告を指示役の会話へ渡す（走っていれば受け箱・いなければ起こし依頼。送り手 from: task つき）。**runner は起こさない**（指示役の Bash は sandbox の中で、そこから起こすと claude が API に繋がらない）。起こすのはいつも座（`LaunchDispatch`）。アプリに同梱され、runner が PATH に入れる |
| `scripts/worker-rules.md` | タスクの作業者の短い決まり（同梱） |
| `docs/leader-rules-task.md` | 指示役の決まり（common.md の手順4・5）のタスク版の下書き |
| `scripts/fake-claude.sh` | 擬似の claude（テスト用）。本物の使用量を使わない |
| `scripts/e2e-detach.sh`・`scripts/e2e-task.sh` | make e2e の中身（後者はタスク: 指示役 → za-task → 報告が指示役に届く・座なしでも） |
| `Fixtures/` | make snap の擬似データ（vault・jsonl・tanto.json）。中身は作りもの。`make fixtures` で jsonl を作り直す |

## 動き方（要点）

- 設定は `~/.config/za/config.json`（vaultRoot・rulesDir・stateDir・claudePath ほか）と `tanto.json`（担当の一覧）。**リポジトリに個人の在りか・名前・Team ID を書かない**（public）。`chrome: true` にすると、起こす claude（指示役・タスクの作業者の両方）に `--chrome`（Claude in Chrome 拡張）を足す。既定 false
- 依頼 → `runner.sh <キー> <workdir> <決まり…> -- <依頼>`。出来事は `<stateDir>/<キー>.jsonl`（`za-request` → claude の stream-json → `za-exit`）、走っている間 `<キー>.pid`、会話 id は `<キー>.sid`
- 状態は jsonl と pid だけから決まる: 実装中（依頼の後に result 無し・pid あり）／確認待ち（最後の result の最後の行が `【確認待ち】`）／済み（`【済み】`・旧 `【配布済み】`。12時間で待機に戻す）／待機／中断
- タスクからの知らせ（za-request／za-inject の `"from":"task"`・受け箱のファイル名の `-task<番号>-`）は利用者の吹き出しではなく、中央寄せの知らせ行で出す
- 作業者の行 = 最上位の assistant の tool_use（Agent / Task）。終わり = 対応する tool_result（裏で走るものは task_updated）
- **タスク**: キー `<担当>-t<番号>`・一覧は `~/.config/za/tasks/<担当>.json`（za-task が書き、座は読むだけ）・作業者は sonnet・workdir は担当と同じ。状態は jsonl と pid だけ（作業中／済み＝最後の依頼の後に result／中断）。左の一覧に出すのは動いているもの＋済んで30分以内。終わりの報告は runner（座が閉じていても）が `za-task finished` で指示役へ渡す。指示役の会話には作業者の行（Agent / Task）を出さない
- メモ帳は `_memo`・`.git`・`.obsidian`・`.raw`・`.claude`・`.trash`（と `.` で始まるもの全般）を一覧・検索・⌘O に出さず、読みも書きもしない

## 段取り（直したら必ずこの順）

1. `make build`（xcodegen → xcodebuild）
2. `make unit`（ZaCore のテスト。十数秒）
3. `make snap` → `build/snap/*.png` を**自分で開いて**、配置・日本語・はみ出しを確かめる（overall・hestia・workers-parallel・waiting・memo-hidden・palette・running・inbox-pending・tasks-sidebar・task-notice・task-open・flash）
4. runner や状態の決まり・za-task を触ったら `make e2e`（送る→座を終了→起こし直す→result で done／タスクの作成→報告）
5. 入れ替えは `make install`（`~/Applications/za.app`）

xcodebuild と swift test は Claude Code の sandbox の中では動かない。sandbox の外で動かす。

## 守ること

- **本物の claude を起こさない**（テスト・snap・e2e は擬似の claude と Fixtures で）。本物での通しは依頼主がする
- **公開リポジトリ**: vault の絶対パス・人名・メールアドレス・Team ID をどこにも書かない。Team ID は Makefile が `~/.config/kazoku-keijiban/team-id` から読む（表示しない）。コミットに実名を書かない
- `_memo/` は開かない・表示しない（メモ帳の除外を緩めない。除外のテスト `VaultTests` を消さない）
- `~/.local/state/app-leader/` の既存ファイルを消さない・書き換えない（かけら帳の履歴が入っている）
- 画面の正は触れるモック（設計書 vault `hestia/projects/アプリのリーダー設計.md` の段階2）。文言・色・配置を変えるときは snap で前後を比べる
- worktree を使わない。commit まで（push・配布は指示役）
- 起こしたテスト用のプロセス（座の e2e など）は最後に止める
