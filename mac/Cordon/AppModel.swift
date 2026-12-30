import AppKit
import ServiceManagement

/// What the menu shows, and what the user decided: which phones share this Mac's connection.
@MainActor
final class AppModel {
    struct Phone {
        let key: String
        var name: String
        var state: PhoneState
        /// The version of Cordon on the phone, once it has spoken.
        var app: String?
    }

    /// The phones plugged in, in the order they arrived.
    private(set) var phones: [Phone] = []
    private(set) var up: UInt64 = 0
    private(set) var down: UInt64 = 0

    /// Called after every change, to refresh the menu bar icon.
    var onChange: (() -> Void)?
    /// A phone the user has not decided about was plugged in.
    var onNewPhone: ((Phone) -> Void)?

    private let defaults: UserDefaults
    private lazy var core = Core { [weak self] event in self?.handle(event) }
    /// Phones the user said "not now" for, until they are unplugged.
    private var declined: Set<String> = []

    private static let allowedKey = "allowedPhones"

    /// Keys of the phones to share with (a short hash of their serial number, made by the core).
    private var allowed: Set<String> {
        get { Set(defaults.stringArray(forKey: Self.allowedKey) ?? []) }
        set { defaults.set(newValue.sorted(), forKey: Self.allowedKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func start() {
        core.start(allowed: Array(allowed))
    }

    func stop() {
        core.stop()
    }

    func isAllowed(_ key: String) -> Bool { allowed.contains(key) }

    /// Shares with this phone now and each time it is plugged in. The first yes also opens Cordon
    /// at login, so that it keeps working without being thought of.
    func share(with key: String) {
        if allowed.isEmpty { LoginItem.set(true) }
        allowed.insert(key)
        declined.remove(key)
        core.allow(key)
    }

    func stopSharing(with key: String) {
        allowed.remove(key)
        declined.insert(key)
        core.forget(key)
    }

    func decline(_ key: String) {
        declined.insert(key)
    }

    /// Tries again to share with every phone the user said yes to that is not shared with.
    func retry() {
        for phone in stalled { core.allow(phone.key) }
    }

    var sharing: [Phone] { phones.filter { $0.state == .sharing } }

    /// The phones the user said yes to that are plugged in and not shared with: sharing did not
    /// start, and the core has stopped asking them on its own.
    var stalled: [Phone] { phones.filter { $0.state == .found && allowed.contains($0.key) } }

    /// One line on what is going on, for the top of the menu and the icon's tooltip.
    var statusText: String {
        if let first = sharing.first {
            return sharing.count == 1 ? "Sharing with \(first.name)" : "Sharing with \(sharing.count) phones"
        }
        if let phone = phones.first(where: { $0.state == .waiting }) { return "Waiting for Cordon on \(phone.name)" }
        if let phone = phones.first(where: { $0.state == .asking }) { return "Connecting to \(phone.name)" }
        if let phone = stalled.first {
            return stalled.count == 1 ? "Sharing with \(phone.name) did not start" : "Sharing with \(stalled.count) phones did not start"
        }
        if let phone = phones.first { return "\(phone.name) is plugged in" }
        return "No phone plugged in"
    }

    #if DEBUG
    /// For mac/tools/e2e-menu.sh: an event as the core would send it, and the user's yes or no
    /// without the core and without the login item.
    func debugPlay(_ json: String) {
        if let event = CoreEvent(json: json) { handle(event) }
    }

    func debugDecide(_ key: String, yes: Bool) {
        if yes {
            allowed.insert(key)
            declined.remove(key)
        } else {
            allowed.remove(key)
            declined.insert(key)
        }
        onChange?()
    }
    #endif

    private func handle(_ event: CoreEvent) {
        switch event {
        case let .traffic(up, down):
            self.up = up
            self.down = down
        case let .phone(key, name, state, app):
            let index = phones.firstIndex { $0.key == key }
            if state == .gone {
                if let index { phones.remove(at: index) }
                declined.remove(key)
            } else if let index {
                phones[index].state = state
                if !name.isEmpty { phones[index].name = name }
                if let app, !app.isEmpty { phones[index].app = app }
            } else {
                let phone = Phone(key: key, name: name.isEmpty ? "Android phone" : name, state: state, app: app)
                phones.append(phone)
                // The question is for a phone nobody decided about. One the user said yes to
                // and that could not be shared with gets a line in the menu instead.
                if state == .found, !declined.contains(key), !allowed.contains(key) { onNewPhone?(phone) }
            }
        }
        onChange?()
    }
}

/// Open at login, through SMAppService.
enum LoginItem {
    static var isOn: Bool { SMAppService.mainApp.status == .enabled }

    @discardableResult
    static func set(_ on: Bool) -> Bool {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            return false
        }
        return true
    }
}
