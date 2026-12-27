// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SwiftE2ESecurityHarness",
    platforms: [
        .iOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "SwiftE2ESecuritySupport",
            targets: ["SwiftE2ESecuritySupport"]
        ),
    ],
    dependencies: [
        .package(name: "AuPiDoX", path: "../../.."),
    ],
    targets: [
        .target(
            name: "SwiftE2ESecuritySupport",
            dependencies: [
                .product(name: "CoreSecurity", package: "AuPiDoX"),
            ]
        ),
        .testTarget(
            name: "SwiftE2ESecurityTests",
            dependencies: [
                "SwiftE2ESecuritySupport",
                .product(name: "CoreSecurity", package: "AuPiDoX"),
            ]
        ),
    ]
)
