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
    /// Returns the default history folder under `support`, moving the pre-rename folder there once.
    public static func resolve(support: URL) throws -> URL {
        let state = support.appendingPathComponent("Writewake", isDirectory: true)
        let legacy = support.appendingPathComponent("SSD Sentinel", isDirectory: true)
        var info = stat()
        guard lstat(state.path, &info) != 0, errno == ENOENT, lstat(legacy.path, &info) == 0 else { return state }
        guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw WritewakeError("Cannot move history from \(legacy.path). Move it yourself or use --state.")
        }
        // Locks stop the move while an older watcher or capture still writes there.
        let locks: [StateLock]
        do { locks = try ["watch.lock", "capture.lock"].map { try StateLock(directory: legacy, name: $0) } }
        catch { throw WritewakeError("Stop the watcher using \(legacy.path), then retry to move its history. \(error.localizedDescription)") }
        defer { withExtendedLifetime(locks) {} }
        guard renamex_np(legacy.path, state.path, UInt32(RENAME_EXCL)) == 0 else {
            throw WritewakeError("Cannot move history from \(legacy.path) to \(state.path)")
        }
        FileHandle.standardError.write(Data("writewake: moved history to \(state.path)\n".utf8))
        return state
    }
}
