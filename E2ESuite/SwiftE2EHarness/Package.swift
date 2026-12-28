// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftE2EHarness",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "SwiftE2EHarness",
            targets: ["SwiftE2EHarness"]
        ),
    ],
    dependencies: [
        .package(name: "AuPiDoX", path: "../.."),
        .package(name: "SwiftE2ESecurityHarness", path: "SecurityHarness"),
    ],
    targets: [
        .target(
            name: "SwiftE2EHarness",
            dependencies: [
                .product(name: "SwiftE2ESecuritySupport", package: "SwiftE2ESecurityHarness"),
                .product(name: "CoreSecurity", package: "AuPiDoX"),
                .product(name: "CoreStorage", package: "AuPiDoX"),
                .product(name: "CoreSearch", package: "AuPiDoX"),
                .product(name: "CoreAI", package: "AuPiDoX"),
                .product(name: "CoreMonetization", package: "AuPiDoX"),
            ]
        ),
        .testTarget(
            name: "SwiftE2EHarnessTests",
            dependencies: [
                "SwiftE2EHarness",
                .product(name: "SwiftE2ESecuritySupport", package: "SwiftE2ESecurityHarness"),
                .product(name: "CoreSecurity", package: "AuPiDoX"),
                .product(name: "CoreStorage", package: "AuPiDoX"),
                .product(name: "CoreSearch", package: "AuPiDoX"),
                .product(name: "CoreAI", package: "AuPiDoX"),
                .product(name: "CoreMonetization", package: "AuPiDoX"),
            ]
        ),
    ]
)
