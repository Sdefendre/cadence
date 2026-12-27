SHELL := /bin/zsh
DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
export DEVELOPER_DIR
JOBS ?= 4
OUT := $(CURDIR)/build
DEST := platform=macOS,arch=arm64
PROJECT := macOS/Cadence.xcodeproj
XCB := xcodebuild -project "$(PROJECT)" -scheme Cadence -destination "$(DEST)" -derivedDataPath "$(OUT)" -onlyUsePackageVersionsFromResolvedFile -jobs $(JOBS) CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=
TEST := $(XCB) -configuration Debug ENABLE_HARDENED_RUNTIME=NO -parallel-testing-enabled NO
APP := $(OUT)/Build/Products/Release/Cadence.app

.PHONY: build model test ui screenshots

build: model
	$(XCB) -configuration Release build
	zsh macOS/Scripts/sign-local-build.sh "$(APP)"
	@echo "Built $(APP)"

model:
	zsh macOS/Scripts/fetch-stem-model.sh

test: model
	$(TEST) -only-testing:CadenceCoreTests -only-testing:CadenceTests test

ui: model
	$(TEST) -only-testing:CadenceUITests/ArrangeWindowUITests -only-testing:CadenceUITests/PluginHostingUITests -only-testing:CadenceUITests/CadenceUITests test

screenshots: model
	$(TEST) -only-testing:CadenceTests/ShowcaseRenderTests test
