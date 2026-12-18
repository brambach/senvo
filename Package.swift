// swift-tools-version: 5.10
import PackageDescription
// The Apple SDK supplies SQLite directly. Linux can locate it via pkg-config.
#if os(Linux)
let sqliteConfig: String? = "sqlite3"
#else
let sqliteConfig: String? = nil
#endif

let package = Package(
    name: "Senvo",
    platforms: [.macOS("26.0"), .iOS("26.0")],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: sqliteConfig, providers: [.apt(["libsqlite3-dev"])]),
        .target(name: "SenvoCore", dependencies: ["CSQLite"]),
        .testTarget(name: "SenvoCoreTests", dependencies: ["SenvoCore"])
    ]
)
