.DEFAULT_GOAL := help
SHELL := /bin/bash

PACKAGES := Packages/BiscottiKit Packages/Transcription Packages/AudioCapture Packages/LocalLLM
EXPERIMENT_PACKAGES := experiments/STTLab
LINT_PATHS := $(wildcard Packages App ManualTestApp XPCServices)

# Experiments are built and tested locally but not in CI (GitHub Actions sets CI=true).
ifndef CI
  LOCAL_PACKAGES := $(PACKAGES) $(EXPERIMENT_PACKAGES)
else
  LOCAL_PACKAGES := $(PACKAGES)
endif

# SwiftLint is pinned to an exact version. Homebrew cannot pin a formula version
# in a Brewfile, so a brew-installed SwiftLint drifts between machines and CI —
# and different versions disagree about which rules fire (e.g. force_unwrapping).
# We vendor the pinned portable binary under .tools/ and every target invokes
# $(SWIFTLINT) instead of whatever happens to be on PATH. Bump the version here
# (and the SHA below) to upgrade; the version is in the path so it re-downloads.
SWIFTLINT_VERSION := 0.63.3
SWIFTLINT_SHA256  := fb045e85e7cb3374f42a4840b6b85a0106302afa69035c0c6f29af4a44c810b6
TOOLS_DIR := .tools
SWIFTLINT_DIR := $(TOOLS_DIR)/swiftlint-$(SWIFTLINT_VERSION)
SWIFTLINT := $(SWIFTLINT_DIR)/swiftlint

# SwiftFormat is pinned for the same reason as SwiftLint above: an unpinned brew
# install drifts between machines and CI, and newer versions turn on new default
# rules (e.g. wrapIfStatementBodies in 0.62) that would silently reformat the
# whole codebase. We vendor the pinned binary under .tools/ and invoke
# $(SWIFTFORMAT) everywhere. Bump the version + SHA here to upgrade deliberately.
SWIFTFORMAT_VERSION := 0.61.1
SWIFTFORMAT_SHA256  := b990400779aceb7d7020796eb9ba814d4480543f671d38fc0ff48cb72f04c584
SWIFTFORMAT_DIR := $(TOOLS_DIR)/swiftformat-$(SWIFTFORMAT_VERSION)
SWIFTFORMAT := $(SWIFTFORMAT_DIR)/swiftformat

# Sparkle's release tools (generate_keys, sign_update) for `make appcast`. Pinned
# to the same version as the app's Sparkle package (App/project.yml); bump both
# together. The version is in the path so bumping re-downloads.
SPARKLE_VERSION := 2.11.0
SPARKLE_SHA256  := 34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
SPARKLE_DIR := $(TOOLS_DIR)/sparkle-$(SPARKLE_VERSION)
SPARKLE_SIGN_UPDATE := $(SPARKLE_DIR)/bin/sign_update

.PHONY: help bootstrap generate build test test-ai bench lint format build-app test-app precommit-checks hooks ci clean manual-tests-check sparkle-tools appcast

help: ## List targets
	@grep -E '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | \
	  awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-12s\033[0m %s\n",$$1,$$2}'

bootstrap: $(SWIFTLINT) $(SWIFTFORMAT) ## Install dev tools via Homebrew + pinned SwiftLint/SwiftFormat
	@command -v brew >/dev/null || { echo "Install Homebrew first: https://brew.sh"; exit 1; }
	brew bundle --file=Brewfile

# Fetch + verify the pinned SwiftLint portable binary on demand. The version is
# encoded in the path, so bumping SWIFTLINT_VERSION forces a fresh download.
$(SWIFTLINT):
	@echo "==> Fetching pinned SwiftLint $(SWIFTLINT_VERSION)"
	@mkdir -p "$(SWIFTLINT_DIR)"
	@curl -fL --retry 3 -o "$(SWIFTLINT_DIR)/portable_swiftlint.zip" \
	  "https://github.com/realm/SwiftLint/releases/download/$(SWIFTLINT_VERSION)/portable_swiftlint.zip"
	@if [ -n "$(SWIFTLINT_SHA256)" ]; then \
	  echo "$(SWIFTLINT_SHA256)  $(SWIFTLINT_DIR)/portable_swiftlint.zip" | shasum -a 256 -c - ; \
	else \
	  echo "WARNING: SWIFTLINT_SHA256 is unset — skipping integrity check"; \
	fi
	@cd "$(SWIFTLINT_DIR)" && unzip -o -q portable_swiftlint.zip
	@chmod +x "$(SWIFTLINT)"
	@touch "$(SWIFTLINT)"

