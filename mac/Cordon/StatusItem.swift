import AppKit
import CordonUpdate

/// The menu bar icon and its menu. The menu is rebuilt each time it opens, from the model.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let model: AppModel
    private let menu = NSMenu()
    /// Whether macOS keeps Cordon's notifications off (Notifier.off).
    var notificationsOff: () -> Bool = { false }
    /// Called as the menu opens.
    var onOpen: (() -> Void)?

    init(model: AppModel) {
        self.model = model
        super.init()
        menu.delegate = self
        menu.autoenablesItems = false
        item.menu = menu
        refresh()
    }

    /// The glyph is dimmed while nothing is shared.
    func refresh() {
        let label = "Cordon, \(model.statusText)"
        item.button?.image = Glyph.statusIcon(dimmed: model.sharing.isEmpty, label: label)
        item.button?.toolTip = model.statusText
        item.button?.setAccessibilityLabel(label)
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let sharing = !model.sharing.isEmpty
        let busy = model.phones.contains { $0.state == .waiting || $0.state == .asking }
        let stalled = !sharing && !busy && !model.stalled.isEmpty
        let symbol = sharing ? "checkmark.circle.fill" : model.phones.isEmpty ? "cable.connector" : stalled ? "exclamationmark.circle" : "ellipsis.circle"
        menu.addItem(info(model.statusText, symbol: symbol))
        if sharing {
            menu.addItem(info("Received \(Self.bytes(model.down)), sent \(Self.bytes(model.up))", symbol: nil))
        } else if model.phones.contains(where: { $0.state == .waiting }) {
            menu.addItem(info("Open Cordon on the phone, or install it first", symbol: nil))
            menu.addItem(action("Get Cordon for Android…", #selector(openPhoneApp)))
        } else if stalled {
            menu.addItem(info("Unlock the phone and check the cable", symbol: nil))
            menu.addItem(action("Try Again", #selector(retry)))
        } else if model.phones.isEmpty {
            menu.addItem(info("Plug in an Android phone and unlock it", symbol: nil))
        }

        if !model.phones.isEmpty {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem.sectionHeader(title: "Share this Mac's Internet with"))
            for phone in model.phones {
                let row = action(phone.name, #selector(toggle(_:)))
                row.representedObject = phone.key
                row.state = model.isAllowed(phone.key) ? .on : .off
                menu.addItem(row)
            }
        }

        menu.addItem(.separator())
        let login = action("Open at Login", #selector(toggleLogin))
        login.state = LoginItem.isOn ? .on : .off
        menu.addItem(login)
        if notificationsOff() { menu.addItem(action("Turn On Notifications…", #selector(openNotificationSettings))) }
        menu.addItem(.separator())
        addUpdateItems()
        menu.addItem(action("About Cordon", #selector(about)))
        menu.addItem(.separator())
        menu.addItem(action("Quit Cordon", #selector(quit), key: "q"))
    }

    func menuWillOpen(_ menu: NSMenu) {
        onOpen?()
    }

    /// The menu showed which version an update brought: it is not said again.
    func menuDidClose(_ menu: NSMenu) {
        Updater.shared.noticed()
    }

    /// Updates (docs/UPDATES.md): the newer version once one is known, and why it did not install
    /// by itself if its download was refused; a check on demand, and the switch of automatic
    /// updates. An update that is on its way takes the place of the offer. The first time the menu
    /// opens after an update, it names the version that is now installed.
    private func addUpdateItems() {
        let updater = Updater.shared
        switch updater.state {
        case let .downloading(release):
            menu.addItem(info("Downloading Cordon \(release.version)…", symbol: nil))
        case let .installing(release):
            menu.addItem(info("Installing Cordon \(release.version)…", symbol: nil))
        case .idle, .checking:
            if let release = updater.available {
                let offer = action("Update to Cordon \(release.version)…", #selector(offerUpdate))
                offer.isEnabled = updater.state == .idle
                menu.addItem(offer)
                if let why = updater.refusal { menu.addItem(info(why, symbol: nil)) }
            } else if let version = updater.updatedTo {
                menu.addItem(info("Updated to Cordon \(version)", symbol: nil))
                menu.addItem(action("What's New…", #selector(whatsNew)))
            }
        }
        let check = action(updater.state == .checking ? "Checking for Updates…" : "Check for Updates…", #selector(checkForUpdates))
        check.isEnabled = updater.state == .idle
        menu.addItem(check)
        let automatic = action("Update Automatically", #selector(toggleAutomaticUpdates))
        automatic.state = updater.automatic ? .on : .off
        menu.addItem(automatic)
    }

    private func info(_ text: String, symbol: String?) -> NSMenuItem {
        let item = NSMenuItem(title: text, action: nil, keyEquivalent: "")
        item.isEnabled = false
        if let symbol { item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        return item
    }

    private func action(_ title: String, _ selector: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.target = self
        item.isEnabled = true
        return item
    }

    static func bytes(_ count: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(clamping: count))
    }

    #if DEBUG
    /// The menu as it would open now, one line per item, for mac/tools/e2e-update.sh.
    func debugMenuTitles() -> [String] {
        menuNeedsUpdate(menu)
        return menu.items.map { item in
            item.isSeparatorItem ? "---" : item.title + (item.state == .on ? " (on)" : "") + (item.isEnabled ? "" : " (disabled)")
        }
    }
    #endif

    // MARK: Actions

    @objc private func toggle(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        if model.isAllowed(key) { model.stopSharing(with: key) } else { model.share(with: key) }
    }

    @objc private func retry() {
        model.retry()
    }

    @objc private func toggleLogin() { LoginItem.set(!LoginItem.isOn) }

    /// System Settings, at Cordon's notifications.
    @objc private func openNotificationSettings() {
        let id = Bundle.main.bundleIdentifier ?? "dev.sidali.cordon"
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") { NSWorkspace.shared.open(url) }
    }
    @objc private func offerUpdate() { Updater.shared.offer() }
    @objc private func checkForUpdates() { Updater.shared.check(manual: true) }
    @objc private func toggleAutomaticUpdates() { Updater.shared.automatic.toggle() }

    @objc private func whatsNew() {
        if let url = Update.releasePage(version: Updater.installedVersion) { NSWorkspace.shared.open(url) }
    }

    @objc private func openPhoneApp() {
        if let url = URL(string: Links.releases) { NSWorkspace.shared.open(url) }
    }

    @objc private func about() {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(
                string: "Internet from your Mac to your Android phone, through the cable.\nNo account, no server, nothing kept about what goes through.\n\n\(Links.source)",
                attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize), .foregroundColor: NSColor.secondaryLabelColor]),
        ])
    }

    @objc private func quit() { NSApp.terminate(nil) }
}

enum Links {
    static let source = "https://github.com/sidalidev/cordon"
    static let releases = "https://github.com/sidalidev/cordon/releases/latest"
}
