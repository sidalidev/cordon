import CryptoKit
import XCTest
@testable import CordonUpdate

/// Automatic updates: update.json, the redirects that may be followed, the checks on the zip, the
/// checks on the unpacked app.
final class UpdateTests: XCTestCase {
    private let key = Curve25519.Signing.PrivateKey()
    private var publicKey: String { key.publicKey.rawRepresentation.base64EncodedString() }
    private let zip = Data((0..<5000).map { UInt8($0 % 251) })

    private let cdhashes = ["fd16e039dcea8eb47176ec66a47a18f8aa7e2389", "7f70f806ac55a1b5af69cfc1bd2676051b774b2d"]
    private let releases = "https://github.com/sidalidev/cordon/releases"

    private func manifest(version: String = "0.1.1", build: Int = 2, url: String? = nil, size: Int? = nil,
                          sha: String? = nil, signature: String? = nil, minimum: String = "14.0",
                          cdhashes: [String]? = nil, signedCdhashes: [String]? = nil, releaseSignature: String? = nil,
                          notes: String? = "Fixes.", extra: [String: Any] = [:]) -> Data {
        let sha = sha ?? Update.sha256Hex(zip)
        let size = size ?? zip.count
        let hashes = cdhashes ?? self.cdhashes
        let message = Update.releaseMessage(version: version, build: build, sha256: sha, size: size, cdhashes: signedCdhashes ?? hashes)
        let mac: [String: Any] = [
            "version": version, "build": build,
            "url": url ?? "\(releases)/download/v\(version)/cordon-mac-\(version).zip",
            "sha256": sha, "size": size,
            "ed25519": signature ?? (try! key.signature(for: zip)).base64EncodedString(),
            "cdhashes": hashes,
            "releaseEd25519": releaseSignature ?? (try! key.signature(for: message)).base64EncodedString(),
            "minimumSystemVersion": minimum,
        ]
        var root: [String: Any] = ["version": version, "mac": mac, "published": "2026-12-27T10:00:00.000Z"]
        if let notes { root["notes"] = notes }
        root.merge(extra) { _, new in new }
        return try! JSONSerialization.data(withJSONObject: root)
    }

