import Foundation
import WritewakeCore

/// Starts and stops the Homebrew watcher when the person asks. The companion adds no service of its own.
struct ServiceControl: Sendable {
    enum Action: String, Sendable { case start, stop, restart }

    let brew: String?

    /// Homebrew only counts when it installed writewake. Other installs run the watcher themselves.
    static func detect(prefixes: [String] = ["/opt/homebrew", "/usr/local"]) -> ServiceControl {
        let found = prefixes.first {
            FileManager.default.isExecutableFile(atPath: $0 + "/bin/brew")
                && FileManager.default.isExecutableFile(atPath: $0 + "/opt/writewake/bin/writewake")
        }
        return ServiceControl(brew: found.map { $0 + "/bin/brew" })
    }

    func command(_ action: Action) -> String { "brew services \(action.rawValue) writewake" }

    /// Returns a message only when something went wrong.
    func run(_ action: Action) async -> String? {
        guard !WritewakeMenu.showsCopy else { return "This is a copied history, so the installed watcher was left alone." }
        guard let brew else { return "Homebrew did not install writewake on this Mac. Run writewake watch in a terminal instead." }
        return await Task.detached {
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: brew)
            process.arguments = ["services", action.rawValue, "writewake"]
            process.standardOutput = output
            process.standardError = output
            do { try process.run() } catch { return error.localizedDescription }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus != 0 else { return nil }
            let text = String(decoding: data.suffix(400), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? "Homebrew could not \(action.rawValue) writewake." : text
        }.value
    }
}
