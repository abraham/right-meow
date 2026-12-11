// swift-tools-version: 6.2

import PackageDescription

let strictConcurrencySettings: [SwiftSetting] = [
    .enableUpcomingFeature("ExistentialAny"),
    .enableUpcomingFeature("InternalImportsByDefault"),
]

let package = Package(
    name: "RightMeow",
    platforms: [
        .macOS(.v26)
    ],
    products: [
        // Only the app is a product. Library targets use `package` access and are not importable outside this package.
        .executable(name: "RightMeow", targets: ["RightMeowApp"])
    ],
    traits: [
        .trait(
            name: "UITesting",
            description:
                "Compiles the --uitesting fixtures and smoke driver into RightMeow. Used only by scripts/run-ui-smoke.sh; never enabled for release builds."
        )
    ],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.12.1")
    ],
    targets: [
        .target(
            name: "Domain",
            dependencies: [],
            swiftSettings: strictConcurrencySettings
        ),
        .target(
            name: "GitHubAPI",
            dependencies: ["Domain"],
            swiftSettings: strictConcurrencySettings
        ),
        .target(
            name: "Storage",
            dependencies: [
                "Domain",
                .product(name: "GRDB", package: "GRDB.swift"),
            ],
            swiftSettings: strictConcurrencySettings
        ),
        .target(
            name: "AI",
            dependencies: ["Domain"],
            swiftSettings: strictConcurrencySettings
        ),
        .target(
            name: "AppCore",
            dependencies: ["Domain", "GitHubAPI", "Storage", "AI"],
            swiftSettings: strictConcurrencySettings
        ),
        .target(
            name: "UI",
            dependencies: ["Domain"],
            swiftSettings: strictConcurrencySettings
        ),
        .target(
            name: "TestSupport",
            dependencies: ["Domain", "GitHubAPI", "Storage"],
            swiftSettings: strictConcurrencySettings
        ),
        .target(
            name: "AppComposition",
            dependencies: ["Domain", "GitHubAPI", "Storage", "AI", "AppCore", "UI"],
            swiftSettings: strictConcurrencySettings
        ),
        .executableTarget(
            name: "RightMeowApp",
            dependencies: [
                "Domain", "GitHubAPI", "Storage", "AI", "AppCore", "UI", "AppComposition",
                .target(name: "TestSupport", condition: .when(traits: ["UITesting"])),
            ],
            resources: [
                .copy("Resources/AppIcon.icns")
            ],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "DomainTests",
            dependencies: ["Domain"],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "GitHubAPITests",
            dependencies: ["GitHubAPI", "Domain", "TestSupport"],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "StorageTests",
            dependencies: ["Storage", "Domain", "TestSupport"],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "AITests",
            dependencies: ["AI", "Domain"],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "AppCoreTests",
            dependencies: ["AppCore", "Domain", "GitHubAPI", "Storage", "AI", "TestSupport"],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "UIUnitTests",
            dependencies: ["UI", "Domain"],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "AppCompositionTests",
            dependencies: ["AppComposition", "AppCore", "UI", "Domain", "GitHubAPI", "Storage", "TestSupport"],
            swiftSettings: strictConcurrencySettings
        ),
        .testTarget(
            name: "FeatureTests",
            dependencies: ["Domain", "GitHubAPI", "Storage", "AI", "AppCore", "TestSupport"],
            swiftSettings: strictConcurrencySettings
        ),
    ],
    swiftLanguageModes: [.v6]
)