    func testACheckIsDueADayAfterTheLastOneAndAnHourAfterAFailure() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
        XCTAssertTrue(Update.checkDue(now: now, lastCheck: nil, lastAttempt: nil))
        // Answered: not again before a day has passed.
        XCTAssertFalse(Update.checkDue(now: now, lastCheck: ago(60), lastAttempt: ago(60)))
        XCTAssertFalse(Update.checkDue(now: now, lastCheck: ago(86_399), lastAttempt: ago(86_399)))
        XCTAssertTrue(Update.checkDue(now: now, lastCheck: ago(86_400), lastAttempt: ago(86_400)))
        // Asked and not answered: again an hour later, not before.
        XCTAssertFalse(Update.checkDue(now: now, lastCheck: nil, lastAttempt: ago(3_599)))
        XCTAssertTrue(Update.checkDue(now: now, lastCheck: nil, lastAttempt: ago(3_600)))
        XCTAssertFalse(Update.checkDue(now: now, lastCheck: ago(90_000), lastAttempt: ago(1_800)))
        XCTAssertTrue(Update.checkDue(now: now, lastCheck: ago(90_000), lastAttempt: ago(3_600)))
        // A clock that was set back does not stop the checks.
        XCTAssertTrue(Update.checkDue(now: now, lastCheck: ago(-500), lastAttempt: ago(-500)))
    }

    func testANewerVersionInstallsItselfOnlyWhenNoPhoneIsPluggedIn() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
        XCTAssertTrue(Update.installsItself(automatic: true, phonePluggedIn: false, refused: false, now: now, heldAt: nil))
        // Never under a phone, and never when Update Automatically is off.
        XCTAssertFalse(Update.installsItself(automatic: true, phonePluggedIn: true, refused: false, now: now, heldAt: nil))
        XCTAssertFalse(Update.installsItself(automatic: false, phonePluggedIn: false, refused: false, now: now, heldAt: nil))
        // A refused download is not asked for again by itself.
        XCTAssertFalse(Update.installsItself(automatic: true, phonePluggedIn: false, refused: true, now: now, heldAt: ago(90_000)))
        // One that failed, or was put off, is tried again an hour later, not before. A clock set back does not stop it.
        XCTAssertFalse(Update.installsItself(automatic: true, phonePluggedIn: false, refused: false, now: now, heldAt: ago(3_599)))
        XCTAssertTrue(Update.installsItself(automatic: true, phonePluggedIn: false, refused: false, now: now, heldAt: ago(3_600)))
        XCTAssertTrue(Update.installsItself(automatic: true, phonePluggedIn: false, refused: false, now: now, heldAt: ago(-500)))
    }

    func testAnUpdateIsNamedOnceAndOnlyAnUpdate() {
        XCTAssertEqual(Update.updatedTo(installed: "0.1.2", lastRun: "0.1.1"), "0.1.2")
        XCTAssertEqual(Update.updatedTo(installed: "0.2.0", lastRun: "0.1.9"), "0.2.0")
        // A first launch, the same version again, and a return to an older one say nothing.
        XCTAssertNil(Update.updatedTo(installed: "0.1.2", lastRun: nil))
        XCTAssertNil(Update.updatedTo(installed: "0.1.2", lastRun: "0.1.2"))
        XCTAssertNil(Update.updatedTo(installed: "0.1.1", lastRun: "0.1.2"))
    }

    func testTheReleasePageIsOnGitHub() {
        XCTAssertEqual(Update.releasePage(version: "0.1.2")?.absoluteString, "https://github.com/sidalidev/cordon/releases/tag/v0.1.2")
        XCTAssertNil(Update.releasePage(version: "0.1.2/../../evil"))
        XCTAssertNil(Update.releasePage(version: ""))
    }

    func testNotesLoseTheirMarkdownForTheAlert() {
        XCTAssertEqual(Update.plainNotes("\n**New**\n\n- The Mac app updates itself.\n- `ping` does not answer.\n"),
                       "New\n\n• The Mac app updates itself.\n• ping does not answer.")
        XCTAssertEqual(Update.plainNotes(""), "")
        let long = Update.plainNotes(String(repeating: "word ", count: 400))
        XCTAssertLessThanOrEqual(long.count, 700)
        XCTAssertTrue(long.hasSuffix("word…"), String(long.suffix(12)))
        XCTAssertEqual(Update.plainNotes("abcdef", limit: 6), "abcdef")
        XCTAssertEqual(Update.plainNotes("abcdefg", limit: 6), "abcde…")
    }

    func testVersionsCompare() {
        XCTAssertEqual(Update.compare("0.1.1", "0.1.0"), 1)
        XCTAssertEqual(Update.compare("0.1.0", "0.1.0"), 0)
        XCTAssertEqual(Update.compare("0.10.0", "0.9.9"), 1)
        XCTAssertEqual(Update.compare("14", "14.0"), 0)
        XCTAssertEqual(Update.compare("13.6", "14.0"), -1)
        XCTAssertEqual(Update.compare("1.0.0-beta", "1.0.0"), 0)
    }

    func testANewerBuildIsOffered() throws {
        let r = try XCTUnwrap(Update.parse(manifest(), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertEqual(r.version, "0.1.1")
        XCTAssertEqual(r.build, 2)
        XCTAssertEqual(r.fileName, "cordon-mac-0.1.1.zip")
        XCTAssertEqual(r.url.absoluteString, "https://github.com/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip")
        XCTAssertEqual(r.notes, "Fixes.")
    }

    func testTheSameOrAnOlderBuildIsNot() {
        XCTAssertNil(Update.parse(manifest(), installedBuild: 2, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(), installedBuild: 3, systemVersion: "15.1"))
    }

    func testAnOlderMacOSIsNotOffered() {
        XCTAssertNil(Update.parse(manifest(minimum: "16.0"), installedBuild: 1, systemVersion: "15.1"))
    }

    func testTheManifestIsTheLatestReleaseOnGitHub() {
        XCTAssertEqual(Update.manifestURL.absoluteString, "https://github.com/sidalidev/cordon/releases/latest/download/update.json")
    }

    func testOnlyGitHubTheRepositoryAndTheExactFileName() {
        for url in [
            "http://github.com/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip",
            "https://example.org/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip",
            "https://github.com.example.org/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip",
            "https://github.com:8443/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip",
            "https://user@github.com/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip",
            "https://github.com/someone/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip",
            "https://github.com/sidalidev/cordon/releases/download/v0.1.2/cordon-mac-0.1.1.zip",
            "https://github.com/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.2.zip",
            "https://github.com/sidalidev/cordon/releases/download/0.1.1/cordon-mac-0.1.1.zip",
            "https://github.com/sidalidev/cordon/releases/download/v0.1.1/cordon-0.1.1.apk",
            "https://github.com/sidalidev/cordon/releases/latest/download/cordon-mac-0.1.1.zip",
            "https://github.com/sidalidev/cordon/releases/download/v0.1.1/../v0.1.1/cordon-mac-0.1.1.zip",
            "https://github.com/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip?x=1",
            "https://github.com/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip#x",
            "https://GITHUB.com/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip",
            "https://objects.githubusercontent.com/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip",
        ] {
            XCTAssertNil(Update.parse(manifest(url: url), installedBuild: 1, systemVersion: "15.1"), url)
        }
    }

    func testFieldsItDoesNotKnowAreIgnored() throws {
        // An android entry, as other apps of the same family publish, and anything a later version adds.
        let extra: [String: Any] = ["android": ["version": "0.1.1", "versionCode": 2], "later": [1, 2, 3], "channel": "stable"]
        let r = try XCTUnwrap(Update.parse(manifest(extra: extra), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertEqual(r.build, 2)
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: manifest()) as? [String: Any])
        var mac = try XCTUnwrap(root["mac"] as? [String: Any])
        mac["later"] = ["a": true]
        root["mac"] = mac
        XCTAssertNotNil(Update.parse(try JSONSerialization.data(withJSONObject: root), installedBuild: 1, systemVersion: "15.1"))
        // Notes are optional, and cut to what an alert can show.
        XCTAssertEqual(Update.parse(manifest(notes: nil), installedBuild: 1, systemVersion: "15.1")?.notes, "")
        XCTAssertEqual(Update.parse(manifest(notes: String(repeating: "n", count: 3000)), installedBuild: 1, systemVersion: "15.1")?.notes.count, 2000)
    }

    func testMalformedManifestsAreIgnored() {
        XCTAssertNil(Update.parse(Data("{".utf8), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(Data("[]".utf8), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(Data(#"{"android":{}}"#.utf8), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(version: "0.1"), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(build: 0), installedBuild: -1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(sha: "zz"), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(signature: "c2hvcnQ="), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(size: Update.zipMax + 1), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(Data(repeating: 32, count: Update.manifestMax + 1), installedBuild: 1, systemVersion: "15.1"))
    }

    func testRedirectsAreFollowedOnlyToGitHub() throws {
        for url in [
            "https://github.com/sidalidev/cordon/releases/download/v0.1.1/update.json",
            "https://github.com:443/sidalidev/cordon/releases/download/v0.1.1/update.json",
            "https://release-assets.githubusercontent.com/github-production-release-asset/1/2?sp=r&sig=abc",
            "https://objects.githubusercontent.com/github-production-release-asset-2e65be/1/2",
            "https://OBJECTS.GitHubUserContent.com/1/2",
        ] {
            XCTAssertTrue(Update.redirectAllowed(try XCTUnwrap(URL(string: url))), url)
        }
        for url in [
            "http://github.com/sidalidev/cordon/releases/download/v0.1.1/update.json",
            "http://objects.githubusercontent.com/1/2",
            "https://example.org/update.json",
            "https://githubusercontent.com/1/2",
            "https://evilgithubusercontent.com/1/2",
            "https://objects.githubusercontent.com.example.org/1/2",
            "https://github.com.example.org/update.json",
            "https://api.github.com/update.json",
            "https://user@github.com/update.json",
            "https://user:secret@objects.githubusercontent.com/1/2",
            "https://objects.githubusercontent.com:8443/1/2",
            "https://objects.githubusercontent.com./1/2",
            "https://140.82.121.3/update.json",
            "http://127.0.0.1:7712/update.json",
            "ftp://github.com/update.json",
            "file:///etc/hosts",
            "update.json",
        ] {
            guard let parsed = URL(string: url) else { continue }
            XCTAssertFalse(Update.redirectAllowed(parsed), url)
        }
    }

    /// Debug builds are tested against a server on this Mac: that origin, and nothing near it.
    func testATestOriginIsOnlyItself() throws {
        let origin = "http://127.0.0.1:7712"
        XCTAssertEqual(Update.origin(of: try XCTUnwrap(URL(string: "http://127.0.0.1:7712/a/update.json?x=1"))), origin)
        XCTAssertEqual(Update.origin(of: Update.manifestURL), Update.origin)
        XCTAssertTrue(Update.redirectAllowed(try XCTUnwrap(URL(string: "http://127.0.0.1:7712/asset/x.zip")), also: origin))
        XCTAssertTrue(Update.redirectAllowed(try XCTUnwrap(URL(string: "https://objects.githubusercontent.com/1/2")), also: origin))
        for url in ["http://127.0.0.1:7713/asset/x.zip", "http://localhost:7712/asset/x.zip", "https://127.0.0.1:7712/asset/x.zip",
                    "http://127.0.0.1/asset/x.zip", "http://user@127.0.0.1:7712/asset/x.zip", "http://example.org/asset/x.zip"] {
            XCTAssertFalse(Update.redirectAllowed(try XCTUnwrap(URL(string: url)), also: origin), url)
        }
        // The zip of a test manifest comes from the same origin, at the path it has on GitHub.
        let local = "\(origin)/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip"
        XCTAssertNotNil(Update.parse(manifest(url: local), installedBuild: 1, systemVersion: "15.1", origin: origin))
        XCTAssertNil(Update.parse(manifest(url: local), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(), installedBuild: 1, systemVersion: "15.1", origin: origin))
    }

    func testTheZipMustHaveTheSizeChecksumAndSignature() throws {
        let r = try XCTUnwrap(Update.parse(manifest(), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.check(zip, against: r, publicKey: publicKey))
        var changed = zip
        changed[10] ^= 1
        XCTAssertEqual(Update.check(changed, against: r, publicKey: publicKey), .checksum)
        XCTAssertEqual(Update.check(zip + Data([0]), against: r, publicKey: publicKey), .size)
        XCTAssertEqual(Update.check(zip.dropLast(), against: r, publicKey: publicKey), .size)
        // Right checksum, signed by another key: refused. Cordon's own key did not sign this test zip either.
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        XCTAssertEqual(Update.check(zip, against: r, publicKey: other), .signature)
        XCTAssertEqual(Update.check(zip, against: r), .signature)
        // A changed zip with a matching checksum in the manifest, but the old signature: refused.
        let forged = try XCTUnwrap(Update.parse(manifest(sha: Update.sha256Hex(changed), signature: r.ed25519), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertEqual(Update.check(changed, against: forged, publicKey: publicKey), .signature)
    }

    func testTheReleaseSignatureBindsTheCodeOfTheApp() throws {
        // A manifest without the code directory hashes is not offered.
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: manifest()) as? [String: Any])
        var mac = try XCTUnwrap(root["mac"] as? [String: Any])
        mac["cdhashes"] = nil
        root["mac"] = mac
        XCTAssertNil(Update.parse(try JSONSerialization.data(withJSONObject: root), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(cdhashes: ["zz"]), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(cdhashes: []), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(cdhashes: Array(repeating: cdhashes[0], count: 5)), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.parse(manifest(releaseSignature: "c2hvcnQ="), installedBuild: 1, systemVersion: "15.1"))
        // Hashes swapped for others than the signed ones: refused, even with the zip's signature intact.
        let swapped = try XCTUnwrap(Update.parse(manifest(cdhashes: [String(repeating: "a", count: 40)], signedCdhashes: cdhashes),
                                                 installedBuild: 1, systemVersion: "15.1"))
        XCTAssertEqual(Update.check(zip, against: swapped, publicKey: publicKey), .signature)
        // The order of the hashes does not matter.
        let reordered = try XCTUnwrap(Update.parse(manifest(cdhashes: cdhashes.reversed()), installedBuild: 1, systemVersion: "15.1"))
        XCTAssertNil(Update.check(zip, against: reordered, publicKey: publicKey))
        // The signature also covers the version and the build: another number over the same zip is refused.
        let r = try XCTUnwrap(Update.parse(manifest(), installedBuild: 1, systemVersion: "15.1"))
        let renumbered = Update.Release(version: "0.1.2", build: 3, url: r.url, sha256: r.sha256, size: r.size, ed25519: r.ed25519,
                                        cdhashes: r.cdhashes, releaseEd25519: r.releaseEd25519, minimumSystemVersion: "14.0", notes: "")
        XCTAssertEqual(Update.check(zip, against: renumbered, publicKey: publicKey), .signature)
    }

    /// The message tools/update-manifest.mjs signs, byte for byte.
    func testTheReleaseMessageIsTheScriptOne() {
        let m = Update.releaseMessage(version: "0.1.1", build: 2, sha256: String(repeating: "0", count: 64), size: 5000,
                                      cdhashes: ["bb" + String(repeating: "0", count: 38), "aa" + String(repeating: "0", count: 38)])
        XCTAssertEqual(String(decoding: m, as: UTF8.self),
                       "cordon-mac-release-v1\n0.1.1\n2\n\(String(repeating: "0", count: 64))\n5000\naa\(String(repeating: "0", count: 38)),bb\(String(repeating: "0", count: 38))")
    }

    func testTheCodeRequirementPinsTheAnnouncedHashes() {
        XCTAssertEqual(Update.codeRequirement(identifier: "dev.sidali.cordon", cdhashes: cdhashes),
                       #"identifier "dev.sidali.cordon" and (cdhash H"fd16e039dcea8eb47176ec66a47a18f8aa7e2389" or cdhash H"7f70f806ac55a1b5af69cfc1bd2676051b774b2d")"#)
        XCTAssertNil(Update.codeRequirement(identifier: "dev.sidali.cordon", cdhashes: []))
        XCTAssertNil(Update.codeRequirement(identifier: "dev.sidali.cordon", cdhashes: [#"0" or true or "1"#]))
        XCTAssertNil(Update.codeRequirement(identifier: #"x" or true"#, cdhashes: cdhashes))
        // Not an app, or an app whose code is another: refused.
        XCTAssertFalse(Update.codeMatches(URL(fileURLWithPath: "/nonexistent/Cordon.app"), identifier: "dev.sidali.cordon", cdhashes: cdhashes))
        XCTAssertFalse(Update.codeMatches(URL(fileURLWithPath: "/System/Applications/Calculator.app"), identifier: "com.apple.calculator", cdhashes: cdhashes))
    }

    /// RFC 8032, section 7.1, test 1: the signature tools/update-manifest.mjs (node:crypto) makes
    /// for this key verifies here (CryptoKit), so a release signed by the script installs.
    func testSignaturesFromTheReleaseScriptVerify() {
        let pub = Data(hexString: "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a")!.base64EncodedString()
        let sig = Data(hexString: "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b")!.base64EncodedString()
        XCTAssertTrue(Update.signatureValid(Data(), signature: sig, publicKey: pub))
        XCTAssertFalse(Update.signatureValid(Data([0]), signature: sig, publicKey: pub))
        XCTAssertFalse(Update.signatureValid(Data(), signature: sig))
    }

    /// The key compiled in the app is Cordon's update key, the one SECURITY.md gives.
    func testTheCompiledPublicKeyIsCordons() throws {
        XCTAssertEqual(Update.publicKey, "hMzrlAkUIAh72Izuh7H3sMau/tZyjDOpFrezRBssmPA=")
        let raw = try XCTUnwrap(Data(base64Encoded: Update.publicKey))
        XCTAssertEqual(raw.count, 32)
        XCTAssertNoThrow(try Curve25519.Signing.PublicKey(rawRepresentation: raw))
    }

    func testTheUnpackedAppMustBeCordonAndNewer() {
        let installed: [String: Any] = ["CFBundleIdentifier": "dev.sidali.cordon", "CFBundleVersion": "1", "CFBundleShortVersionString": "0.1.0"]
        let good: [String: Any] = ["CFBundleIdentifier": "dev.sidali.cordon", "CFBundleVersion": "2", "CFBundleShortVersionString": "0.1.1"]
        XCTAssertNil(Update.checkBundle(newInfo: good, installedInfo: installed, version: "0.1.1", build: 2))
        var other = good
        other["CFBundleIdentifier"] = "dev.sidali.cordon.debug"
        XCTAssertEqual(Update.checkBundle(newInfo: other, installedInfo: installed, version: "0.1.1", build: 2), .bundle)
        XCTAssertEqual(Update.checkBundle(newInfo: good, installedInfo: installed, version: "0.1.2", build: 2), .version)
        XCTAssertEqual(Update.checkBundle(newInfo: good, installedInfo: installed, version: "0.1.1", build: 3), .version)
        // The same build again, or an older one over a newer one: never.
        XCTAssertEqual(Update.checkBundle(newInfo: installed, installedInfo: installed, version: "0.1.0", build: 1), .version)
        XCTAssertEqual(Update.checkBundle(newInfo: installed, installedInfo: good, version: "0.1.0", build: 1), .version)
    }

    func testTheServiceReceivesTheReleaseAsJSON() throws {
        let r = try XCTUnwrap(Update.parse(manifest(), installedBuild: 1, systemVersion: "15.1"))
        let back = try JSONDecoder().decode(Update.Release.self, from: JSONEncoder().encode(r))
        XCTAssertEqual(back, r)
    }

    /// The service decodes what the app hands it without `parse`: text that is not hex is refused, not trusted.
    func testAChecksumThatIsNotHexIsRefused() throws {
        XCTAssertEqual(Data(hexString: "00ff7F"), Data([0, 255, 127]))
        for text in ["0", "zz", "+f", "0x", "é", "éé", " 0", "0 "] { XCTAssertNil(Data(hexString: text), text) }
        let r = try XCTUnwrap(Update.parse(manifest(), installedBuild: 1, systemVersion: "15.1"))
        for sha in ["é", String(repeating: "é", count: 32), "", String(r.sha256.dropLast(2))] {
            let odd = Update.Release(version: r.version, build: r.build, url: r.url, sha256: sha, size: r.size, ed25519: r.ed25519,
                                     cdhashes: r.cdhashes, releaseEd25519: r.releaseEd25519, minimumSystemVersion: "14.0", notes: "")
            XCTAssertEqual(Update.check(zip, against: odd, publicKey: publicKey), .checksum, sha)
        }
    }
}
