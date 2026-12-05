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
| `relay/` | 中継（Cloudflare Worker＋D1・TypeScript）。iPhone ⇄ 中継 ⇄ Mac の座。口・認証は `src/index.ts` の頭。`npm test`（vitest・D1 は node:sqlite のもどき） |
| `ios/` | iPhone 版（SwiftUI・iOS 18）。`App/Core`（画面に依らない決まり・`make -C ios unit` で Mac 上の swift test）・`ListScreen`・`ConversationScreen`・`Store`（開いている間 3秒ごとに読む）・`Demo`（make snap の擬似データ） |
| `Fixtures/` | make snap の擬似データ（vault・jsonl・tanto.json）。中身は作りもの。`make fixtures` で jsonl を作り直す |

## 動き方（要点）

- 設定は `~/.config/za/config.json`（vaultRoot・rulesDir・stateDir・claudePath ほか）と `tanto.json`（担当の一覧）。**リポジトリに個人の在りか・名前・Team ID を書かない**（public）。`chrome: true` にすると、起こす claude（指示役・タスクの作業者の両方）に `--chrome`（Claude in Chrome 拡張）を足す。既定 false
- 依頼 → `runner.sh <キー> <workdir> <決まり…> -- <依頼>`。出来事は `<stateDir>/<キー>.jsonl`（`za-request` → claude の stream-json → `za-exit`）、走っている間 `<キー>.pid`、会話 id は `<キー>.sid`
- 状態は jsonl と pid だけから決まる: 実装中（pid あり。result の後でも＝指示役が返事を締めても裏の作業者を待って claude が残っている間）／確認待ち（最後の result の最後の行が `【確認待ち】`）／済み（`【済み】`・旧 `【配布済み】`。12時間で待機に戻す）／待機／中断
- タスクからの知らせ（za-request／za-inject の `"from":"task"`・受け箱のファイル名の `-task<番号>-`）は利用者の吹き出しではなく、中央寄せの知らせ行で出す
- 作業中の行（`WorkingLine`）: pid が生きていて result の後（または作業者の中が指示役より後に動いている）とき、会話の末尾に「作業者が動いています · 最後の動き n分前 · 直近の道具」。10分動きが無ければ「（止まっているかも）」。「考えています」とは重ねない。中継へは末尾の `k: "working"`（text＝道具・at＝最後の動き）
- 作業者の行 = 最上位の assistant の tool_use（Agent / Task）。終わり = 対応する tool_result（裏で走るものは task_updated）
- **タスク**: キー `<担当>-t<番号>`・一覧は `~/.config/za/tasks/<担当>.json`（za-task が書き、座は読むだけ）・作業者は sonnet・workdir は担当と同じ。状態は jsonl と pid だけ（作業中／済み＝最後の依頼の後に result／中断）。左の一覧に出すのは動いているもの＋済んで30分以内。終わりの報告は runner（座が閉じていても）が `za-task finished` で指示役へ渡す。指示役の会話には作業者の行（Agent / Task）を出さない
- **タスクを止める**: 作業中のタスクだけ、会話の見出しの「■ 止める」と左の一覧の右クリック「止める…」（確かめてから）。座は runner の pid に SIGTERM。runner は claude を自分のプロセスグループで起こしてあるのでグループごと止め、jsonl に `{"type":"za-stopped","key","at","by":"user"}` → za-exit（code 143）、受け箱の残りは `<キー>.inbox/stopped/` へ除けて --resume し直さない。タスクなら `za-task finished` が「タスク #n（題）は依頼主が途中で止めました。…」と最後の作業者の文を指示役へ。状態は `TaskPhase.stopped`（バッジ「止めた」）・会話に「── あなたが止めました ──」
- **フォルダ（1段）**: 左の一覧はフォルダごと（`folders.json` の順・空のフォルダも）→ フォルダの外。中は tanto.json の順。状態は各担当のバッジだけで出す（確認待ち／動いているの群分けはやめた）。担当のフォルダは tanto.json の `"folder"`、並び順と空のフォルダは `~/.config/za/folders.json`（`{"folders": [...]}`）。たたんだフォルダは UserDefaults（`collapsedFolders`）で、見出しに確認待ち・動いているの数。tanto.json は JSON のまま書き換え、知らない項目を落とさない（`ZaCore/…/Folders.swift`）
- **担当を外す**: 右クリック →「担当を外す…」で tanto.json から消すだけ（jsonl・pid・タスク・引き継ぎページは残す）。走っている（pid・起こしたばかり・動いているタスク）担当は外さない
- メモ帳は `_memo`・`.git`・`.obsidian`・`.raw`・`.claude`・`.trash`（と `.` で始まるもの全般）を一覧・検索・⌘O に出さず、読みも書きもしない

