# 既定の target はテスト。ビルドとテストは GitHub Actions (.github/workflows) で実行する。
.DEFAULT_GOAL := test

PROJECT := ReplyBrowser.xcodeproj
SCHEME := ReplyBrowser
BUILD_DIR := build
MARKETING_VERSION ?= 0.1.0

# UI テストのプロセスへ渡す環境変数 (xcodebuild は TEST_RUNNER_ を外した名前で渡す)。
export TEST_RUNNER_FIXTURES_DIR
export TEST_RUNNER_HTML_PLAN_PAGE

.PHONY: project build test release

project:
	xcodegen generate

# テストを含めずにアプリだけをビルドする (CodeQL の解析が使う)。
build: project
	xcodebuild build -project $(PROJECT) -scheme $(SCHEME) -destination 'platform=macOS' \
		-derivedDataPath $(BUILD_DIR)/DerivedData

test: project
	xcodebuild test -project $(PROJECT) -scheme $(SCHEME) -destination 'platform=macOS' \
		-derivedDataPath $(BUILD_DIR)/DerivedData

# Release ビルドを build/ReplyBrowser.app.zip にまとめる。
release: project
	xcodebuild build -project $(PROJECT) -scheme $(SCHEME) -configuration Release -destination 'generic/platform=macOS' \
		-derivedDataPath $(BUILD_DIR)/DerivedData ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO MARKETING_VERSION=$(MARKETING_VERSION)
	ditto -c -k --keepParent $(BUILD_DIR)/DerivedData/Build/Products/Release/ReplyBrowser.app $(BUILD_DIR)/ReplyBrowser.app.zip
