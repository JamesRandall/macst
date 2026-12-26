// swift-tools-version: 6.2
import PackageDescription

// The core is Rust: scripts/build-core.sh makes build/lib/libst.a first
// (scripts/build-app.sh does everything).
let package = Package(
    name: "MacST",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "macst-mcp", targets: ["macst-mcp"]),
        .executable(name: "MacST", targets: ["MacST"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        .systemLibrary(name: "CST", path: "ffi/include"),
        .target(name: "STKit", dependencies: ["CST"], path: "Apps/STKit",
                linkerSettings: [.unsafeFlags(["-L\(Context.packageDirectory)/build/lib"])]),
        .target(name: "STAgent", dependencies: ["STKit"], path: "Tools/STAgent"),
        .executableTarget(name: "macst-mcp", dependencies: ["STAgent"], path: "Tools/macst-mcp"),
        .executableTarget(
            name: "MacST",
            dependencies: ["STKit", "STAgent", .product(name: "Sparkle", package: "Sparkle")],
            path: "Apps/MacST",
            exclude: ["Info.plist", "Resources"],
            // Sparkle.framework is embedded in Contents/Frameworks.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "STAgentTests", dependencies: ["STAgent"], path: "Tests/STAgentTests"),
    ],
    swiftLanguageModes: [.v5]
)
