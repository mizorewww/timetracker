# Timetracker — 唯一开发入口:构建、测试、发布、版本与钩子。
# Xcode 构建阶段与 pre-commit 钩子也经由本文件;Python 实现位于 tools/timetracker_tools/。

SHELL       := /bin/bash
.DEFAULT_GOAL := help

PROJECT          := timetracker.xcodeproj
SCHEME           := timetracker
DEVELOPMENT_TEAM ?= LT98S43NKA
CONFIGURATION    ?= Debug
TEST_ONLY        ?= timetrackerTests
SWIFT_ROOTS      := timetracker timetrackerTests timetrackerUITests timetrackerWatchApp \
                    timetrackerWidgetExtension timetrackerLiveActivityExtension SharedLiveActivity
LOCALIZATION_FLAGS ?=
UI_TEST_DEVICE_TYPE ?= com.apple.CoreSimulator.SimDeviceType.iPhone-Duo
UI_TEST_ONLY ?= timetrackerUITests/AdaptiveShellUITests
UI_TEST_RESULT_ROOT ?= build/UITestResults
NIGHTLY_PLATFORMS ?= ios mac

# Xcode 构建阶段与 GUI git 客户端的 PATH 不含 Homebrew(swiftformat)。
export PATH := /opt/homebrew/bin:/usr/local/bin:$(PATH)
TOOL := PYTHONPATH=$(CURDIR)/tools python3 -m timetracker_tools

.PHONY: help
help: ## 列出所有目标
	@echo "Timetracker 开发入口(详见 README.md)。运行 make <目标> 即可。"
	@echo
	@awk 'BEGIN {FS = ":.*##"} \
	         /^# ── / { sub(/^# ── +/,""); sub(/ +──+$$/,""); print "\n" $$0; next } \
	         /^[a-zA-Z][a-zA-Z0-9_-]*:.*##/ { printf "  %-20s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)

# ── Hooks & 版本 ──────────────────────────────────────────────
.PHONY: install-hooks
install-hooks: ## 启用 pre-commit 钩子(localization + SwiftFormat lint,clone 后执行一次)
	git config core.hooksPath .githooks

.PHONY: bump-version
bump-version: ## 发布前手动递增 marketing/build 版本
	@$(TOOL).bump_marketing_version

# ── 构建 / 测试 ────────────────────────────────────────────────
.PHONY: build-ios
build-ios: ## 构建 iOS app(generic/platform=iOS)
	xcodebuild build -project $(PROJECT) -scheme $(SCHEME) \
	  -configuration $(CONFIGURATION) -destination 'generic/platform=iOS' \
	  DEVELOPMENT_TEAM=$(DEVELOPMENT_TEAM) -allowProvisioningUpdates

.PHONY: build-macos
build-macos: ## 构建 Mac app(Mac Catalyst)
	xcodebuild build -project $(PROJECT) -scheme $(SCHEME) \
	  -configuration $(CONFIGURATION) -destination 'generic/platform=macOS,variant=Mac Catalyst' \
	  DEVELOPMENT_TEAM=$(DEVELOPMENT_TEAM) -allowProvisioningUpdates

.PHONY: build-install-all
build-install-all: ## 构建 iOS+Watch 与 macOS(默认 Release),安装到设备并复制到 /Applications
	@$(TOOL).build_install_all

.PHONY: test
test: ## Mac Catalyst 单元测试(timetrackerTests)
	xcodebuild test -project $(PROJECT) -scheme $(SCHEME) \
	  -configuration $(CONFIGURATION) \
	  -destination 'platform=macOS,variant=Mac Catalyst' -only-testing:$(TEST_ONLY) \
	  -parallel-testing-enabled NO ENABLE_TESTABILITY=YES

