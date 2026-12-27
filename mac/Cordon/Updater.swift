import AppKit
import CordonUpdate

/// Automatic updates (docs/UPDATES.md).
///
/// - Check: update.json of the latest release on GitHub, 3 seconds after launch and then once a
///   day (again an hour after a failure), when Update Automatically is on, the default. The
///   request carries no identifier: no cookie, no cache, a fixed User-Agent "Cordon-mac/<version>".
///   GitHub answers with a redirect to the host that holds the file: only GitHub's are followed.
/// - A newer build, Update Automatically on: it installs by itself as soon as no phone is plugged
///   in (Update.installsItself), with nothing on screen: no question, no window, and no
///   notification, which Cordon has no permission to show and does not ask for. The new version
///   says it once in its menu.
/// - A phone that stays plugged in, or a check asked from the menu: the menu offers the newer
///   build, and a click installs it, with a window that shows the progress.
/// - Install: the zip is downloaded, never more than its announced size, its SHA-256 and Ed25519
///   signatures are checked (Update.check), then CordonUpdater.xpc checks it all again, swaps
///   Cordon.app for the new one, and the new version opens.
@MainActor
final class Updater {
    static let shared = Updater()

    enum State: Equatable {
        case idle
        /// Asked from the menu: the answer comes in an alert.
        case checking
        case downloading(Update.Release)
        case installing(Update.Release)
    }

    private(set) var state: State = .idle
    /// The newer release found, if any: the menu offers it.
    private(set) var available: Update.Release?
    /// Called before the new version opens, so that the phones and the USB ports are let go first.
    var willRelaunch: (() -> Void)?
    /// Whether a phone is plugged in: no update installs by itself under one.
    var phonePluggedIn: () -> Bool = { false }

    /// Why the newer release did not install, when its download was refused: the menu says it
    /// under the offer.
    var refusal: String? {
        guard let refused, refused.build == available?.build else { return nil }
        return refused.message
    }

    /// The installed version, the first time its menu opens after an update (`noticed`).
    var updatedTo: String? {
        defaults.string(forKey: Self.updatedKey) == Self.installedVersion ? Self.installedVersion : nil
    }

    /// Update Automatically, on by default: the check at launch and once a day, and the newer
    /// version installed by itself. Turned on again: checks at once.
    var automatic: Bool {
        get { defaults.bool(forKey: Self.automaticKey) }
        set {
            guard newValue != automatic else { return }
            defaults.set(newValue, forKey: Self.automaticKey)
            if newValue { check(manual: false) }
        }
    }

    private static let automaticKey = "automaticUpdates"
    /// The version that ran last, and the one to name once in the menu after an update.
    private static let lastRunKey = "lastRunVersion"
    private static let updatedKey = "updatedTo"
    /// How often the clock is looked at, to see whether a check is due (Update.checkDue).
    private static let look: TimeInterval = 900
    /// How long after the last phone is unplugged a waiting update installs, in nanoseconds.
    private static let settle: UInt64 = 10_000_000_000
    /// A download says how far it is each time this many bytes have arrived.
    private nonisolated static let step = 32 * 1024

    private let defaults = UserDefaults.standard
    private let progress = UpdateProgress()
    private let redirects = Redirects(also: Updater.testOrigin)
    private var timer: Timer?
    /// When update.json was last asked for, and last answered. Kept in memory only: every launch
    /// checks anyway, so nothing about it needs to be written down.
    private var lastAttempt: Date?
    private var lastCheck: Date?
    /// When an install last failed or was put off with Later, and the build whose download was refused.
    private var heldAt: Date?
    private var refused: (build: Int, message: String)?
    /// The install under way shows nothing: it started by itself.
    private var quiet = false
    private var alerting = false

