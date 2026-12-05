# 座（za）iPhone 版 — よく使う手順（かけら帳 ios/Makefile と同じ組み立て）
#
#   make unit      画面に依らない決まり（App/Core）を Mac で直接 swift test（シミュレータを起こさない・数秒）
#   make build     シミュレータ向けにビルド（Team ID 不要・アドホック署名）
#   make snap      擬似データ（App/Demo.swift）で一覧と会話を build/snap/list.png・folders.png・conv.png・working.png・photos.png に撮る。撮ったらシミュレータを止める
#   make down      シミュレータを止める
#   make icon      アイコンを描き直す（scripts/gen-icon.swift）
#   make archive   TestFlight 向けアーカイブ（既定は Beta＝最適化なし）。~/.config/za/relay.json の url・phoneToken から
#                  Secrets.xcconfig（gitignore）を作って埋め込む（値は表示しない）
#   make upload    API キーで App Store Connect へ上げる（Release.local.env と .p8 が要る）
#   make release   archive → upload（ビルド番号は日時で自動）
#
# iOS のビルド（build・snap・archive）は scripts/step.sh の錠で、ほかのアプリの iOS ビルドと同時に1本。
# Team ID は ~/.config/kazoku-keijiban/team-id か `make ... TEAM=XXXXXXXXXX`（表示しない）。
# xcodebuild・simctl・swift test は Claude Code の sandbox の中では動かない（sandbox の外で動かす）。

SHELL   := /bin/bash
PROJECT = za-ios.xcodeproj
SCHEME  = ZaPhone
BUNDLE  = jp.kechiiiiin.za
CONF    = $(HOME)/.config/kazoku-keijiban
TEAM   ?= $(shell cat $(CONF)/team-id 2>/dev/null)
export ZA_TEAM_ID = $(TEAM)
SIM       ?= Za-iPhone
SIM_TYPE  ?= iPhone 17
APP     = build-sim/Build/Products/Debug-iphonesimulator/ZaPhone.app
ARCHIVE = build/ZaPhone.xcarchive
RELAY_JSON ?= $(HOME)/.config/za/relay.json
SECRETS = Secrets.xcconfig

.PHONY: unit build snap down icon generate archive archive-optimized export-testflight upload release secrets \
	require-team require-asc-key require-sim clean FORCE

build/.srclist: FORCE
	@mkdir -p build
	@find App -type f | sort > $@.tmp; if cmp -s $@.tmp $@; then rm $@.tmp; else mv $@.tmp $@; fi
$(PROJECT)/project.pbxproj: project.yml build/.srclist
	xcodegen generate --quiet
generate:
	xcodegen generate

unit:
	@mkdir -p build
	@scripts/step.sh unit --nolock -- bash -c 'swift test --scratch-path .build > build/unit.log 2>&1'; rc=$$?; \
	  grep -E "error:|Executed [0-9]+ tests|with [1-9][0-9]* failures" build/unit.log | tail -5; \
	  echo "unit: $$( [ $$rc = 0 ] && echo ok || echo NG )（全文は build/unit.log）"; exit $$rc

require-sim:
	@xcrun simctl list devices | grep -q "$(SIM) (" || xcrun simctl create "$(SIM)" "$(SIM_TYPE)" > /dev/null

build: $(PROJECT)/project.pbxproj require-sim
	@scripts/step.sh build -- bash -c "xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
	  -destination 'platform=iOS Simulator,name=$(SIM)' -derivedDataPath build-sim CODE_SIGN_IDENTITY=- build > build/build.log 2>&1"; \
	  grep -E '(error|warning):' build/build.log | grep -v 'appintentsmetadataprocessor' | head -20; \
	  grep -q 'BUILD SUCCEEDED' build/build.log && echo "build: ok" || { echo "❌ ビルドに失敗（build/build.log）"; exit 1; }

snap: build
	@SIM="$(SIM)" APP="$(CURDIR)/$(APP)" BUNDLE=$(BUNDLE) scripts/step.sh snap -- scripts/snap.sh

down:
	-@xcrun simctl shutdown "$(SIM)" 2>/dev/null; echo "シミュレータ $(SIM) を止めました"

icon:
	swift scripts/gen-icon.swift App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png

# ---------------- TestFlight ----------------
RELEASE_ENV   = Release.local.env
EXPORT_DIR    = build/export
EXPORT_PLIST  = build/ExportOptions.generated.plist
ARCH_CONF    ?= Beta
RELEASE_DD    = build/release-$(shell echo $(ARCH_CONF) | tr A-Z a-z)
DESTINATION  ?= export
ifndef BUILD_NUMBER
BUILD_NUMBER := $(shell date +%Y%m%d.1%H%M)
endif

