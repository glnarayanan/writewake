import Foundation
import Testing
@testable import WritewakeCore

@Test func defaultStateMovesLegacyFolderOnceAndOnlyWhenUnlocked() throws {
    let support = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: support) }
    let legacy = support.appendingPathComponent("SSD Sentinel")
    let state = support.appendingPathComponent("Writewake")
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try Data("history".utf8).write(to: legacy.appendingPathComponent("history.sqlite3"))

    do {
        let held = try StateLock(directory: legacy, name: "watch.lock")
        #expect(throws: WritewakeError.self) { try StateDirectory.resolve(support: support) }
        withExtendedLifetime(held) {}
    }
    #expect(!FileManager.default.fileExists(atPath: state.path))

    #expect(try StateDirectory.resolve(support: support).path == state.path)
    #expect(!FileManager.default.fileExists(atPath: legacy.path))
    #expect(try Data(contentsOf: state.appendingPathComponent("history.sqlite3")) == Data("history".utf8))

    // A later legacy folder never replaces existing history.
    try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: false)
    #expect(try StateDirectory.resolve(support: support).path == state.path)
    #expect(FileManager.default.fileExists(atPath: legacy.path))
}
