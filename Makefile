.PHONY: build test lint run clean ci-local

build:
	swift build

test:
	./scripts/run-tests.sh

lint:
	gh actions-lock --verify
	./scripts/check-fixtures-redacted.sh

run:
	swift run RightMeow

clean:
	swift package clean

ci-local: lint build test
