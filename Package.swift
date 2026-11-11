// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "amcp",
    platforms: [.macOS(.v14)],
    products: [.library(name: "AMCPCore", targets: ["AMCPCore"])],
    dependencies: [.package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1")],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .systemLibrary(name: "CZlib", pkgConfig: "zlib"),
        .target(name: "AMCPCore", dependencies: ["CSQLite"]),
        .target(name: "RemindersBackend", dependencies: ["AMCPCore"]),
        .target(name: "MessagesReader", dependencies: ["AMCPCore"]),
        .target(name: "NotesReader", dependencies: ["AMCPCore", "CZlib"]),
        .testTarget(name: "AMCPTests", dependencies: ["AMCPCore", "RemindersBackend", "MessagesReader", "NotesReader", "CSQLite", "CZlib"], exclude: ["ApplicationTests.swift"]),
    ]
)
