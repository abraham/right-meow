.PHONY: build test features ui-smoke check-fixtures format format-check lint run clean ci-local \
        macos-build macos-test macos-features macos-ui-smoke macos-check-fixtures \
        macos-format macos-format-check macos-lint macos-run macos-clean \
        website-dev website-build website-format website-lint

# Convenience aliases (defaulting to the macOS app)
build: macos-build
test: macos-test
features: macos-features
ui-smoke: macos-ui-smoke
check-fixtures: macos-check-fixtures
format: macos-format
format-check: macos-format-check
run: macos-run
clean: macos-clean

# macOS app targets
macos-build:
	swift build --package-path macos

macos-test:
	./macos/scripts/run-tests.sh

macos-features:
	./macos/scripts/run-tests.sh --filter FeatureTests

macos-ui-smoke:
	./macos/scripts/run-ui-smoke.sh

macos-check-fixtures:
	./macos/scripts/check-fixtures-redacted.sh

macos-format:
	./macos/scripts/swift-lint.sh --fix

macos-format-check:
	./macos/scripts/swift-lint.sh

macos-lint: macos-format-check macos-check-fixtures

macos-run:
	swift run --package-path macos RightMeow

macos-clean:
	swift package --package-path macos clean

# Static website targets (Astro)
website-dev:
	npm --prefix website start

website-build:
	npm --prefix website run build

website-format:
	npm --prefix website run format

website-lint:
	./website/scripts/lint.sh

# Repository-wide gates
lint: macos-lint website-lint
	gh actions-lock --verify

ci-local: lint macos-build macos-test macos-ui-smoke
