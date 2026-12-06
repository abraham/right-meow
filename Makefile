.PHONY: build test run clean

CLT_TESTING_PLUGINS := /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
SWIFT_TEST_FLAGS := $(if $(wildcard $(CLT_TESTING_PLUGINS)/libTestingMacros.dylib),-Xswiftc -plugin-path -Xswiftc $(CLT_TESTING_PLUGINS),)

build:
	swift build

test:
	swift test $(SWIFT_TEST_FLAGS)

run:
	swift run RightMeow

clean:
	swift package clean
