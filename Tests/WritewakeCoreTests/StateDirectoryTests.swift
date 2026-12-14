import Foundation
import Testing
@testable import WritewakeCore

private func legacyFixture(_ name: String = "SSD Sentinel") throws -> (support: URL, legacy: URL, state: URL) {
    let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let legacy = support.appendingPathComponent(name)
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try Data("history".utf8).write(to: legacy.appendingPathComponent("history.sqlite3"))
    return (support, legacy, support.appendingPathComponent("writewake"))
}

private func names(_ support: URL) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: support.path).sorted()
}

@Test func defaultStateLeavesLegacyFolderWhileLocked() throws {
    let fixture = try legacyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.support) }
    let held = try StateLock(directory: fixture.legacy, name: "watch.lock")
    #expect(throws: WritewakeError.self) { try StateDirectory.resolve(support: fixture.support) }
    withExtendedLifetime(held) {}
    #expect(try names(fixture.support) == ["SSD Sentinel"])
}

// Separate fixtures avoid re-taking a just-released lock, the step that failed once in a loaded parallel run.
@Test func defaultStateMovesLegacyFolderOnce() throws {
    let fixture = try legacyFixture()
    defer { try? FileManager.default.removeItem(at: fixture.support) }
    #expect(try StateDirectory.resolve(support: fixture.support).path == fixture.state.path)
    #expect(try names(fixture.support) == ["writewake"])
    #expect(try Data(contentsOf: fixture.state.appendingPathComponent("history.sqlite3")) == Data("history".utf8))

    // A later legacy folder never replaces existing history.
    try FileManager.default.createDirectory(at: fixture.legacy, withIntermediateDirectories: false)
    #expect(try StateDirectory.resolve(support: fixture.support).path == fixture.state.path)
    #expect(try names(fixture.support) == ["SSD Sentinel", "writewake"])
}

@Test func defaultStateRenamesCapitalizedFolder() throws {
    for name in ["Writewake", StateDirectory.staging] {
        let fixture = try legacyFixture(name)
        defer { try? FileManager.default.removeItem(at: fixture.support) }
        #expect(try StateDirectory.resolve(support: fixture.support).path == fixture.state.path)
        #expect(try names(fixture.support) == ["writewake"])
        #expect(try Data(contentsOf: fixture.state.appendingPathComponent("history.sqlite3")) == Data("history".utf8))
    }
}

@Test func defaultStateKeepsLockedCapitalizedFolder() throws {
    let fixture = try legacyFixture("Writewake")
    defer { try? FileManager.default.removeItem(at: fixture.support) }
    let held = try StateLock(directory: fixture.legacy, name: "watch.lock")
    // A case-insensitive volume reaches the running watcher's folder at the new path. A case-sensitive one cannot.
    if FileManager.default.fileExists(atPath: fixture.state.path) {
        #expect(try StateDirectory.resolve(support: fixture.support).path == fixture.state.path)
    } else {
        #expect(throws: WritewakeError.self) { try StateDirectory.resolve(support: fixture.support) }
    }
    withExtendedLifetime(held) {}
    #expect(try names(fixture.support) == ["Writewake"])
}
