// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ArchiveKit",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "ArchiveKit", targets: ["ArchiveKit"]),
        .executable(name: "archivekit-bench", targets: ["ArchiveKitBench"]),
    ],
    targets: [
        // libarchive ships with macOS; the SDK has the library but not its
        // headers, so the two public ones are kept here (BSD licence).
        .systemLibrary(name: "CLibArchive", path: "Sources/CLibArchive"),
        .target(name: "ArchiveKit", dependencies: ["CLibArchive"]),
        .executableTarget(name: "ArchiveKitBench", dependencies: ["ArchiveKit"]),
        .testTarget(
            name: "ArchiveKitTests",
            dependencies: ["ArchiveKit"],
            resources: [.copy("Fixtures/ZipCrypto"), .copy("Fixtures/Compressed")]
        ),
    ]
)
