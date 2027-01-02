import Foundation
import UserNotifications

/// Says what the menu bar icon shows, for whoever is not looking at it: a phone that is online
/// through this Mac, a phone that lost its connection while it is still plugged in, and its
/// return. A link that drops for a moment while the tunnel starts over goes unsaid, and nothing is
/// said when a phone is unplugged: that is the user's own doing.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// How long a phone that shared goes without sharing, still plugged in, before the user is told.
    var lostAfter: TimeInterval = 10
    /// Debug builds print what they would say instead of saying it (mac/tools/e2e-menu.sh).
    var debugOutput: ((String) -> Void)?

    /// macOS keeps Cordon's notifications off: the user said no, or the question went away
    /// unanswered. The menu then offers to turn them on in System Settings.
    private(set) var off = false

    /// Phones that shared since they were plugged in.
    private var shared: Set<String> = []
    /// Phones whose loss was announced, and whose return will be.
    private var announcedLost: Set<String> = []
    private var sharing: Set<String> = []
    private var timers: [String: Timer] = [:]
    private var names: [String: String] = [:]
    private var center: UNUserNotificationCenter? { debugOutput == nil ? .current() : nil }

    func start() {
        center?.delegate = self
        refreshPermission()
    }

    /// Reads again whether macOS lets Cordon show notifications.
    func refreshPermission() {
        center?.getNotificationSettings { settings in
            let status = settings.authorizationStatus
            Task { @MainActor in self.off = status == .denied }
        }
    }

    /// Called after every change of the phones.
    func update(_ phones: [AppModel.Phone]) {
        let present = Set(phones.map(\.key))
        for phone in phones {
            names[phone.key] = phone.name
            if phone.state == .sharing {
                guard !sharing.contains(phone.key) else { continue }
                sharing.insert(phone.key)
                timers.removeValue(forKey: phone.key)?.invalidate()
                if announcedLost.remove(phone.key) != nil {
                    say(phone.key, "\(phone.name) is back online", "It uses this Mac's Internet again.", sound: false)
                } else if !shared.contains(phone.key) {
                    say(phone.key, "\(phone.name) is online", "It uses this Mac's Internet through the cable.", sound: false)
                }
                shared.insert(phone.key)
            } else {
                sharing.remove(phone.key)
                if shared.contains(phone.key), !announcedLost.contains(phone.key), timers[phone.key] == nil {
                    let key = phone.key
                    timers[key] = Timer.scheduledTimer(withTimeInterval: lostAfter, repeats: false) { _ in
                        MainActor.assumeIsolated { self.lost(key) }
                    }
                }
            }
        }
        // Unplugged: forgotten, and a loss that was announced is taken back.
        for key in shared.union(sharing).union(announcedLost).subtracting(present) {
            timers.removeValue(forKey: key)?.invalidate()
            if announcedLost.contains(key) { center?.removeDeliveredNotifications(withIdentifiers: [Self.id(key)]) }
            shared.remove(key)
            sharing.remove(key)
            announcedLost.remove(key)
            names.removeValue(forKey: key)
        }
    }

    private func lost(_ key: String) {
        timers.removeValue(forKey: key)
        guard shared.contains(key), !sharing.contains(key), let name = names[key] else { return }
        announcedLost.insert(key)
        say(key, "\(name) lost the connection", "Cordon is getting it back. If it does not come back, unplug the phone and plug it in again.", sound: true)
    }

    /// One notification per phone at a time: a newer one takes the place of the last.
    private func say(_ key: String, _ title: String, _ body: String, sound: Bool) {
        if let debugOutput {
            debugOutput("\(title) | \(body)")
            return
        }
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        if sound { content.sound = .default }
        let request = UNNotificationRequest(identifier: Self.id(key), content: content, trigger: nil)
        Task {
            // Asked the first time there is something to say, not at launch.
            let allowed = (try? await center.requestAuthorization(options: [.alert, .sound])) == true
            refreshPermission()
            guard allowed else { return }
            try? await center.add(request)
        }
    }

    private static func id(_ key: String) -> String { "phone.\(key)" }

    // MARK: UNUserNotificationCenterDelegate

    /// Shown even while the menu is open, when Cordon counts as the app in front.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
