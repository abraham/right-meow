.PHONY: build test features ui-smoke check-fixtures format format-check lint run clean ci-local

build:
	swift build

test:
	./scripts/run-tests.sh

features:
	./scripts/run-tests.sh --filter FeatureTests

ui-smoke:
	./scripts/run-ui-smoke.sh

check-fixtures:
	./scripts/check-fixtures-redacted.sh

format:
	./scripts/swift-lint.sh --fix

format-check:
	./scripts/swift-lint.sh

lint: format-check
	gh actions-lock --verify
	./scripts/check-fixtures-redacted.sh

run:
	swift run RightMeow

clean:
	swift package clean

ci-local: lint build test ui-smoke
