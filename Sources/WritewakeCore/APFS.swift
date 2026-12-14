import Darwin
import Foundation

public enum APFS {
    public static func mapping(_ data: Data) throws -> [String: Set<String>] {
        let value = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let root = value as? [String: Any], let containers = root["Containers"] as? [[String: Any]] else {
            throw WritewakeError("APFS container inventory unavailable or unsupported")
        }
        var result: [String: Set<String>] = [:]
        for container in containers {
            let stores = (container["PhysicalStores"] as? [[String: Any]] ?? [])
                .compactMap { ($0["DeviceIdentifier"] as? String).flatMap(wholeDisk) }
            let volumes = (container["Volumes"] as? [[String: Any]] ?? [])
                .compactMap { $0["DeviceIdentifier"] as? String }
            let reference = container["ContainerReference"] as? String
            let selectors = (volumes + [reference].compactMap { $0 }).filter { wholeDisk($0) != nil }
            for disk in stores { result[disk, default: []].formUnion(selectors) }
        }
        return result
    }

    static func wholeDisk(_ selector: String) -> String? {
        selector.wholeMatch(of: /(disk[0-9]+)(?:s[0-9]+)*/).map { String($0.1) }
    }

    public static func inventory() throws -> [String: Set<String>] {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["apfs", "list", "-plist"]
        process.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        let input = output.fileHandleForReading
        defer { try? input.close() }
        let fd = input.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw WritewakeError("Could not read APFS inventory") }
        try process.run()
        defer {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 8192)
        while ContinuousClock.now < deadline {
            let size = Darwin.read(fd, &chunk, chunk.count)
            if size > 0 {
                data.append(contentsOf: chunk.prefix(size))
                guard data.count <= 2_097_152 else { throw WritewakeError("APFS inventory exceeded 2 MiB") }
            } else if size == 0 && !process.isRunning {
                guard process.terminationReason == .exit, process.terminationStatus == 0 else {
                    throw WritewakeError("DiskManagement APFS inventory unavailable")
                }
                return try mapping(data)
            } else if size < 0 && errno != EINTR && errno != EAGAIN {
                throw WritewakeError("APFS inventory read failed")
            } else {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if size == 0 { usleep(1000) } else { _ = poll(&descriptor, 1, 25) }
            }
        }
        throw WritewakeError("APFS inventory timed out")
    }

    public static func attaching(_ relationships: [String: Set<String>], to devices: [Device]) -> [Device] {
        devices.map { device in
            var result = device
            result.relatedMedia = Set(device.relatedMedia).union(relationships[device.bsdName] ?? []).sorted()
            return result
        }
    }
}