# Fetch + verify the pinned SwiftFormat binary on demand (mirrors SwiftLint). The
# version is encoded in the path, so bumping SWIFTFORMAT_VERSION re-downloads.
$(SWIFTFORMAT):
	@echo "==> Fetching pinned SwiftFormat $(SWIFTFORMAT_VERSION)"
	@mkdir -p "$(SWIFTFORMAT_DIR)"
	@curl -fL --retry 3 -o "$(SWIFTFORMAT_DIR)/swiftformat.zip" \
	  "https://github.com/nicklockwood/SwiftFormat/releases/download/$(SWIFTFORMAT_VERSION)/swiftformat.zip"
	@if [ -n "$(SWIFTFORMAT_SHA256)" ]; then \
	  echo "$(SWIFTFORMAT_SHA256)  $(SWIFTFORMAT_DIR)/swiftformat.zip" | shasum -a 256 -c - ; \
	else \
	  echo "WARNING: SWIFTFORMAT_SHA256 is unset — skipping integrity check"; \
	fi
	@cd "$(SWIFTFORMAT_DIR)" && unzip -o -q swiftformat.zip
	@chmod +x "$(SWIFTFORMAT)"
	@touch "$(SWIFTFORMAT)"

# Fetch + verify the pinned Sparkle release tools on demand (mirrors SwiftLint).
$(SPARKLE_SIGN_UPDATE):
	@echo "==> Fetching pinned Sparkle $(SPARKLE_VERSION) tools"
	@mkdir -p "$(SPARKLE_DIR)"
	@curl -fL --retry 3 -o "$(SPARKLE_DIR)/Sparkle.tar.xz" \
	  "https://github.com/sparkle-project/Sparkle/releases/download/$(SPARKLE_VERSION)/Sparkle-$(SPARKLE_VERSION).tar.xz"
	@echo "$(SPARKLE_SHA256)  $(SPARKLE_DIR)/Sparkle.tar.xz" | shasum -a 256 -c -
	@tar -xJf "$(SPARKLE_DIR)/Sparkle.tar.xz" -C "$(SPARKLE_DIR)"
	@touch "$(SPARKLE_SIGN_UPDATE)"

sparkle-tools: $(SPARKLE_SIGN_UPDATE) ## Fetch Sparkle's release tools (generate_keys, sign_update) into .tools/

appcast: $(SPARKLE_SIGN_UPDATE) ## Write appcast.xml for a release: make appcast DMG=path/to/Biscotti.dmg (see specs/releasing.md)
	@test -n "$(DMG)" || { echo "usage: make appcast DMG=path/to/Biscotti.dmg"; exit 1; }
	python3 Tools/make_appcast.py "$(DMG)" --sign-update "$(SPARKLE_SIGN_UPDATE)"

generate: ## Generate Xcode projects from project.yml files
	cd App && xcodegen generate
	cd ManualTestApp && xcodegen generate

# Compiler warnings are errors in `make build` (and therefore `make ci`).
# SwiftLint/SwiftFormat only see style; this is what makes the compiler
# itself strict, so deprecations (e.g. SwiftNIO's NIOAny writes) fail the
# build instead of shipping as noise. NOT yet on `make test`: the test
# targets still carry ~8 pre-existing warnings (swift-testing `#require`
# patterns, a deprecated `String(cString:)`). Once those are fixed, add
# $(SWIFT_STRICT) to the test target too.
SWIFT_STRICT := -Xswiftc -warnings-as-errors

build: ## Build all SPM packages
	@for pkg in $(LOCAL_PACKAGES); do echo "==> Building $$pkg"; swift build --package-path $$pkg $(SWIFT_STRICT) || exit 1; done

