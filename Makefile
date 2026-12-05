# 座（za）— よく使う手順。担当（指示役・作業者）は make build → make unit → make snap の順で確かめる。
#
#   make build    xcodegen → xcodebuild（Debug）。生成した .xcodeproj はコミットしない
#   make unit     ZaCore の単体テスト（swift test・画面に依らない決まりと、擬似の claude での runner の通し）
#   make snap     擬似の vault と jsonl（Fixtures/）で主要画面を build/snap/*.png に書く（スクリーン録画の許可は要らない）
#   make e2e      擬似の claude で「依頼を送る→座を終了→再起動→追いかけを再開→result で状態が変わる」と
#                 「指示役が za-task でタスクを作る→すぐ終わる→タスクの報告が指示役に届く（座なしでも）」を通す
#   make install  Release でビルドして ~/Applications/za.app に置き、起動し直す
#   make fixtures Fixtures/state/*.jsonl を作り直す（Fixtures/make-state.py）
#
# 本物の claude は make のどの段でも起こさない（使用量を使うため）。
# Team ID は ~/.config/kazoku-keijiban/team-id から読む（中身を表示しない）。`make build TEAM=…` でも渡せる。
# xcodebuild・swift test は Claude Code の sandbox の中では動かない（sandbox の外で動かす）。

SHELL   := /bin/bash
TEAM    ?= $(shell cat $(HOME)/.config/kazoku-keijiban/team-id 2>/dev/null)
PROJECT  = za.xcodeproj
SCHEME   = za
DD       = build/dd
APP      = $(DD)/Build/Products/Debug/za.app
APP_REL  = $(DD)/Build/Products/Release/za.app
XCB      = xcodebuild -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DD) -destination 'platform=macOS,arch=arm64' DEVELOPMENT_TEAM=$(TEAM) -quiet

.PHONY: build unit snap e2e install generate fixtures clean FORCE

build/.srclist: FORCE
	@mkdir -p build
	@find App scripts -type f | sort > $@.tmp; if cmp -s $@.tmp $@; then rm $@.tmp; else mv $@.tmp $@; fi
$(PROJECT)/project.pbxproj: project.yml build/.srclist
	xcodegen generate --quiet
generate:
	xcodegen generate

build: $(PROJECT)/project.pbxproj
	@test -n "$(TEAM)" || { echo "Team ID がありません（~/.config/kazoku-keijiban/team-id か TEAM=…）"; exit 2; }
	@start=$$(date +%s); $(XCB) -configuration Debug build && echo "build: ok（$$(( $$(date +%s) - start ))秒）"

unit:
	@start=$$(date +%s); cd ZaCore && swift test > ../build/unit.log 2>&1; st=$$?; \
	  grep -E "error:|failed|Executed [0-9]+ tests" ../build/unit.log | tail -20; \
	  echo "unit: $$( [ $$st = 0 ] && echo ok || echo NG )（$$(( $$(date +%s) - start ))秒・全文は build/unit.log）"; exit $$st

snap: build
	@rm -rf build/snap
	@start=$$(date +%s); TZ=Asia/Tokyo "$(APP)/Contents/MacOS/za" -zaSnap "$(CURDIR)/build/snap" -zaFixtures "$(CURDIR)/Fixtures" && \
	  echo "snap: $$(ls build/snap/*.png | wc -l | tr -d ' ') 枚（$$(( $$(date +%s) - start ))秒）"

e2e: build
	@bash scripts/e2e-detach.sh "$(CURDIR)/$(APP)"
	@bash scripts/e2e-task.sh "$(CURDIR)/$(APP)"

install: $(PROJECT)/project.pbxproj
	@test -n "$(TEAM)" || { echo "Team ID がありません"; exit 2; }
	@start=$$(date +%s); $(XCB) -configuration Release build && echo "release build: $$(( $$(date +%s) - start ))秒"
	-@pkill -x za; sleep 1
	@mkdir -p "$(HOME)/Applications"
	@rm -rf "$(HOME)/Applications/za.app.old"
	@if [ -d "$(HOME)/Applications/za.app" ]; then mv "$(HOME)/Applications/za.app" "$(HOME)/Applications/za.app.old"; fi
	ditto "$(APP_REL)" "$(HOME)/Applications/za.app"
	@rm -rf "$(HOME)/Applications/za.app.old"
	open "$(HOME)/Applications/za.app"
	@sleep 3; pgrep -x za >/dev/null && echo "install: ~/Applications/za.app を起動しました（pid $$(pgrep -x za)）" || { echo "起動を確かめられません"; exit 1; }

fixtures:
	python3 Fixtures/make-state.py

clean:
	rm -rf build/dd build/snap $(PROJECT)