    private let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCredentialStorage = nil
        c.urlCache = nil
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 600
        c.httpAdditionalHeaders = ["User-Agent": "Cordon-mac/\(Updater.installedVersion)", "Accept-Language": "en"]
        return URLSession(configuration: c)
    }()

    private init() {
        defaults.register(defaults: [Self.automaticKey: true])
    }

    static var installedVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static var installedBuild: Int {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String).flatMap(Int.init) ?? 0
    }

    static var systemVersion: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "\(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    // MARK: Tests of debug builds

    #if DEBUG
    /// Debug builds only. A copy made by mac/tools/e2e-update.sh names, in its Info.plist, the
    /// throwaway key its test releases are signed with and the address of its manifest, on this
    /// Mac. In the Info.plist and not in launch arguments: those are dropped when a sandboxed app
    /// opens its new version, and the copy that opens after an update must still be a test.
    static let test: (key: String, manifest: URL)? = {
        guard let entry = Bundle.main.object(forInfoDictionaryKey: "CordonUpdateTest") as? [String: String],
              let key = entry["key"], let manifest = entry["manifest"].flatMap(URL.init(string:)),
              manifest.scheme == "http", manifest.host == "127.0.0.1", manifest.port != nil
        else { return nil }
        return (key, manifest)
    }()

    /// `--debug-update-install` runs with nobody to click: alerts are printed and answered with their
    /// first button.
    private static let unattended = CommandLine.arguments.contains("--debug-update-install")
    /// Called after each check, and after an install that failed by itself, for `--debug-menu`.
    var debugChecked: (() -> Void)?
    #endif

    /// A copy made to try updates leaves the USB ports to the installed Cordon. Never in a release build.
    static var isTestCopy: Bool {
        #if DEBUG
        return test != nil
        #else
        return false
        #endif
    }

    private static var manifestURL: URL {
        #if DEBUG
        if let test { return test.manifest }
        #endif
        return Update.manifestURL
    }

    /// The one origin of a test, besides GitHub: the zip comes from there, and redirects may stay there.
    private static var testOrigin: String? {
        #if DEBUG
        if let test { return Update.origin(of: test.manifest) }
        #endif
        return nil
    }

    private static var publicKey: String {
        #if DEBUG
        if let test { return test.key }
        #endif
        return Update.publicKey
    }

    /// `--debug-update-skip-app-check` hands the zip to the installer service unchecked, to test the
    /// service's own checks. Never in a release build.
    private static var skipsOwnCheck: Bool {
        #if DEBUG
        return CommandLine.arguments.contains("--debug-update-skip-app-check")
        #else
        return false
        #endif
    }

    // MARK: Checking

    /// At launch, before anything else: is this the first run of a newer version? The menu says
    /// so once.
    func noteLaunch() {
        // A copy made to try updates keeps no trace of its runs.
        guard !Self.isTestCopy else { return }
        if let version = Update.updatedTo(installed: Self.installedVersion, lastRun: defaults.string(forKey: Self.lastRunKey)) {
            defaults.set(version, forKey: Self.updatedKey)
        }
        if defaults.string(forKey: Self.lastRunKey) != Self.installedVersion {
            defaults.set(Self.installedVersion, forKey: Self.lastRunKey)
        }
    }

    /// The menu showed which version this is: it is not said again.
    func noticed() {
        if defaults.object(forKey: Self.updatedKey) != nil { defaults.removeObject(forKey: Self.updatedKey) }
    }

    /// At launch: a first check a few seconds later, then a look every quarter of an hour at
    /// whether one is due.
    func start() {
        guard timer == nil else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            #if DEBUG
            // `--debug-update-check` asks as Check for Updates… does, whatever Update Automatically says.
            if CommandLine.arguments.contains("--debug-update-check") {
                self.check(manual: true)
                return
            }
            #endif
            if self.automatic { self.check(manual: false) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: Self.look, repeats: true) { _ in
            Task { @MainActor in Updater.shared.checkIfDue() }
        }
    }

    /// A check when one is due. Otherwise, a newer version already known gets its chance to
    /// install: an hour may have passed since a download that did not finish.
    private func checkIfDue() {
        if automatic, Update.checkDue(now: Date(), lastCheck: lastCheck, lastAttempt: lastAttempt) {
            check(manual: false)
        } else {
            installIfQuiet()
        }
    }

    /// Asks GitHub for update.json. `manual`: Check for Updates…, which tells the answer in an alert.
    func check(manual: Bool) {
        if manual {
            guard state == .idle else { return }
            state = .checking
        }
        lastAttempt = Date()
        Task { @MainActor in
            do {
                let answer = try await latest()
                let found = answer.release
                lastCheck = Date()
                available = found
                if manual { state = .idle }
                #if DEBUG
                print("cordon: update check: " + (found.map { "\($0.version) (\($0.build)) is available" } ?? "no newer version") + " (HTTP \(answer.status))")
                fflush(stdout)
                debugChecked?()
                #endif
                guard manual else {
                    installIfQuiet()
                    return
                }
                if found != nil {
                    offer()
                } else {
                    alert("Cordon is up to date", "Cordon \(Self.installedVersion) is the newest version.")
                }
            } catch {
                if manual { state = .idle }
                #if DEBUG
                print("cordon: update check failed: \(error.localizedDescription)")
                fflush(stdout)
                debugChecked?()
                #endif
                if manual { alert("Couldn't check for updates", "Cordon couldn't reach GitHub. Check your connection and try again.") }
            }
        }
    }

    /// update.json as GitHub serves it now, and the newer release it announces, if any.
    private func latest() async throws -> (release: Update.Release?, status: Int) {
        var request = URLRequest(url: Self.manifestURL)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (status, body) = try await fetch(request, limit: Update.manifestMax)
        // 404: no release yet, or one without a manifest. Nothing to offer, and nothing wrong.
        guard status == 200 || status == 404 else { throw URLError(.badServerResponse) }
        let release = status == 200
            ? Update.parse(body, installedBuild: Self.installedBuild, systemVersion: Self.systemVersion, origin: Self.testOrigin ?? Update.origin)
            : nil
        return (release, status)
    }

    /// One request. Its redirects are followed only to GitHub (Redirects), and its answer is read
    /// up to `limit` bytes: nothing longer than expected is ever kept.
    private func fetch(_ request: URLRequest, limit: Int, progress: (@Sendable (Int) -> Void)? = nil) async throws -> (status: Int, body: Data) {
        let (bytes, response) = try await session.bytes(for: request, delegate: redirects)
        guard let status = (response as? HTTPURLResponse)?.statusCode else {
            bytes.task.cancel()
            throw URLError(.badServerResponse)
        }
        guard status == 200 else {
            bytes.task.cancel()
            return (status, Data())
        }
        let body = try await Self.read(bytes, limit: limit, progress: progress)
        return (status, body)
    }

    /// The body of an answer as it arrives, `limit` bytes at most: a longer one is given up. Off
    /// the main thread: it is read byte by byte.
    private nonisolated static func read(_ bytes: URLSession.AsyncBytes, limit: Int, progress: (@Sendable (Int) -> Void)?) async throws -> Data {
        var body = Data()
        for try await byte in bytes {
            guard body.count < limit else {
                bytes.task.cancel()
                throw Update.Refusal.size
            }
            body.append(byte)
            if let progress, body.count % step == 0 { progress(body.count) }
        }
        return body
    }

    // MARK: Installing

    /// The last phone was unplugged: a newer version that was waiting for that installs a little
    /// later, if no phone is back by then. A cable that is unplugged and plugged in again at once,
    /// or a USB port that restarts, does not meet an update on its way.
    func phonesLeft() {
        guard available != nil, state == .idle else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.settle)
            installIfQuiet()
        }
    }

    /// The newer version installs by itself when nothing stands in the way (Update.installsItself).
    /// Asked after each check, a little after the last phone is unplugged, and each time the clock
    /// is looked at.
    private func installIfQuiet() {
        guard state == .idle, !alerting, let release = available,
              Update.installsItself(automatic: automatic, phonePluggedIn: phonePluggedIn(), refused: refused?.build == release.build,
                                    now: Date(), heldAt: heldAt)
        else { return }
        install(release, quietly: true)
    }

    /// The menu's "Update to Cordon x.y.z…": what is new, then Install or Later.
    func offer() {
        guard state == .idle, let release = available else { return }
        var text = (release.notes.isEmpty ? "" : Update.plainNotes(release.notes) + "\n\n")
            + "You have \(Self.installedVersion). Cordon checks the update's signature, replaces itself and opens again."
        if phonePluggedIn() { text += " A phone that is plugged in loses its connection for a moment." }
        if automatic { text += " Choose Later, and Cordon installs it by itself later on, when no phone is plugged in." }
        guard alert("Cordon \(release.version) is available", text, buttons: ["Install", "Later"]) else {
            heldAt = Date()
            return
        }
        install(release, quietly: false)
    }

    /// Download, check, hand over to the installer service, open the new version. `quietly`: by
    /// itself, with nothing on screen.
    private func install(_ release: Update.Release, quietly: Bool) {
        guard state == .idle else { return }
        state = .downloading(release)
        quiet = quietly
        if !quietly { progress.show("Downloading Cordon \(release.version)…", fraction: 0) }
        Task { @MainActor in
            do {
                let zip = try await download(release)
                // A phone was plugged in while the zip was on its way: its connection is not cut
                // for an update nobody asked for now. The zip is dropped, and asked for again once
                // the phone is gone.
                if quietly, phonePluggedIn() {
                    try? FileManager.default.removeItem(at: zip.deletingLastPathComponent())
                    state = .idle
                    return
                }
                state = .installing(release)
                if !quietly { progress.show("Checking the signature and installing…", fraction: nil) }
                try await installService(zip: zip, release: release)
                relaunch()
            } catch let refusal as Update.Refusal {
                fail(refusal.message, of: release, refused: true)
            } catch let error as InstallError {
                fail(error.text, of: release, refused: true)
            } catch {
                fail("The download did not finish. Check your connection and try again.", of: release, refused: false)
            }
        }
    }

    private struct InstallError: Error { let text: String }

    /// `refused`: the download or the app in it did not pass a check, and would not pass it the
    /// next time either. An install that started by itself fails without a word on screen: the
    /// menu keeps the offer, and says why under it.
    private func fail(_ message: String, of release: Update.Release, refused: Bool) {
        state = .idle
        progress.close()
        heldAt = Date()
        if refused { self.refused = (release.build, message) }
        #if DEBUG
        print("cordon: update failed: \(message)")
        fflush(stdout)
        if quiet { debugChecked?() }
        #endif
        guard !quiet else { return }
        alert("Update not installed", message + " Cordon keeps working with the current version.")
    }

    /// Downloads the zip, checks its size, SHA-256 and signatures, and leaves it in the app's
    /// temporary folder for the installer service.
    private func download(_ release: Update.Release) async throws -> URL {
        let (status, data) = try await fetch(URLRequest(url: release.url), limit: release.size) { received in
            Task { @MainActor in Updater.shared.received(received, of: release) }
        }
        guard status == 200 else { throw URLError(.badServerResponse) }
        if !Self.skipsOwnCheck, let refusal = Update.check(data, against: release, publicKey: Self.publicKey) { throw refusal }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("update", isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = folder.appendingPathComponent(release.fileName)
        try data.write(to: zip)
        return zip
    }

    /// The bar follows the download. A count that arrives late, once the download is over, is dropped.
    private func received(_ count: Int, of release: Update.Release) {
        guard state == .downloading(release), !quiet else { return }
        progress.show("Downloading Cordon \(release.version)…", fraction: Double(count) / Double(release.size))
    }

    /// CordonUpdater.xpc checks the zip again and swaps the apps.
    private func installService(zip: URL, release: Update.Release) async throws {
        let payload = try JSONEncoder().encode(release)
        let name = (Bundle.main.bundleIdentifier ?? "dev.sidali.cordon") + ".updater"
        let message: String? = try await withCheckedThrowingContinuation { continuation in
            nonisolated(unsafe) let connection = NSXPCConnection(serviceName: name)
            connection.remoteObjectInterface = NSXPCInterface(with: UpdaterService.self)
            connection.resume()
            let once = Once()
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in
                if once.take() { continuation.resume(throwing: InstallError(text: Update.Refusal.install.message)) }
                connection.invalidate()
            } as? UpdaterService
            guard let proxy else {
                if once.take() { continuation.resume(throwing: InstallError(text: Update.Refusal.install.message)) }
                return
            }
            proxy.install(zipPath: zip.path, release: payload) { result in
                if once.take() { continuation.resume(returning: result) }
                connection.invalidate()
            }
        }
        try? FileManager.default.removeItem(at: zip.deletingLastPathComponent())
        if let message { throw InstallError(text: message) }
    }

    /// Opens the new Cordon.app, then quits. The phones are let go first, as when Cordon quits, so
    /// that the new version finds the USB ports free. It is opened as a new instance: this one is
    /// still running, and macOS would otherwise only bring it forward.
    private func relaunch() {
        #if DEBUG
        print("cordon: update installed, opening the new version")
        fflush(stdout)
        #endif
        willRelaunch?()
        open(tries: 2)
    }

    /// This version cannot go on, its files were replaced under it: it quits whether the new one
    /// opened or not, after one more try a second later. Nothing comes to the front.
    private func open(tries: Int) {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.activates = false
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { app, _ in
            let opened = app != nil
            Task { @MainActor in
                guard !opened, tries > 1 else { return NSApp.terminate(nil) }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                Updater.shared.open(tries: tries - 1)
            }
        }
    }

    // MARK: Alerts

    /// One alert of the updater at a time. True when the first button was chosen.
    @discardableResult
    private func alert(_ title: String, _ text: String, buttons: [String] = []) -> Bool {
        #if DEBUG
        if Self.unattended {
            print("cordon: alert: \(title) | \(text.replacingOccurrences(of: "\n", with: " / "))" + (buttons.isEmpty ? "" : " [\(buttons.joined(separator: ", "))]"))
            fflush(stdout)
            return true
        }
        #endif
        guard !alerting else { return false }
        alerting = true
        defer { alerting = false }
        NSApp.activate()
        let box = NSAlert()
        box.messageText = title
        box.informativeText = text
        for button in buttons { box.addButton(withTitle: button) }
        return box.runModal() == .alertFirstButtonReturn
    }
}

/// GitHub answers with a redirect to the host that holds the file. Those are followed, and no
/// others (Update.redirectAllowed): a refused redirect ends the request with the redirect itself
/// as its answer, which is not the 200 a check or a download needs.
private final class Redirects: NSObject, URLSessionTaskDelegate {
    /// One more origin for the tests of debug builds, nil otherwise.
    private let origin: String?

    init(also origin: String?) {
        self.origin = origin
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let allowed = request.url.map { Update.redirectAllowed($0, also: origin) } ?? false
        completionHandler(allowed ? request : nil)
    }
}

/// True the first time only: an XPC reply and an error handler can both fire.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
