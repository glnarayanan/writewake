#if DEBUG
import AppKit
import SwiftUI
import WritewakeCore

/// Drives the real panel and windows, and saves what macOS draws for them. Debug builds only.
@MainActor
enum Snapshots {
    static func runIfAsked(_ app: AppDelegate) {
        guard let folder = ProcessInfo.processInfo.environment["WRITEWAKE_SNAPSHOTS"] else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            let output = URL(fileURLWithPath: folder, isDirectory: true)
            while case .loading = app.store.phase { try? await Task.sleep(for: .milliseconds(50)) }
            await interact(app, output)
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: appearance)
                app.popover.appearance = NSApp.appearance
                // Closing a window hands focus back, which would dismiss a panel opened too soon.
                await settle()
                app.openPanel()
                await settle()
                save(app.popover.contentViewController?.view.window, output, "panel-\(name)")
                if name == "light" { save(app.item.button?.window, output, "menubar") }
                app.popover.performClose(nil)
                var places: [(String, Navigator.Place)] = [("days", .days)]
                if let page = app.store.page {
                    for (index, event) in page.events.prefix(2).enumerated() { places.append(("event\(index)", .period(.event(event.id)))) }
                    if let event = page.events.max(by: { $0.writtenBytes < $1.writtenBytes }) { places.append(("largest", .period(.event(event.id)))) }
                    if let app = page.apps.first { places.append(("app", .app(app.name))) }
                    places.append(("today", .period(.day(Calendar.current.startOfDay(for: Date())))))
                    places.append(("missing", .period(.range(Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 60)))))
                }
                for (title, place) in places {
                    app.navigator.show(place)
                    await settle()
                    save(app.window, output, "\(title)-\(name)")
                    if let scroll = scrollers(app.window?.contentView).max(by: { $0.frame.width < $1.frame.width }), let page = scroll.documentView,
                       page.frame.height > scroll.contentView.bounds.height + 40 {
                        scroll.contentView.scroll(to: NSPoint(x: 0, y: page.isFlipped ? page.frame.height - scroll.contentView.bounds.height : 0))
                        scroll.reflectScrolledClipView(scroll.contentView)
                        await settle()
                        save(app.window, output, "\(title)-\(name)-end")
                    }
                }
                app.navigator.show(app.store.page?.events.first.map { .period(.event($0.id)) } ?? .days)
                app.window?.setContentSize(NSSize(width: 780, height: 520))
                await settle()
                save(app.window, output, "narrow-\(name)")
                app.window?.setContentSize(NSSize(width: 980, height: 700))
                app.window?.close()
                app.showSettings()
                await settle()
                save(app.settings, output, "settings-\(name)")
                app.settings?.close()
            }
            NSApp.terminate(nil)
        }
    }

    /// Sends real mouse events at points measured from the top left, such as "panel click 170 590; window hover 600 300".
    private static func interact(_ app: AppDelegate, _ output: URL) async {
        guard let script = ProcessInfo.processInfo.environment["WRITEWAKE_SCRIPT"] else { return }
        app.openPanel()
        await settle()
        for (index, step) in script.split(separator: ";").enumerated() {
            let words = step.split(separator: " ").map(String.init)
            guard words.count == 4, let x = Double(words[2]), let y = Double(words[3]) else { continue }
            if words[0] == "panel", !app.popover.isShown { app.openPanel(); await settle() }
            guard let window = words[0] == "panel" ? app.popover.contentViewController?.view.window : words[0] == "settings" ? app.settings : app.window else {
                print("step \(index): no \(words[0])")
                continue
            }
            let point = NSPoint(x: x, y: window.frame.height - y)
            func event(_ type: NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            if words[1] == "hover" {
                window.acceptsMouseMovedEvents = true
                event(.mouseMoved).map(window.sendEvent)
            } else {
                // Lists run their own tracking loop, so the release must already be queued.
                event(.leftMouseUp).map { NSApp.postEvent($0, atStart: false) }
                event(.leftMouseDown).map(window.sendEvent)
            }
            await settle()
            print("step \(index) \(step): panel \(app.popover.isShown), window \(app.window?.isVisible == true), settings \(app.settings?.isVisible == true), place \(String(describing: app.navigator.place))")
            save(app.settings ?? app.window ?? app.popover.contentViewController?.view.window, output, "step\(index)")
            if let child = app.window?.childWindows?.first { save(child, output, "step\(index)-popover") }
        }
        app.window?.close()
        app.settings?.close()
    }

    private static func scrollers(_ view: NSView?) -> [NSScrollView] {
        guard let view else { return [] }
        return ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap { scrollers($0) }
    }

    private static func settle() async { try? await Task.sleep(for: .milliseconds(700)) }

    private typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?

    /// A process may capture its own windows without the Screen Recording permission.
    private static func save(_ window: NSWindow?, _ folder: URL, _ name: String) {
        guard let window, let number = UInt32(exactly: window.windowNumber), let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
              let image = unsafeBitCast(symbol, to: Capture.self)(.null, 8, number, 0)?.takeRetainedValue() else {
            print("no capture for", name)
            return
        }
        try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
    }
}
#endif
