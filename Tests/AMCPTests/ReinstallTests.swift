import Foundation
import Testing
import AMCPCore

@Test func reinstallRunsBuildInstallStartInOrder() throws {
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
    let build = try #require(text.range(of: "swift build -c release"))
    let install = try #require(text.range(of: "reinstall.py install --applications-dir \"/Applications\""))
    let start = try #require(text.range(of: "amcp\" install-agent"))
    // The install itself stops the old app after signing, so a failed build or signature never leaves it down.
    #expect(build.lowerBound < install.lowerBound && install.lowerBound < start.lowerBound && !text.contains("reinstall.py stop"))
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

@Test func installerPicksTheMostDurableCertificate() throws {
    let scripts = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("scripts")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["python3", "-B", "-c", """
        import sys; sys.path.insert(0, sys.argv[1])
        from reinstall import find_identity
        development = '  1) ' + 'A' * 40 + ' "Apple Development: Fixture (X)"\\n'
        distribution = '  2) ' + 'B' * 40 + ' "Developer ID Application: Fixture (Y)"\\n'
        assert find_identity(development + distribution) == ('Developer ID Application', 'B' * 40)
        assert find_identity(development) == ('Apple Development', 'A' * 40)
        assert find_identity('     0 valid identities found\\n') == ('ad hoc', '-')
        """, scripts.path]
    try process.run()
    process.waitForExit()
    #expect(process.terminationStatus == 0)
}