.PHONY: test-ui-ios
test-ui-ios: ## 在自清理的临时 iOS 模拟器中运行所选 XCUITest
	@set -eu; \
	  run_id="$$(date +%Y%m%d-%H%M%S)"; \
	  result_root="$(CURDIR)/$(UI_TEST_RESULT_ROOT)"; \
	  result_bundle="$$result_root/iOS-$$run_id.xcresult"; \
	  mkdir -p "$$result_root"; \
	  simulator_udid="$$(xcrun simctl create \
	    "TimeTracker UI $$run_id" \
	    "$(UI_TEST_DEVICE_TYPE)")"; \
	  cleanup_ui_test() { \
	    xcrun simctl terminate "$$simulator_udid" me.mezorewww.timetracker >/dev/null 2>&1 || true; \
	    xcrun simctl shutdown "$$simulator_udid" >/dev/null 2>&1 || true; \
	    xcrun simctl delete "$$simulator_udid" >/dev/null 2>&1 || true; \
	  }; \
	  trap cleanup_ui_test EXIT INT TERM; \
	  xcrun simctl boot "$$simulator_udid"; \
	  xcrun simctl bootstatus "$$simulator_udid" -b; \
	  xcodebuild test -project $(PROJECT) -scheme $(SCHEME) \
	    -configuration Debug \
	    -destination "platform=iOS Simulator,id=$$simulator_udid" \
	    -resultBundlePath "$$result_bundle" \
	    -only-testing:$(UI_TEST_ONLY) \
	    -parallel-testing-enabled NO

.PHONY: test-ui-macos
test-ui-macos: ## 在 Mac(Mac Catalyst)上运行所选 XCUITest
	@set -eu; \
	  run_id="$$(date +%Y%m%d-%H%M%S)"; \
	  result_root="$(CURDIR)/$(UI_TEST_RESULT_ROOT)"; \
	  result_bundle="$$result_root/macOS-$$run_id.xcresult"; \
	  mkdir -p "$$result_root"; \
	  xcodebuild test -project $(PROJECT) -scheme $(SCHEME) \
	    -destination 'platform=macOS,variant=Mac Catalyst' \
	    -resultBundlePath "$$result_bundle" \
	    -only-testing:$(UI_TEST_ONLY) \
	    -parallel-testing-enabled NO

# ── 校验 ──────────────────────────────────────────────────────
.PHONY: localization-check
localization-check: ## 校验所有 .xcstrings 资源在三语种间 key 一致
	@$(TOOL).localization_check $(LOCALIZATION_FLAGS)

# ── 格式化 ────────────────────────────────────────────────────
.PHONY: format
format: ## 用 SwiftFormat 原地格式化所有 Swift 源
	swiftformat --config .swiftformat $(SWIFT_ROOTS)

.PHONY: format-check
format-check: ## 只读校验 Swift 源是否符合 SwiftFormat(不修改)
	swiftformat $(SWIFT_ROOTS) --config .swiftformat --lint

# ── 发布 ──────────────────────────────────────────────────────
.PHONY: export-artifacts
export-artifacts: ## 归档并导出签名产物(iOS IPA + macOS app/zip)
	@$(TOOL).export_signed_artifacts

.PHONY: testflight
testflight: ## 归档 iOS app 并上传到 App Store Connect(先 make bump-version)
	rm -rf build/TestFlight
	xcodebuild archive -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
	  -destination 'generic/platform=iOS' -archivePath build/TestFlight/App.xcarchive \
	  DEVELOPMENT_TEAM=$(DEVELOPMENT_TEAM) -allowProvisioningUpdates
	@# 导出要用系统的 rsync,Homebrew 的会让它报 Copy failed。
	PATH=/usr/bin:/bin:/usr/sbin:/sbin xcodebuild -exportArchive \
	  -archivePath build/TestFlight/App.xcarchive -exportPath build/TestFlight/Export \
	  -exportOptionsPlist BuildSupport/ExportOptions-iOS-testflight.plist -allowProvisioningUpdates

.PHONY: nightly
nightly: ## 构建公开的 nightly:未签名 IPA + Mac DMG(签名见 build_nightly.py)
	@$(TOOL).build_nightly $(NIGHTLY_PLATFORMS)

.PHONY: build-info
build-info: ## 写入 AppBuildInfo.plist(通常由 Xcode 构建阶段调用)
	@$(TOOL).write_build_info_plist

# ── 清理 ──────────────────────────────────────────────────────
.PHONY: clean
clean: ## 删除 build/(导出、归档、安装产物与测试结果)
	rm -rf build
