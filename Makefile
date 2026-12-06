.PHONY: build test features lint run clean ci-local

build:
	swift build

test:
	./scripts/run-tests.sh

features:
	./scripts/run-tests.sh --filter FeatureTests

lint:
	gh actions-lock --verify
	./scripts/check-fixtures-redacted.sh

run:
	swift run RightMeow

clean:
	swift package clean

ci-local: lint build test
