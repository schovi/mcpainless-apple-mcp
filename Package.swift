// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "amcp",
    platforms: [.macOS(.v14)],
    products: ["amcp", "amcpd", "amcp-reader-helper", "amcp-reminders-helper", "amcp-calendar-helper", "amcp-contacts-helper"].map { .executable(name: $0, targets: [$0]) },
    dependencies: [.package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1")],
    targets: [
        .systemLibrary(name: "CSQLite", pkgConfig: "sqlite3"),
        .systemLibrary(name: "CZlib", pkgConfig: "zlib"),
        .target(name: "AMCPCore", dependencies: ["CSQLite"]),
        .target(name: "AMCPIPC", dependencies: ["AMCPCore"]),
        .target(name: "RemindersBackend", dependencies: ["AMCPCore"]),
        .target(name: "CalendarBackend", dependencies: ["AMCPCore"]),
        .target(name: "MessagesReader", dependencies: ["AMCPCore"]),
        .target(name: "ContactsBackend", dependencies: ["AMCPCore"]),
        .target(name: "NotesReader", dependencies: ["AMCPCore", "CZlib"]),
        .target(name: "AMCPOnboarding", dependencies: ["AMCPCore", "AMCPIPC", "AMCPServer", "RemindersBackend"]),
        .target(name: "AMCPServer", dependencies: ["AMCPCore", "RemindersBackend", "CalendarBackend", "MessagesReader", "NotesReader", "ContactsBackend", .product(name: "MCP", package: "swift-sdk")]),
        .executableTarget(name: "amcp", dependencies: ["AMCPServer", "AMCPIPC", "AMCPOnboarding"]),
        .executableTarget(name: "amcpd", dependencies: ["AMCPServer", "AMCPIPC", "AMCPOnboarding"]),
        .executableTarget(name: "amcp-reader-helper", dependencies: ["AMCPCore", "NotesReader", "MessagesReader"]),
        .executableTarget(name: "amcp-reminders-helper", dependencies: ["AMCPCore", "RemindersBackend"]),
        .executableTarget(name: "amcp-calendar-helper", dependencies: ["AMCPCore", "CalendarBackend"]),
        .executableTarget(name: "amcp-contacts-helper", dependencies: ["AMCPCore", "ContactsBackend"]),
        .testTarget(name: "AMCPTests", dependencies: ["AMCPServer", "AMCPIPC", "AMCPOnboarding", "CSQLite", "CZlib"]),
    ]
)
