// swift-tools-version:6.2
import PackageDescription

// Core and server of shareparty as a local package, so both build and test without the app target
// (CONCEPT.md, "Core as a local Swift package"). The app target in ../.. links these products.
let package = Package(
    name: "Shareparty",
    platforms: [.macOS("26.0")], // Liquid Glass (Tahoe) and up; see CONCEPT.md "Still to decide"
    products: [
        .library(name: "SharepartyCore", targets: ["SharepartyCore"]),
        .library(name: "SharepartyServer", targets: ["SharepartyServer"]),
    ],
    dependencies: [
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.29.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.105.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.37.0"),
        .package(url: "https://github.com/apple/swift-http-types.git", from: "1.8.0"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.21.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", "3.0.0"..<"5.0.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        // libsodium for Argon2id password hashing (CONCEPT.md "Login and session"); compiled from
        // source, so no system dependency and notarization-friendly.
        .package(url: "https://github.com/jedisct1/swift-sodium.git", from: "0.9.1"),
    ],
    targets: [
        .target(
            name: "SharepartyCore",
            dependencies: [
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "Sodium", package: "swift-sodium"),
            ]
        ),
        .target(
            name: "SharepartyServer",
            dependencies: [
                "SharepartyCore",
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdTLS", package: "hummingbird"),
                .product(name: "HummingbirdHTTP2", package: "hummingbird"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "NIOCore", package: "swift-nio"),
            ]
        ),
        .testTarget(name: "SharepartyCoreTests", dependencies: ["SharepartyCore"]),
        .testTarget(name: "SharepartyServerTests", dependencies: [
            "SharepartyServer",
            .product(name: "HummingbirdTesting", package: "hummingbird"),
        ]),
    ]
)
