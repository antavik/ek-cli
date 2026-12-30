# `make` alone builds the debug binary; `make help` lists every command.

SWIFT_FILES := Sources Tests Package.swift

.PHONY: debug release dist test test-live lint format check help

# A heading before each step, to tell one tool's output from the next.
step = @printf '\n==================== %s ====================\n' '$(1)'

# Finder hides .build, so link `build` to it, unless that name is taken.
link_build = @[ -e build ] || ln -s .build build

debug: ## Debug build: .build/debug/ek-cli
	swift build
	$(link_build)

release: ## Release build, signed with the EventKit entitlements: .build/release/ek-cli
	./build.sh
	$(link_build)

dist: ## Signed, notarized release archive in dist/: make dist VERSION=2.0.0 [PUBLISH=1]
	./dist.sh "$(VERSION)" $(if $(filter 1,$(PUBLISH)),--publish,)

test: ## Run the tests
	$(call step,tests)
	swift test
	$(link_build)

# Each names its calendar or list ek-cli-test-… and removes it again; see
# Tests/ekcliTests/LiveStore.swift. `make test` skips them.
test-live: ## Run the tests that write to Calendar and Reminders, each in a calendar of its own
	$(call step,live tests)
	EK_CLI_LIVE_TESTS=1 swift test --filter Live
	$(link_build)

# swift-format owns layout and syntax style, SwiftLint the rest: see .swiftlint.yml.
lint: ## Run swift-format and SwiftLint; fix formatting with `make format`
	$(call step,swift-format)
	swift format lint --strict --recursive $(SWIFT_FILES)
	$(call step,SwiftLint)
	@command -v swiftlint >/dev/null || { echo "swiftlint not found: brew install swiftlint" >&2; exit 1; }
	swiftlint lint --quiet

format: ## Rewrite the sources in place to the style `make lint` checks
	swift format format --in-place --recursive $(SWIFT_FILES)

check: lint test ## What a change must pass: linters, then tests
	$(call step,check passed)

# Prints each target with the text after its `##`.
help: ## List these commands
	@awk -F ':.*## ' '/^[a-z-]+:.*## / { printf "  make %-9s %s\n", $$1, $$2 }' $(MAKEFILE_LIST)
