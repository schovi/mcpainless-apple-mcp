import Foundation
import Testing
import AMCPCore

@Test func reinstallRunsBuildStopInstallStartInOrder() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/make")
    process.arguments = ["-n", "-j4", "reinstall"]
    process.currentDirectoryURL = root
    let output = Pipe()
    process.standardOutput = output
    try process.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitForExit()
    #expect(process.terminationStatus == 0)
    let stop = try #require(text.range(of: "reinstall.py stop"))
    let build = try #require(text.range(of: "swift build -c release"))
    let install = try #require(text.range(of: "reinstall.py install --applications-dir \"/Applications\""))
    let start = try #require(text.range(of: "amcp\" install-agent"))
    // Stop comes after the build, so the old app is down only for the swap, and the service is running again at the end.
    #expect(build.lowerBound < stop.lowerBound && stop.lowerBound < install.lowerBound && install.lowerBound < start.lowerBound)
}

@Test func installerRefusesUnrelatedApplication() throws {
    let directory = try temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let application = directory.appendingPathComponent("AMCP.app/Contents")
    try FileManager.default.createDirectory(at: application, withIntermediateDirectories: true)
    let data = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "unrelated.application"], format: .xml, options: 0)
    let info = application.appendingPathComponent("Info.plist")
    try data.write(to: info)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", root.appendingPathComponent("scripts/reinstall.py").path, "install", "--applications-dir", directory.path]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitForExit()
    #expect(process.terminationStatus != 0)
    #expect(text.contains("Refusing to replace an unrelated application"))
    #expect(try Data(contentsOf: info) == data)
}
