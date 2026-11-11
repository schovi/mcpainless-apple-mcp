// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "amcp",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AMCPCore", targets: ["AMCPCore"])],
    dependencies: [.package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1")],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .target(name: "AMCPCore", dependencies: ["CSQLite"]),
        .testTarget(name: "AMCPTests", dependencies: ["AMCPCore"], exclude: ["ReaderTests.swift", "ReminderWriterTests.swift", "ApplicationTests.swift"]),
    ]
)
