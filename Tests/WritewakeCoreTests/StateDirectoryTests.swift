import Foundation
import Testing
@testable import WritewakeCore

private func legacyFixture() throws -> (support: URL, legacy: URL, state: URL) {
    let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let legacy = support.appendingPathComponent("SSD Sentinel")
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try Data("history".utf8).write(to: legacy.appendingPathComponent("history.sqlite3"))
    return (support, legacy, support.appendingPathComponent("Writewake"))
}

@Test func defaultStateLeavesLegacyFolderWhileLocked() throws {
    let fixture = try legacyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.support) }
    let held = try StateLock(directory: fixture.legacy, name: "watch.lock")
    #expect(throws: WritewakeError.self) { try StateDirectory.resolve(support: fixture.support) }
    withExtendedLifetime(held) {}
    #expect(!FileManager.default.fileExists(atPath: fixture.state.path))
}

// Separate fixtures avoid re-taking a just-released lock, the step that failed once in a loaded parallel run.
@Test func defaultStateMovesLegacyFolderOnce() throws {
    let fixture = try legacyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.support) }
    #expect(try StateDirectory.resolve(support: fixture.support).path == fixture.state.path)
    #expect(!FileManager.default.fileExists(atPath: fixture.legacy.path))
    #expect(try Data(contentsOf: fixture.state.appendingPathComponent("history.sqlite3")) == Data("history".utf8))

    // A later legacy folder never replaces existing history.
    try FileManager.default.createDirectory(at: fixture.legacy, withIntermediateDirectories: false)
    #expect(try StateDirectory.resolve(support: fixture.support).path == fixture.state.path)
    #expect(FileManager.default.fileExists(atPath: fixture.legacy.path))
}
