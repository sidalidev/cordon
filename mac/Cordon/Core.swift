import Foundation

enum PhoneState: String, Sendable {
    /// Plugged in, not shared with: the user has not said yes for this phone.
    case found
    /// Asked to switch to accessory mode, not back yet.
    case asking
    /// Its app is silent: not installed, not opened yet, or sharing stopped on the phone.
    case waiting
    case sharing
    case gone
}

/// An event from the core (core/src/host.rs, `Event::to_json`).
enum CoreEvent: Sendable {
    case phone(key: String, name: String, state: PhoneState, app: String?)
    case traffic(up: UInt64, down: UInt64)

    init?(json: String) {
        struct Wire: Decodable {
            let event: String
            let key: String?
            let name: String?
            let state: String?
            let app: String?
            let up: UInt64?
            let down: UInt64?
        }
        guard let wire = try? JSONDecoder().decode(Wire.self, from: Data(json.utf8)) else { return nil }
        switch wire.event {
        case "phone":
            guard let key = wire.key, let state = wire.state.flatMap(PhoneState.init(rawValue:)) else { return nil }
            self = .phone(key: key, name: wire.name ?? "", state: state, app: wire.app)
        case "traffic":
            self = .traffic(up: wire.up ?? 0, down: wire.down ?? 0)
        default:
            return nil
        }
    }
}

/// The core (../core): watches the USB ports and carries the phones' traffic. Started once, for
/// the life of the app. Its events arrive on the main thread, in order.
final class Core: @unchecked Sendable {
    private var host: OpaquePointer?
    private let deliver: @MainActor @Sendable (CoreEvent) -> Void

    init(deliver: @escaping @MainActor @Sendable (CoreEvent) -> Void) {
        self.deliver = deliver
    }

    /// `allowed`: the keys of the phones to share with.
    func start(allowed: [String]) {
        guard host == nil, let json = try? JSONEncoder().encode(allowed), let text = String(data: json, encoding: .utf8) else { return }
        let context = Unmanaged.passUnretained(self).toOpaque()
        host = text.withCString { allowed in
            cordon_start(allowed, { json, context in
                guard let json, let context else { return }
                let core = Unmanaged<Core>.fromOpaque(context).takeUnretainedValue()
                guard let event = CoreEvent(json: String(cString: json)) else { return }
                let deliver = core.deliver
                DispatchQueue.main.async { MainActor.assumeIsolated { deliver(event) } }
            }, context)
        }
    }

    func allow(_ key: String) {
        guard let host else { return }
        key.withCString { cordon_allow(host, $0) }
    }

    func forget(_ key: String) {
        guard let host else { return }
        key.withCString { cordon_forget(host, $0) }
    }

    /// Tells the phones to drop their tunnels and waits for it: they are back on their own
    /// network when this returns.
    func stop() {
        guard let host else { return }
        self.host = nil
        cordon_stop(host)
    }
}
