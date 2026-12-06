.PHONY: build test features ui-smoke lint run clean ci-local

build:
	swift build

test:
	./scripts/run-tests.sh

features:
	./scripts/run-tests.sh --filter FeatureTests

ui-smoke:
	./scripts/run-ui-smoke.sh

lint:
	gh actions-lock --verify
	./scripts/check-fixtures-redacted.sh

run:
	swift run RightMeow

clean:
	swift package clean

ci-local: lint build test ui-smoke