test: ## GATING: run package tests (+ the release-tool Python tests)
	@echo "==> Testing Tools (Python)"; python3 -B -m unittest discover -q -s Tools -p 'test_*.py'
	@for pkg in $(LOCAL_PACKAGES); do \
	  echo "==> Testing $$pkg"; \
	  swift test --no-parallel --package-path $$pkg 2>&1 \
	    | grep -E 'recorded an issue|with [0-9]+ issue|Test run with [0-9]|Executed [0-9]+ test|: error:|error generated|no such module|cannot find|Build complete!' ; \
	  rc=$${PIPESTATUS[0]}; [ $$rc -eq 0 ] || exit $$rc; \
	done

test-ai: ## NON-GATING: heavy AI/model tests; LLM suites cover every catalog model (downloads GBs; not in CI)
	@# Run every suite even if an earlier one fails (e.g. a missing model failing
	@# allCatalogModelsOnDisk), then fail if any did.
	@status=0; \
	echo "==> test-ai: Packages/Transcription"; BISCOTTI_RUN_AI_TESTS=1 swift test --package-path Packages/Transcription || status=1; \
	echo "==> test-ai: Packages/LocalLLM"; BISCOTTI_RUN_AI_TESTS=1 swift test --package-path Packages/LocalLLM || status=1; \
	echo "==> test-ai: Packages/BiscottiKit (IntelligenceAITests)"; BISCOTTI_RUN_AI_TESTS=1 swift test --package-path Packages/BiscottiKit --filter IntelligenceAITests || status=1; \
	exit $$status

bench: ## NON-GATING: FTS5 search benchmarks (SLOW ~12 min; prints report)
	BISCOTTI_RUN_BENCH=1 swift test --no-parallel --package-path Packages/BiscottiKit --filter "SearchBenchmark"

lint: $(SWIFTLINT) $(SWIFTFORMAT) ## Check formatting + lint (non-mutating)
	$(SWIFTFORMAT) $(LINT_PATHS) --lint --quiet --cache ignore
	$(SWIFTLINT) lint --strict --quiet --no-cache $(LINT_PATHS)

format: $(SWIFTLINT) $(SWIFTFORMAT) ## Auto-format then autofix lint
	$(SWIFTFORMAT) $(LINT_PATHS) --quiet --cache ignore
	$(SWIFTLINT) lint --fix --quiet --no-cache $(LINT_PATHS)

precommit-checks: ## The pre-commit checks (format + lint + test); the hook and hooks-mcp both call this
	$(MAKE) format
	$(MAKE) lint
	$(MAKE) test

build-app: generate ## NON-GATING: build both apps via xcodebuild (ad-hoc)
	cd App && xcodebuild -quiet -project Biscotti.xcodeproj -scheme Biscotti \
	  -destination 'platform=macOS,arch=arm64' \
	  -configuration Debug CODE_SIGNING_ALLOWED=YES \
	  CODE_SIGN_IDENTITY="-" DEVELOPMENT_TEAM="" build
	cd ManualTestApp && xcodebuild -quiet -project ManualTestApp.xcodeproj -scheme ManualTestApp \
	  -destination 'platform=macOS,arch=arm64' \
	  -configuration Debug CODE_SIGNING_ALLOWED=YES build

test-app: generate ## NON-GATING: app test scheme (empty for now)
	cd App && xcodebuild -quiet -project Biscotti.xcodeproj -scheme Biscotti \
	  -destination 'platform=macOS,arch=arm64' \
	  -configuration Debug test

hooks: ## Enable the opt-in pre-commit hook
	git config core.hooksPath .githooks
	@echo "Pre-commit hook enabled (.githooks)."

ci: lint test build ## What the gating CI job runs

manual-tests-check: ## Check that all manual test step IDs have been run (expected RED until Phase 4.5)
	swift run --package-path Packages/BiscottiKit manual-tests-check ManualTestApp/Results/manual_test_results.json

clean: ## Remove build artifacts + generated projects
	rm -rf .build App/Biscotti.xcodeproj ManualTestApp/ManualTestApp.xcodeproj
	@for pkg in $(PACKAGES); do rm -rf $$pkg/.build; done
	@for pkg in $(EXPERIMENT_PACKAGES); do rm -rf $$pkg/.build; done
	rm -rf ~/Library/Developer/Xcode/DerivedData/Biscotti-*
	rm -rf ~/Library/Developer/Xcode/DerivedData/ManualTestApp-*
