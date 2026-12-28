// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "AuPiDoX",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "CoreSecurity", targets: ["CoreSecurity"]),
        .library(name: "CoreStorage", targets: ["CoreStorage"]),
        .library(name: "CoreSearch", targets: ["CoreSearch"]),
        .library(name: "CoreAI", targets: ["CoreAI"]),
        .library(name: "CoreMonetization", targets: ["CoreMonetization"])
    ],
    targets: [
        // Level 0: Linux-only C systemLibrary shims (never linked on Apple/Xcode)
        .systemLibrary(
            name: "CSQLiteLinux",
            path: "Sources/CSQLiteLinux",
            pkgConfig: "sqlite3"
        ),
        .systemLibrary(
            name: "COpenSSLLinux",
            path: "Sources/COpenSSLLinux",
            pkgConfig: "libcrypto"
        ),

        // Level 1: Leaf Core Modules
        .target(
            name: "CoreSecurity",
            dependencies: [
                .target(name: "COpenSSLLinux", condition: .when(platforms: [.linux]))
            ],
            path: "Sources/CoreSecurity"
        ),
        .target(
            name: "CoreAI",
            dependencies: [],
            path: "Sources/CoreAI"
        ),
        .target(
            name: "CoreMonetization",
            dependencies: [],
            path: "Sources/CoreMonetization"
        ),

        // Level 2: Storage (depends on CoreSecurity + CSQLiteLinux on Linux)
        .target(
            name: "CoreStorage",
            dependencies: [
                "CoreSecurity",
                .target(name: "CSQLiteLinux", condition: .when(platforms: [.linux]))
            ],
            path: "Sources/CoreStorage"
        ),

        // Level 3: Dual-Boundary Search
        .target(
            name: "CoreSearch",
            dependencies: [
                "CoreStorage",
                "CoreSecurity",
                "CoreAI"
            ],
            path: "Sources/CoreSearch"
        ),

        // Unit Test Suites
        .testTarget(
            name: "CoreSecurityTests",
            dependencies: ["CoreSecurity"],
            path: "Tests/CoreSecurityTests"
        ),
        .testTarget(
            name: "CoreStorageTests",
            dependencies: ["CoreStorage", "CoreSecurity"],
            path: "Tests/CoreStorageTests"
        ),
        .testTarget(
            name: "CoreSearchTests",
            dependencies: ["CoreSearch", "CoreStorage", "CoreSecurity", "CoreAI"],
            path: "Tests/CoreSearchTests"
        ),
        .testTarget(
            name: "CoreAITests",
            dependencies: ["CoreAI"],
            path: "Tests/CoreAITests"
        ),
        .testTarget(
            name: "CoreMonetizationTests",
            dependencies: ["CoreMonetization"],
            path: "Tests/CoreMonetizationTests"
        )
    ]
)
