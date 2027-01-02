import AppKit

/// Cordon for the Mac: a menu bar app. It watches the USB ports, and a phone the user said yes to
/// uses this Mac's Internet connection as soon as it is plugged in.
@main
enum CordonMain {
    @MainActor private static var delegate: AppDelegate?

    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        Self.delegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model: AppModel = {
        #if DEBUG
        // `Cordon --debug-play` keeps its choices apart, and starts from none.
        if CommandLine.arguments.contains("--debug-play"), let scratch = UserDefaults(suiteName: "dev.sidali.cordon.debug.play") {
            scratch.removePersistentDomain(forName: "dev.sidali.cordon.debug.play")
            return AppModel(defaults: scratch)
        }
        #endif
        return AppModel()
    }()
    private var statusItem: StatusItemController?
    private let notifier = Notifier()
    private var terminated: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        Updater.shared.noteLaunch()
        let status = StatusItemController(model: model)
        statusItem = status
        notifier.start()
        status.notificationsOff = { [weak notifier] in notifier?.off ?? false }
        status.onOpen = { [weak notifier] in notifier?.refreshPermission() }
        // A newer version waits for the last phone to be unplugged (Updater.phonesLeft).
        model.onChange = { [weak status, weak model, weak notifier] in
            status?.refresh()
            guard let model else { return }
            notifier?.update(model.phones)
            if model.phones.isEmpty { Updater.shared.phonesLeft() }
        }
        model.onNewPhone = { [weak self] phone in self?.ask(about: phone) }
        Updater.shared.phonePluggedIn = { [weak model] in !(model?.phones.isEmpty ?? true) }
        #if DEBUG
        // `Cordon --debug-events` prints what the core reports and asks nothing (tools/e2e.sh).
        if CommandLine.arguments.contains("--debug-events") {
            model.onNewPhone = nil
            notifier.debugOutput = { print("cordon: notify: \($0)"); fflush(stdout) }
            model.onChange = { [weak model, weak status, weak notifier] in
                status?.refresh()
                guard let model else { return }
                notifier?.update(model.phones)
                let phones = model.phones.map { "\($0.name)=\($0.state.rawValue)" }.joined(separator: ", ")
                print("cordon: \(model.statusText) [\(phones)] up \(model.up) down \(model.down)")
                fflush(stdout)
                if model.phones.isEmpty { Updater.shared.phonesLeft() }
            }
        }
        // `Cordon --debug-menu` prints the menu as it would open, at launch and after each check
        // for an update (mac/tools/e2e-update.sh).
        if CommandLine.arguments.contains("--debug-menu") {
            let menu = { [weak status] in
                for title in status?.debugMenuTitles() ?? [] { print("cordon: menu: \(title)") }
                fflush(stdout)
            }
            Updater.shared.debugChecked = menu
            menu()
        }
        // `Cordon --debug-phone [seconds]` shows a phone that shares, for that long or for good,
        // without the core: an update waits for it to be unplugged (mac/tools/e2e-update.sh).
        if let flag = CommandLine.arguments.firstIndex(of: "--debug-phone") {
            let phone = { (state: String) in "{\"event\":\"phone\",\"key\":\"debug\",\"name\":\"Test phone\",\"state\":\"\(state)\"}" }
            model.debugPlay(phone("sharing"))
            if flag + 1 < CommandLine.arguments.count, let seconds = Double(CommandLine.arguments[flag + 1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak model] in
                    print("cordon: the test phone is unplugged")
                    fflush(stdout)
                    model?.debugPlay(phone("gone"))
                }
            }
        }
        // `Cordon --debug-play` reads on its standard input what the core would report, one JSON
        // event per line, and `yes KEY` or `no KEY` for what the user would answer. It prints the
        // menu after each line and quits at the end. No core, no update check, no question on
        // screen (mac/tools/e2e-menu.sh).
        if CommandLine.arguments.contains("--debug-play") {
            model.onNewPhone = { phone in print("cordon: asks about \(phone.name)") }
            // What the notifications would say, with a loss told after one second instead of ten.
            notifier.debugOutput = { print("cordon: notify: \($0)") }
            notifier.lostAfter = 1
            while let line = readLine() {
                let words = line.split(separator: " ")
                if words.count == 2, words[0] == "yes" || words[0] == "no" {
                    model.debugDecide(String(words[1]), yes: words[0] == "yes")
                } else if words.count == 2, words[0] == "wait", let seconds = Double(words[1]) {
                    // Time passes, and the timers that were due fire.
                    RunLoop.main.run(until: Date().addingTimeInterval(seconds))
                } else if !line.isEmpty {
                    model.debugPlay(line)
                }
                print("cordon: after \(line.isEmpty ? "nothing" : line)")
                for title in status.debugMenuTitles() { print("cordon: menu: \(title)") }
            }
            fflush(stdout)
            exit(0)
        }
        #endif
        // `kill`, and whatever else stops a program with a signal, quits Cordon as its menu does:
        // the phones are told, instead of being left with a tunnel that leads nowhere.
        signal(SIGTERM, SIG_IGN)
        let terminated = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        terminated.setEventHandler { NSApp.terminate(nil) }
        terminated.resume()
        self.terminated = terminated
        // Before an update opens the new version, the phones are let go, as when Cordon quits.
        Updater.shared.willRelaunch = { [weak self] in self?.model.stop() }
        // A copy made to try updates (debug builds only) leaves the USB ports to the installed Cordon.
        if !Updater.isTestCopy { model.start() }
        Updater.shared.start()
    }

    /// The phones drop their tunnels before the app goes: they are not left without a network.
    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Asked once per phone. Nothing is sent to a phone before the answer is yes.
    private func ask(about phone: AppModel.Phone) {
        let alert = NSAlert()
        alert.messageText = "Share this Mac's Internet with \(phone.name)?"
        alert.informativeText = "The phone uses this Mac's connection through the cable, each time it is plugged in. Cordon opens at login to keep that working. You can stop it from the menu bar."
        alert.addButton(withTitle: "Share")
        alert.addButton(withTitle: "Not Now")
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn {
            model.share(with: phone.key)
        } else {
            model.decline(phone.key)
        }
    }
}