env_value = $(strip $(shell sed -n 's/^$(1)=//p' $(RELEASE_ENV) 2>/dev/null | tail -1))
ASC_KEY_ID    ?= $(call env_value,ASC_KEY_ID)
ASC_ISSUER_ID ?= $(call env_value,ASC_ISSUER_ID)
ASC_KEY_PATH  ?= $(call env_value,ASC_KEY_PATH)
ifeq ($(strip $(ASC_KEY_PATH)),)
ASC_KEY_PATH := $(HOME)/.appstoreconnect/private_keys/AuthKey_$(ASC_KEY_ID).p8
endif
ASC_KEY_PATH := $(patsubst ~/%,$(HOME)/%,$(ASC_KEY_PATH))
ifneq ($(and $(ASC_KEY_ID),$(ASC_ISSUER_ID),$(wildcard $(ASC_KEY_PATH))),)
AUTH_FLAGS = -authenticationKeyPath "$(ASC_KEY_PATH)" -authenticationKeyID $(ASC_KEY_ID) -authenticationKeyIssuerID $(ASC_ISSUER_ID)
endif

require-team:
	@test -n "$(TEAM)" || { echo "❌ Team ID がありません（$(CONF)/team-id か TEAM=XXXXXXXXXX）"; exit 1; }

require-asc-key:
	@test -n "$(ASC_KEY_ID)" -a -n "$(ASC_ISSUER_ID)" || { echo "ASC_KEY_ID / ASC_ISSUER_ID がありません。Release.example.env を見て Release.local.env を作ってください"; exit 1; }
	@test -f "$(ASC_KEY_PATH)" || { echo "API キーがありません: ~/.appstoreconnect/private_keys/AuthKey_<KEY_ID>.p8"; exit 1; }

## ~/.config/za/relay.json（url・phoneToken）→ Secrets.xcconfig（gitignore・0600）。値は表示しない。無ければ失敗
secrets:
	@umask 077; RELAY_JSON="$(RELAY_JSON)" OUT="$(SECRETS)" python3 scripts/make-secrets.py

archive: require-team require-asc-key secrets $(PROJECT)/project.pbxproj
	@mkdir -p build
	rm -rf $(ARCHIVE)
	@echo "ビルド番号 $(BUILD_NUMBER)・構成 $(ARCH_CONF) で archive します"
	@BUILD_NUMBER=$(BUILD_NUMBER) CONF_NAME=$(ARCH_CONF) scripts/step.sh archive -- bash -c "xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration $(ARCH_CONF) \
	  -destination 'generic/platform=iOS' -derivedDataPath $(RELEASE_DD) -archivePath $(ARCHIVE) \
	  -allowProvisioningUpdates $(AUTH_FLAGS) CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) archive > build/archive.log 2>&1" || true
	@grep -E '(error|warning):|ARCHIVE (SUCCEEDED|FAILED)' build/archive.log || true
	@grep -q 'ARCHIVE SUCCEEDED' build/archive.log || { echo "archive に失敗しました（全文は build/archive.log）"; exit 1; }
	@echo "できました: $(ARCHIVE)（ビルド $(BUILD_NUMBER)・$(ARCH_CONF)）。上げるなら make upload"

archive-optimized:
	$(MAKE) archive ARCH_CONF=Release

export-testflight: require-team require-asc-key
	@test -d $(ARCHIVE) || { echo "$(ARCHIVE) がありません。先に make archive"; exit 1; }
	rm -rf $(EXPORT_DIR)
	@mkdir -p $(EXPORT_DIR)
	cp ExportOptions.plist $(EXPORT_PLIST)
	@plutil -replace teamID -string "$(TEAM)" $(EXPORT_PLIST)
	plutil -replace destination -string $(DESTINATION) $(EXPORT_PLIST)
	@bn=$$(/usr/libexec/PlistBuddy -c 'Print :ApplicationProperties:CFBundleVersion' $(ARCHIVE)/Info.plist); \
	  stage=export; [ "$(DESTINATION)" = upload ] && stage=upload; \
	  BUILD_NUMBER=$$bn scripts/step.sh $$stage --nolock -- bash -c "xcodebuild -exportArchive -archivePath $(ARCHIVE) -exportPath $(EXPORT_DIR) \
	  -exportOptionsPlist $(EXPORT_PLIST) -allowProvisioningUpdates $(AUTH_FLAGS) > build/export.log 2>&1" || true; \
	  grep -E '(error|warning):|EXPORT (SUCCEEDED|FAILED)|Upload|Uploaded|uploaded' build/export.log || true; \
	  grep -q 'EXPORT SUCCEEDED' build/export.log || { echo "export に失敗しました（全文は build/export.log）"; exit 1; }; \
	  if [ "$(DESTINATION)" = export ]; then ls -lh $(EXPORT_DIR)/*.ipa; else echo "App Store Connect へ上げました（処理が済むと TestFlight に出る）"; fi

## API キーで App Store Connect へ上げる（先に make archive）。アプリのレコードは App Store Connect で先に作っておく
upload: require-asc-key
	$(MAKE) export-testflight DESTINATION=upload

release: archive upload

clean:
	rm -rf build build-sim $(PROJECT) .build .swiftpm
	rm -f $(SECRETS)
