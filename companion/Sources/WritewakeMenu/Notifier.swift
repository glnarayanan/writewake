import Foundation
import UserNotifications
import WritewakeCore

/// Opt-in notices for things worth interrupting someone about. Each is sent once.
@MainActor
enum Notifier {
    static func enable() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    struct Message: Equatable { let id: String; let title: String; let body: String }

    /// Decides what is new since the last check. Kept apart from delivery so it can be tested.
    static func pending(_ page: Page, lastEvent: String?, lastProblem: String?) -> (messages: [Message], event: String?, problem: String?) {
        var messages: [Message] = []
        var problem: String?
        if page.overview.health.level == .attention {
            problem = "health"
            messages.append(Message(id: "health", title: "Your SSD needs attention", body: page.overview.health.reasons.first ?? "Back up this Mac."))
        } else if [.stopped, .delayed].contains(page.overview.monitor.state) {
            problem = "monitor"
            messages.append(Message(id: "monitor", title: page.overview.monitor.headline, body: "New SSD activity is not being recorded."))
        }
        if problem == lastProblem { messages.removeAll() }
        // A first run only notes where history stands. Old events are not news.
        let newest = page.events.first { !$0.ongoing }
        if let newest, let lastEvent, newest.id != lastEvent, page.overview.asOf.timeIntervalSince(newest.end) < 3600 {
            let who = newest.topSources.isEmpty ? "" : " Mostly " + newest.topSources.prefix(2).joined(separator: " and ") + "."
            messages.append(Message(id: newest.id, title: "\(Readable.bytes(newest.writtenBytes)) written in \(Readable.duration(newest.awakeSeconds))",
                                    body: "This was a busy period for your SSD.\(who)"))
        }
        return (messages, newest?.id ?? lastEvent ?? "none", problem)
    }

    static func check(_ page: Page, defaults: UserDefaults = .standard) {
        guard defaults.bool(forKey: Preference.notify), Bundle.main.bundleIdentifier != nil else { return }
        let result = pending(page, lastEvent: defaults.string(forKey: Preference.lastEvent), lastProblem: defaults.string(forKey: Preference.lastProblem))
        defaults.set(result.event, forKey: Preference.lastEvent)
        defaults.set(result.problem, forKey: Preference.lastProblem)
        for message in result.messages {
            let content = UNMutableNotificationContent()
            content.title = message.title
            content.body = message.body
            content.userInfo = ["place": message.id]
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: message.id, content: content, trigger: nil))
        }
    }
}