## 中継と iPhone

- `~/.config/za/relay.json`（{url, macToken, phoneToken}・0600・リポジトリ外）があるときだけ、座（`AppModel.relayTick` → ZaCore `RelaySync`）が3秒ごとに中継と行き来する。無ければ何もしない
- 1回分: `GET /mac/requests`（Mac の最終接続も進む）→ 依頼を `LaunchDispatch` に `from: "iphone"` で渡す（走っていれば受け箱 `-iphone-`・止まっていれば同じ会話で起こす。新しい会話は作らない）→ `POST …/delivered` → 担当の一覧（`PUT /mac/state`）と会話（`PUT /mac/conv/:id`・`RelayMirror.items`）を変わったときだけ写す。5分ごとに全部写し直す
- iPhone の写真: iPhone が長辺 1600px の JPEG に縮め、依頼と同じ `POST /phone/requests` に base64 で載せる（最大4枚・1枚 1.2MB）。中継は D1 の `attachments`（`migrations/0002_attachments.sql`）に1枚1行で持ち、`GET /mac/requests` に id 一覧を載せる。`RelaySync` が `GET /mac/attachments/:id` で取って `<stateDir>/attachments/<uuid>.jpg` に保存し、本文の末尾に `添付: <パス>` を積んで渡す（取れなければ delivered にせず次の回に）。写真は delivered で消える
- 渡し終えた依頼の id は `relay-handled.json` に覚える（中継が同じ依頼を出し直しても二度渡さない）。失敗は 3→6→…→60秒で間隔を空ける。合言葉はログ・知らせに出さない
- 送り手 iphone は runner（`ZA_FROM=iphone`）と inbox-hook（ファイル名 `-iphone-`）が jsonl の za-request／za-inject に `"from": "iphone"` で残し、会話の吹き出しの下に「iPhone から」
- 担当の一覧はフォルダの並び順に並べ、各行に `folder` を載せる（中継は D1 の `tanto.folder`・`migrations/0003_folder.sql`。deploy の前に migrate）。iPhone は出てくる順にフォルダをまとめ、たたんだ状態は iPhone だけで覚える。iPhone からフォルダは編集しない
- 写すのは担当だけ（ヘスティア本人・タスクの会話は写さない）。JSON の形は `relay/src/index.ts`・`ZaCore/…/Relay.swift`・`ios/App/Core/Wire.swift` の3か所で揃える
- iPhone 版の段取り: `make -C ios unit` → `make -C ios build` → `make -C ios snap`（`ios/build/snap/list.png`・`folders.png`・`conv.png`・`working.png`・`photos.png` を自分で開いて見る。撮ったらシミュレータを止める）。iOS のビルドは `ios/scripts/step.sh` の錠（かけら帳と同じ錠ファイル）で同時に1本
- 合言葉と URL は `make -C ios archive` が relay.json から `ios/Secrets.xcconfig`（gitignore）を作って Beta・Release にだけ埋める。Debug（シミュレータ）には入らない
- 中継の deploy・secret 登録・TestFlight は指示役（初回の手順は README）

## 段取り（直したら必ずこの順）

1. `make build`（xcodegen → xcodebuild）
2. `make unit`（ZaCore のテスト。十数秒）
3. `make snap` → `build/snap/*.png` を**自分で開いて**、配置・日本語・はみ出しを確かめる（overall・hestia・workers-parallel・waiting・memo-hidden・palette・running・inbox-pending・tasks-sidebar・task-notice・task-open・task-stop-confirm・task-stopped・working・folders・remove-confirm・flash）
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
