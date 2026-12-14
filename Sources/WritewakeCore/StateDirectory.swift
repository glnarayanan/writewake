import Darwin
import Foundation

public final class StateLock {
    private let fd: Int32
    public init(directory: URL, name: String) throws {
        let candidate = open(directory.appendingPathComponent(name).path, O_CREAT | O_RDONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard candidate >= 0 else { throw WritewakeError("Could not open \(name)") }
        var info = stat()
        guard fstat(candidate, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == getuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0 else {
            close(candidate)
            throw WritewakeError("Unsafe state lock")
        }
        guard flock(candidate, LOCK_EX | LOCK_NB) == 0 else {
            close(candidate)
            throw WritewakeError("Another operation holds \(name)")
        }
        fd = candidate
    }

    deinit { close(fd) }
}

public enum StateDirectory {
    static let staging = "writewake (moving)"

    /// Returns the default history folder under `support`, moving an older folder there once.
    public static func resolve(support: URL) throws -> URL {
        let state = support.appendingPathComponent("writewake", isDirectory: true)
        // Exact names: a case-insensitive volume also finds "Writewake" at the new path.
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: support.path)) ?? [])
        guard !names.contains("writewake"),
              let name = [staging, "Writewake", "SSD Sentinel"].first(where: names.contains) else { return state }
        let legacy = support.appendingPathComponent(name, isDirectory: true)
        var info = stat()
        guard lstat(legacy.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw WritewakeError("Cannot move history from \(legacy.path). Move it yourself or use --state.")
        }
        // Locks stop the move while an older watcher or capture still writes there.
        let locks: [StateLock]
        do { locks = try ["watch.lock", "capture.lock"].map { try StateLock(directory: legacy, name: $0) } }
        catch {
            // The running watcher's folder already answers at the new path; rename on a later run.
            if name == "Writewake", lstat(state.path, &info) == 0 { return state }
            throw WritewakeError("Stop the watcher using \(legacy.path), then retry to move its history. \(error.localizedDescription)")
        }
        defer { withExtendedLifetime(locks) {} }
        // Two steps, because a case-only rename to an existing name fails with RENAME_EXCL.
        let temp = support.appendingPathComponent(staging, isDirectory: true)
        guard name == staging || renamex_np(legacy.path, temp.path, UInt32(RENAME_EXCL)) == 0,
              renamex_np(temp.path, state.path, UInt32(RENAME_EXCL)) == 0 else {
            throw WritewakeError("Cannot move history from \(legacy.path) to \(state.path)")
        }
        FileHandle.standardError.write(Data("writewake: moved history to \(state.path)\n".utf8))
        return state
    }
}
