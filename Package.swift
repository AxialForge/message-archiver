// swift-tools-version:5.9
import PackageDescription

// SQLCipher uses Apple's CommonCrypto on macOS and OpenSSL on Linux (tests only).
let package = Package(
    name: "MessageArchiver",
    platforms: [.macOS("14.4")],
    products: [
        .library(name: "ArchiveCore", targets: ["ArchiveCore"]),
        .executable(name: "message-archiver", targets: ["message-archiver"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0"),
    ],
    targets: [
        .target(
            name: "CSQLCipher",
            exclude: ["LICENSE.md"],
            cSettings: [
                .define("SQLITE_HAS_CODEC"),
                .define("SQLITE_TEMP_STORE", to: "2"),
                .define("SQLITE_THREADSAFE", to: "1"),
                .define("SQLITE_ENABLE_FTS5"),
                .define("SQLITE_OMIT_LOAD_EXTENSION"),
                .define("SQLITE_EXTRA_INIT", to: "sqlcipher_extra_init"),
                .define("SQLITE_EXTRA_SHUTDOWN", to: "sqlcipher_extra_shutdown"),
                .define("HAVE_USLEEP", to: "1"),
                .define("HAVE_STDINT_H", to: "1"),
                .define("NDEBUG"),
                .define("SQLCIPHER_CRYPTO_CC", .when(platforms: [.macOS])),
                .define("SQLCIPHER_CRYPTO_OPENSSL", .when(platforms: [.linux])),
            ],
            linkerSettings: [
                .linkedFramework("Security", .when(platforms: [.macOS])),
                .linkedFramework("Foundation", .when(platforms: [.macOS])),
                .linkedLibrary("crypto", .when(platforms: [.linux])),
                .linkedLibrary("m", .when(platforms: [.linux])),
            ]
        ),
        .target(
            name: "ArchiveCore",
            dependencies: ["CSQLCipher", .product(name: "Crypto", package: "swift-crypto")]
        ),
        .executableTarget(name: "message-archiver", dependencies: ["ArchiveCore"]),
        // Generates made-up Messages databases. No real data belongs in this repo.
        .target(name: "ArchiveTestSupport", dependencies: ["ArchiveCore"]),
        .executableTarget(name: "make-fixture", dependencies: ["ArchiveTestSupport"]),
        .testTarget(name: "ArchiveCoreTests", dependencies: ["ArchiveCore", "ArchiveTestSupport"]),
    ]
)

#if os(macOS)
// The app needs SwiftUI. The engine and its tests also build on Linux.
package.targets.append(.executableTarget(name: "MessageArchiverApp", dependencies: ["ArchiveCore"]))
#endif
