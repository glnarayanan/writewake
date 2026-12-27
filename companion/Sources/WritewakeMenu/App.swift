import AppKit
import SwiftUI
import UserNotifications
import WritewakeCore

@main
@MainActor
enum WritewakeMenu {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }

    /// A copy named in the environment, for trying the app without the live history.
    nonisolated static let copy = ProcessInfo.processInfo.environment["WRITEWAKE_STATE"].flatMap { $0.isEmpty ? nil : $0 }
    nonisolated static var showsCopy: Bool { copy != nil }

    static var directory: URL {
        if let copy { return URL(fileURLWithPath: copy, isDirectory: true) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/writewake", isDirectory: true)
    }
}

private final class ArrowWater: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(Style.abyss).setFill()
        bounds.fill()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate, NSWindowDelegate, UNUserNotificationCenterDelegate {
    let store = Store(directory: WritewakeMenu.directory)
    let navigator = Navigator()
    private(set) var item: NSStatusItem!
    let popover = NSPopover()
    private(set) var window: NSWindow?
    private(set) var settings: NSWindow?
    private var timer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
        item.button?.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        NSApp.mainMenu = menu()

        popover.behavior = .transient
        popover.delegate = self
        let host = NSHostingController(rootView: GlanceView(store: store, navigator: navigator))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host

        navigator.openWindow = { [weak self] in self?.showWindow() }
        navigator.openSettings = { [weak self] in self?.showSettings() }
        store.onChange = { [weak self] page in
            self?.updateItem()
            if let page { Notifier.check(page) }
        }
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateItem() }
        }
        if Bundle.main.bundleIdentifier != nil { UNUserNotificationCenter.current().delegate = self }

        updateItem()
        store.refresh()
        // The first time, show that the app is here. A crowded menu bar can hide the icon.
        if !WritewakeMenu.showsCopy, !UserDefaults.standard.bool(forKey: Preference.opened) {
            UserDefaults.standard.set(true, forKey: Preference.opened)
            showWindow()
        }
        // The watcher saves every 15 minutes. A wide tolerance lets macOS fold this into other wakeups.
        let timer = Timer(timeInterval: 300, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.store.refresh() } }
        timer.tolerance = 90
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        #if DEBUG
        Snapshots.runIfAsked(self)
        #endif
    }

    /// Opening the app again from Applications or Spotlight is the way in when the icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // hasVisibleWindows is no help here: macOS counts the menu bar icon as one.
        showWindow()
        return true
    }

    func updateItem() {
        guard let button = item?.button else { return }
        let overview = store.page?.overview
        let attention = overview.map { $0.health.level == .attention || !$0.monitor.isHealthy } ?? false
        button.image = StatusIcon.image(attention: attention, dimmed: overview?.monitor.state == .stopped)
        let choice = UserDefaults.standard.string(forKey: Preference.menuValue).flatMap(MenuValue.init) ?? .today
        let bytes = choice == .today ? overview?.todayBytes : choice == .day ? overview?.last24HoursBytes : nil
        button.title = bytes.map { " " + Self.compact($0) } ?? ""
        button.toolTip = overview.map { "\($0.verdict). \($0.monitor.headline)." }
        button.setAccessibilityLabel(Self.statusLabel(overview))
    }

    static func statusLabel(_ overview: Overview?) -> String {
        guard let overview else { return "writewake" }
        let today = overview.todayBytes.map { Readable.bytes($0) + " written today" } ?? "No data today"
        return "writewake, \(today), \(overview.verdict)"
    }

    /// Fewer digits than elsewhere, so the menu bar does not shift with every update.
    static func compact(_ bytes: UInt64) -> String {
        bytes >= 9_950_000_000 ? "\(Int((Double(bytes) / 1e9).rounded())) GB"
            : bytes >= 1_000_000_000 ? String(format: "%.1f GB", Double(bytes) / 1e9) : "\(bytes / 1_000_000) MB"
    }

    @objc func toggle() { popover.isShown ? popover.performClose(nil) : openPanel() }

    func openPanel() {
        guard let button = item.button else { return }
        store.refresh()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        if let content = popover.contentViewController?.view { colourArrow(behind: content) }
        popover.contentViewController?.view.window?.makeKey()
        NSApp.activate()
    }

    /// The arrow belongs to the popover's own frame, so the water continues behind it.
    private func colourArrow(behind content: NSView) {
        guard let frame = content.superview, !frame.subviews.contains(where: { $0 is ArrowWater }) else { return }
        let water = ArrowWater(frame: frame.bounds)
        water.autoresizingMask = [.width, .height]
        frame.addSubview(water, positioned: .below, relativeTo: content)
    }

    func showWindow() {
        popover.performClose(nil)
        if window == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 980, height: 700),
                                  styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "writewake"
            window.titlebarAppearsTransparent = true
            window.backgroundColor = NSColor(Style.ground)
            window.contentViewController = NSHostingController(rootView: ExploreView(store: store, navigator: navigator))
            window.setContentSize(NSSize(width: 980, height: 700))
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            window.setFrameAutosaveName("explore")
            self.window = window
        }
        front(window)
    }

    func showSettings() {
        popover.performClose(nil)
        if settings == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView(store: store)))
            window.title = "writewake settings"
            window.titlebarAppearsTransparent = true
            window.backgroundColor = NSColor(Style.ground)
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            settings = window
        }
        front(settings)
    }

    /// Windows need a Dock presence to be reachable with Command-Tab. The panel does not.
    private func front(_ window: NSWindow?) {
        NSApp.setActivationPolicy(.regular)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func windowWillClose(_ notification: Notification) {
        let closing = notification.object as? NSWindow
        if ![window, settings].contains(where: { $0 !== closing && $0?.isVisible == true }) { NSApp.setActivationPolicy(.accessory) }
        // Release the window's views, so a closed window costs nothing.
        if closing === window { window?.contentViewController = nil; window = nil }
        if closing === settings { settings = nil }
    }

    private func menu() -> NSMenu {
        let main = NSMenu()
        let app = NSMenuItem(), edit = NSMenuItem(), window = NSMenuItem()
        app.submenu = NSMenu()
        app.submenu?.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",").target = self
        app.submenu?.addItem(.separator())
        app.submenu?.addItem(withTitle: "Hide writewake", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.submenu?.addItem(withTitle: "Quit writewake", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        edit.submenu = NSMenu(title: "Edit")
        edit.submenu?.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.submenu?.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        window.submenu = NSMenu(title: "Window")
        window.submenu?.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.submenu?.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        [app, edit, window].forEach(main.addItem)
        return main
    }

    @objc private func openSettings() { showSettings() }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let place = response.notification.request.content.userInfo["place"] as? String
        await MainActor.run {
            navigator.show(place.flatMap { ["health", "monitor"].contains($0) ? nil : .period(.event($0)) } ?? .days)
        }
    }
}
