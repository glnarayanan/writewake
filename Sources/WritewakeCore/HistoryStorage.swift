import CSQLite
import Darwin
import Foundation
import Synchronization

// On Darwin a read-only rollback lock can cause SQLITE_IOERR_LOCK instead
// of SQLITE_BUSY when another connection in this process begins a write.
// Don't open a second raw descriptor to probe SQLite's file: closing it
// can also drop unrelated POSIX locks held by this process.
final class RollbackLease {
    private static let counts = Mutex<[String: Int]>([:])
    private let path: String
    private let delta: Int

    init(_ path: String, reading: Bool) throws {
        let change = reading ? 1 : -1
        try Self.counts.withLock { counts in
            let count = counts[path] ?? 0
            guard reading ? count >= 0 : count <= 0 else {
                throw WritewakeError("History busy. Finish the local rollback snapshot or write and retry.")
            }
            counts[path] = count + change
        }
        self.path = path
        delta = change
    }

    deinit {
        Self.counts.withLock { counts in
            let remaining = (counts[path] ?? 0) - delta
            counts[path] = remaining == 0 ? nil : remaining
        }
    }
}

enum StorageMode {
    static func walHeader(_ connection: OpaquePointer) throws -> Bool {
        var file: UnsafeMutablePointer<sqlite3_file>?
        var versions = [UInt8](repeating: 0, count: 2)
        guard sqlite3_file_control(connection, "main", SQLITE_FCNTL_FILE_POINTER, &file) == SQLITE_OK,
              let file, let read = file.pointee.pMethods?.pointee.xRead,
              read(file, &versions, 2, 18) == SQLITE_OK, versions == [1,1] || versions == [2,2] else {
            throw WritewakeError("The history file is damaged or was not made by writewake. Nothing was changed. Stop the watcher, then restore a backup, or move the whole history folder aside and start the watcher again for a new history.")
        }
        return versions == [2,2]
    }

    static func enableWAL(_ connection: OpaquePointer, pageSize: Int, budget: Int) throws {
        var persist: Int32 = 1
        let threshold = min(1024, max(8, budget / 32 / pageSize))
        guard sqlite3_file_control(connection, "main", SQLITE_FCNTL_PERSIST_WAL, &persist) == SQLITE_OK,
              sqlite3_wal_autocheckpoint(connection, Int32(threshold)) == SQLITE_OK else {
            throw WritewakeError("Cannot configure persistent SQLite WAL files")
        }
    }

    // Autocheckpoint is passive. A pinned reader can stop it from recycling
    // frames, so require a successful reset before accepting further writes.
    static func checkPressure(_ connection: OpaquePointer, path: String, limit: Int) throws {
        var info = stat()
        guard lstat(path + "-wal", &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == geteuid(), info.st_nlink == 1, info.st_mode & 0o077 == 0 else {
            throw WritewakeError("Missing or unsafe history WAL. Stop and inspect the state directory.")
        }
        guard info.st_size >= limit else { return }
        guard sqlite3_wal_checkpoint_v2(connection, "main", SQLITE_CHECKPOINT_TRUNCATE, nil, nil) == SQLITE_OK else {
            throw WritewakeError("Cannot recycle the history WAL. Finish long-running queries and check storage.")
        }
    }
}
