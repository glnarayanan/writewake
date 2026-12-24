import CryptoKit
import Darwin
import Foundation
import IOKit
import IOKit.ps

public struct BlockCounters: Codable, Equatable {
    public let bytesRead: UInt64?
    public let bytesWritten: UInt64?
    public let readOperations: UInt64?
    public let writeOperations: UInt64?
}

public struct Device: Codable {
    public private(set) var id: String?
    public let bsdName: String
    public let model: String?
    public let capacity: UInt64?
    public let firmware: String?
    public let transport: String?
    public let internalDrive: Bool?
    public let solidState: Bool?
    public let smartCapable: Bool?
    public let registryGeneration: UInt64?
    public let block: BlockCounters?
    public var relatedMedia: [String]

    public var monitored: Bool { internalDrive == true && solidState == true && id != nil }

    public func withoutHistoryID() -> Device {
        var copy = self
        copy.id = nil
        return copy
    }
}

public enum NativeCollectors {
    public static func devices(salt: String) throws -> [Device] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMedia"), &iterator)
                == KERN_SUCCESS else { throw WritewakeError("I/O Registry media enumeration failed") }
        defer { IOObjectRelease(iterator) }
        var devices: [Device] = []
        while case let media = IOIteratorNext(iterator), media != 0 {
            defer { IOObjectRelease(media) }
            guard property(media, "Whole") as? Bool == true,
                  let name = property(media, "BSD Name") as? String,
                  name.wholeMatch(of: /disk[0-9]+/) != nil else { continue }
            var driver: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(media, kIOServicePlane, &driver) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(driver) }
            guard IOObjectConformsTo(driver, "IOBlockStorageDriver") != 0 else { continue }
            var provider: io_registry_entry_t = 0
            guard IORegistryEntryGetParentEntry(driver, kIOServicePlane, &provider) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(provider) }
            let protocolInfo = property(provider, "Protocol Characteristics") as? [String: Any] ?? [:]
            let deviceInfo = property(provider, "Device Characteristics") as? [String: Any] ?? [:]
            guard let location = protocolInfo["Physical Interconnect Location"] as? String,
                  ["Internal", "External"].contains(location),
                  let transport = protocolInfo["Physical Interconnect"] as? String,
                  !["Virtual", "Disk Image", "File"].contains(transport) else { continue }
            let model = deviceInfo["Product Name"] as? String
            let serial = (deviceInfo["Serial Number"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            // Keep the physical identifier independent of the BSD selector and driver lifetime.
            let id = serial.flatMap { serial -> String? in
                guard !serial.isEmpty, serial.contains(where: { $0 != "0" }) else { return nil }
                return HMAC<SHA256>.authenticationCode(
                    for: Data([model ?? "", serial].joined(separator: "\u{0}").utf8),
                    using: SymmetricKey(data: Data(salt.utf8))
                ).map { String(format: "%02x", $0) }.joined()
            }
            let stats = property(driver, "Statistics") as? [String: Any]
            var generation: UInt64 = 0
            let generationResult = IORegistryEntryGetRegistryEntryID(driver, &generation)
            devices.append(Device(
                id: id, bsdName: name, model: model, capacity: property(media, "Size") as? UInt64,
                firmware: deviceInfo["Product Revision Level"] as? String, transport: transport,
                internalDrive: location == "Internal",
                solidState: (deviceInfo["Medium Type"] as? String).map { $0 == "Solid State" },
                smartCapable: (property(provider, "NVMe SMART Capable") ?? property(provider, "SMART Capable")) as? Bool,
                registryGeneration: generationResult == KERN_SUCCESS ? generation : nil,
                block: stats.map { values in
                    BlockCounters(bytesRead: values["Bytes (Read)"] as? UInt64,
                                  bytesWritten: values["Bytes (Write)"] as? UInt64,
                                  readOperations: values["Operations (Read)"] as? UInt64,
                                  writeOperations: values["Operations (Write)"] as? UInt64)
                },
                relatedMedia: descendants(of: media).filter { $0 != name }.sorted()
            ))
        }
        return devices.sorted { $0.bsdName < $1.bsdName }
    }

    private static func descendants(of media: io_registry_entry_t) -> [String] {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(media, kIOServicePlane,
                    IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var names: Set<String> = []
        // Treat this as a topology hint. Cross-store APFS mappings need a separate source.
        for _ in 0..<4096 {
            let entry = IOIteratorNext(iterator)
            if entry == 0 { break }
            if let name = property(entry, "BSD Name") as? String { names.insert(name) }
            IOObjectRelease(entry)
        }
        return Array(names)
    }

    private static func property(_ entry: io_registry_entry_t, _ name: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, name as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    public static func bootIdentity() -> String? {
        var value = [CChar](repeating: 0, count: 128)
        var size = value.count
        let result = value.withUnsafeMutableBytes {
            sysctlbyname("kern.bootsessionuuid", $0.baseAddress, &size, nil, 0)
        }
        return result == 0 ? UUID(uuidString: String(decoding: value.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))?.uuidString : nil
    }

    public static func system() -> SystemMetrics {
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let expected = count
        let host = mach_host_self()
        let status = withUnsafeMutablePointer(to: &vm) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        mach_port_deallocate(mach_task_self_, host)
        var values: [String: UInt64] = [:]
        if status == KERN_SUCCESS, count >= expected {
            values = ["pageins": vm.pageins, "pageouts": vm.pageouts, "swapins": vm.swapins,
                      "swapouts": vm.swapouts, "compressions": vm.compressions, "decompressions": vm.decompressions,
                      "compressorPages": UInt64(vm.compressor_page_count)]
        }
        var swap = xsw_usage()
        var memory: UInt64 = 0
        let swapAvailable = sysctlRead("vm.swapusage", &swap)
        let memoryAvailable = sysctlRead("hw.memsize", &memory)
        let power = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let source = power.flatMap { IOPSGetProvidingPowerSourceType($0)?.takeUnretainedValue() as String? }
        var battery: Int?
        if let power, let sources = IOPSCopyPowerSourcesList(power)?.takeRetainedValue() as? [CFTypeRef] {
            for item in sources {
                guard let description = IOPSGetPowerSourceDescription(power, item)?.takeUnretainedValue() as? [String: Any],
                      description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                      let current = description[kIOPSCurrentCapacityKey] as? Int,
                      let maximum = description[kIOPSMaxCapacityKey] as? Int, maximum > 0 else { continue }
                battery = Int(100 * Double(current) / Double(maximum))
                break
            }
        }
        #if arch(arm64)
        let architecture = "arm64"
        #else
        let architecture = "x86_64"
        #endif
        return SystemMetrics(pageSize: UInt64(getpagesize()), memoryBytes: memoryAvailable ? memory : nil,
                             swapTotal: swapAvailable ? swap.xsu_total : nil, swapUsed: swapAvailable ? swap.xsu_used : nil,
                             swapFree: swapAvailable ? swap.xsu_avail : nil, vm: values, powerSource: source,
                             batteryPercent: battery, os: ProcessInfo.processInfo.operatingSystemVersionString,
                             architecture: architecture)
    }

    private static func sysctlRead<T>(_ name: String, _ value: inout T) -> Bool {
        var size = MemoryLayout<T>.size
        return withUnsafeMutableBytes(of: &value) {
            sysctlbyname(name, $0.baseAddress, &size, nil, 0) == 0 && size == $0.count
        }
    }
}

public protocol SMARTProvider {
    func read(_ device: Device) throws -> SMART
}

public struct SmartctlProvider: SMARTProvider {
    public static func discover() -> URL? {
        // PATH and per-user package managers are only trusted in the user's own context.
        guard geteuid() != 0, getuid() == geteuid() else { return nil }
        let environment = ProcessInfo.processInfo.environment
        for entry in (environment["PATH"] ?? "").split(separator: ":") where entry.hasPrefix("/") {
            let candidate = URL(fileURLWithPath: String(entry)).appendingPathComponent("smartctl")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    private let executable: URL
    public init(executable: URL) { self.executable = executable }

    public func read(_ device: Device) throws -> SMART {
        guard geteuid() != 0, getuid() == geteuid() else {
            throw WritewakeError("The unprivileged SMART provider cannot run as root")
        }
        guard device.bsdName.wholeMatch(of: /disk[0-9]+/) != nil, device.internalDrive == true else {
            throw WritewakeError("SMART reads require a discovered internal physical device")
        }
        let subprocess = Process()
        let output = Pipe()
        subprocess.executableURL = executable
        subprocess.arguments = ["-a", "--json=v", "/dev/" + device.bsdName]
        subprocess.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        subprocess.standardInput = FileHandle.nullDevice
        subprocess.standardError = FileHandle.nullDevice
        subprocess.standardOutput = output
        let reader = output.fileHandleForReading
        defer { try? reader.close() }
        let fd = reader.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw WritewakeError("Could not configure SMART output pipe") }
        try subprocess.run()
        defer {
            if subprocess.isRunning { kill(subprocess.processIdentifier, SIGKILL) }
            subprocess.waitUntilExit()
        }
        // Count awake time only. The Mac often sleeps again seconds after a background wake,
        // and a wall-clock deadline would report that nap as a timeout.
        let deadline = SuspendingClock.now.advanced(by: .seconds(10))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        while SuspendingClock.now < deadline {
            let size = Darwin.read(fd, &buffer, buffer.count)
            if size > 0 {
                data.append(contentsOf: buffer.prefix(size))
                guard data.count <= 1_048_576 else { throw WritewakeError("SMART JSON exceeded 1 MiB") }
            } else if size == 0 && !subprocess.isRunning {
                guard subprocess.terminationReason == .exit else { throw WritewakeError("SMART command interrupted") }
                return try SMART.parse(data, exitStatus: Int(subprocess.terminationStatus))
            } else if size < 0 && errno != EAGAIN && errno != EINTR {
                throw WritewakeError("SMART output read failed")
            } else {
                var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if size == 0 { usleep(1000) } else { _ = poll(&descriptor, 1, 25) }
            }
        }
        throw WritewakeError("SMART command timed out")
    }
}
