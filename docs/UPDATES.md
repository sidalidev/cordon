# Automatic updates

The Mac app updates itself: one `update.json` is published with each release, the app reads it, checks what it downloads, and installs it by itself as soon as no phone is plugged in. No store, no account, no identifier.

The Android app has no network permission, so it cannot fetch anything, updates included: Obtainium follows the same GitHub releases and installs `cordon-<x.y.z>.apk` when a new one appears. Every APK is signed with the same key (the certificate in [SECURITY.md](../SECURITY.md)), so Android accepts it over the installed app and refuses anything signed by another key.

## Where it is hosted

On GitHub Releases. Cordon has no server.

- `GET https://github.com/sidalidev/cordon/releases/latest/download/update.json`: the manifest below, the one of the latest release.
- `GET https://github.com/sidalidev/cordon/releases/download/v<x.y.z>/cordon-mac-<x.y.z>.zip`: the Mac app of that version.

GitHub answers both with a redirect to the host that holds the file. The app follows a redirect only over https, and only to `github.com` itself or to a host under `githubusercontent.com` (`Update.redirectAllowed`, CordonUpdate). Any other redirect is not followed, and the check or the download fails.

A release `v<x.y.z>` carries `cordon-<x.y.z>.apk`, `cordon-mac-<x.y.z>.zip`, their `.sha256` files and `update.json`. A published file never changes under the same name: to fix a release, the next version is published.

## update.json

```json
{
  "version": "0.1.1",
  "mac": { "version": "0.1.1", "build": 2, "url": "https://github.com/sidalidev/cordon/releases/download/v0.1.1/cordon-mac-0.1.1.zip",
           "sha256": "<SHA-256 of the zip>", "size": 3100000, "ed25519": "<Ed25519 signature of the zip, base64>",
           "cdhashes": ["<code directory hash of the app, one per architecture, 40 hex>"],
           "releaseEd25519": "<Ed25519 signature of the release message, base64>",
           "minimumSystemVersion": "14.0" },
  "notes": "<the CHANGELOG.md section of the version>",
  "published": "2026-12-27T18:00:00.000Z"
}
```

Written by `tools/update-manifest.mjs`, called by `tools/release.sh`. There is no `android` entry. The app ignores the fields it does not know.

`cdhashes` are the code directory hashes of the app inside the zip (one per architecture, as `codesign -dvvv --arch <arch>` prints them). `releaseEd25519` is the Ed25519 signature, by the update key, of the release message: the UTF-8 lines `cordon-mac-release-v1`, version, build, SHA-256 of the zip, size of the zip, and the sorted hashes joined by commas, joined by `\n` (`Update.releaseMessage`, `releaseMessage` in the tool).

## When the app checks

3 seconds after launch, then once a day, again an hour after a failure (the app looks at the clock every quarter of an hour). Only when **Update Automatically** is checked in the menu, which is the default. **Check for Updates…** asks at once, also when Update Automatically is off, and says the answer in an alert.

The request carries no identifier: no cookie (those GitHub sets are neither kept nor sent back), no cache, no device or installation number, no system profile. The User-Agent is `Cordon-mac/<version>` and the only language announced is `en`. GitHub sees the IP address, as for any request. The app keeps one setting, whether Update Automatically is on. When it last checked is kept in memory only.

When GitHub answers 404 (no release yet, or a release without a manifest), there is nothing to install and nothing wrong.

## When the app installs

A newer version (a higher `build`, and a macOS at least `minimumSystemVersion`) installs by itself, with nothing on screen: no question, no window, and no notification, which the app has no permission to show and does not ask for. Two things hold it back (`Update.installsItself`):

- **A phone is plugged in.** The update would cut its connection for a moment, so it waits until the last phone is unplugged, and ten seconds more, in case the cable is plugged in again at once. A phone plugged in while the zip is on its way holds it back too: the zip is dropped, and asked for again once the phone is gone. Meanwhile the menu offers **Update to Cordon x.y.z…** to whoever wants it at once: what is new, then Install or Later. Later puts it off for an hour at least.
- **Update Automatically is off.** Nothing is asked of GitHub and nothing installs. **Check for Updates…** still asks, and offers what it finds.

The first time the menu opens after an update, it names the version that is now installed, with **What's New…**, which opens that version's page on GitHub. It is said once. To know that an update happened, the app keeps the version it last ran.

An install that fails by itself shows nothing. A download that did not finish is tried again an hour later. One that a check refused (below) is not asked for again by itself until Cordon is opened again: the menu keeps the offer, and says why under it.

## Checks and installation

The Mac app is signed ad hoc (no Apple Developer ID) and sandboxed. A sandboxed app cannot replace itself, and everything it writes is quarantined. Cordon uses no third-party code for this: an atomic replacement checked by SHA-256 and by Ed25519 signatures.

1. `url` must be exactly `https://github.com/sidalidev/cordon/releases/download/v<version>/cordon-mac-<version>.zip` (`Update.parse`, CordonUpdate). The manifest itself is read up to 64 KB.
2. The app downloads the zip, never more than the announced size (from the menu, a small window shows the progress; by itself, nothing is shown), and checks the size, the SHA-256, the **Ed25519 signature of the whole zip** and the signature of the release against the public key compiled in the app (`Update.publicKey`). The private key is `~/.cordon/update-ed25519.pem` on the publisher's computer, mode 600, never in the repository or on GitHub.
3. The app hands the zip to **CordonUpdater.xpc**, an XPC service embedded in Cordon.app, reachable only by it, outside the sandbox and without any entitlement. It trusts nothing the app says, and never reads twice a file the app can write: it reads the zip once (no link followed, a regular file of the announced size, not memory-mapped), checks those bytes again (size, SHA-256, the signature of the zip and of the release), writes those same bytes into a folder of its own (mode 700, in its temporary folder, out of the app's reach), and unpacks that copy with `ditto` (without quarantine) into a hidden folder next to Cordon.app (mode 700). It then checks that the folder holds only `Cordon.app`, that its bundle id is the installed one's, that its version and build are the announced ones and its build is higher (no downgrade), and that its code signature is valid and is exactly the announced one: strict validation of every architecture and of the nested code, against the requirement `identifier "<installed bundle id>" and (cdhash H"<hash>" or ...)` built from the signed `cdhashes` (Security framework, `SecStaticCodeCheckValidityWithErrors`). An ad hoc signature proves nothing by itself; the pinned hashes do. Then it swaps the two apps in **one atomic rename** (`renamex_np`, `RENAME_SWAP`) and deletes the old one. Any failure leaves the installed app untouched.
4. The app lets go of the phones, as it does when it quits, opens the new version and quits.

If something is refused, Cordon keeps working with the current version and the menu still offers the update. Asked from the menu, the window closes and an alert says why. By itself, the reason is written under the offer in the menu.

If Cordon.app sits in a folder the person cannot write to, the update says so: move Cordon to Applications, or download the zip by hand.

Someone who takes over the GitHub repository or its releases can withhold updates or announce fake ones, not install anything: that needs the update key, kept on the publisher's computer only. Whoever had both the key and the repository could put code on every Mac that has Update Automatically on, within a day and without a click: that is what an automatic update is. Turning Update Automatically off puts every install behind a click.

## Publishing a release

```bash
tools/release.sh                 # builds, tests, signs; everything in build/release/<version>/
tools/publish.sh <version>       # the GitHub release, then a check online
```

`tools/release.sh` checks that the versions agree (`core/Cargo.toml`, `android/app/build.gradle.kts`, `mac/project.yml`, and the section of CHANGELOG.md), runs the tests (core, CordonUpdate, the manifest tool, Android), builds the signed APK (JDK of Android Studio: Homebrew's breaks Gradle) and checks its certificate and that it asks for no Internet permission, runs `.github/checks.sh` when it is there, builds the Mac app, refuses it if it carries a test override (below), zips it with `ditto` (without extended attributes: plain `unzip` would leave them as files inside the app and break its signature), unpacks the zip again with `ditto` and with `unzip` to see that the app is still the signed one, signs the zip and the release, and writes `update.json` and the `.sha256` files.

`tools/publish.sh` checks that the files are those `release.sh` made and that `update.json` names this zip at its GitHub address, refuses a version that is already published, and creates the release `v<version>` with `gh`. `gh` uploads the files to a draft and publishes it once they are all there, so `update.json` is never online without its zip. It then checks that the latest release serves this manifest and this zip, and waits for that: GitHub takes a minute or two to send `releases/latest/` to a release it has just published.

## Tests

- `swift test` in `mac/CordonUpdate` (`UpdateTests`): when a check is due, when a newer version installs by itself, the version named after an update, the manifest and its unknown fields, the exact GitHub address, the redirects that may be followed, versions, size, checksum, both signatures, the code requirement, the unpacked app, the notes shown in the alert, the RFC 8032 vector signed by Node and checked by CryptoKit, and the compiled public key equal to the one in SECURITY.md.
- `node --test tools/update-manifest.test.mjs`: the Ed25519 signature with RFC 8032 test 1, the release message byte for byte, the command line.
- `mac/tools/e2e-update.sh`, end to end on this Mac without GitHub. Two Debug builds, a version and the next one, are copied to a temporary folder, and their releases are signed with a key made on the spot. The copies run as a release does, in the sandbox and with the hardened runtime. A local server plays GitHub, with the same paths and the same redirects. It checks the menu, the request (no cookie sent back, no cache, the User-Agent), Update Automatically off, Check for Updates… and its answers, a newer version left alone while a phone is plugged in, a redirect to another host, the refusals with their alert and the installed copy left as it was (a zip signed by another key and a changed zip, refused by the app and, with the app's check skipped, by the installer service; a release whose signed `cdhashes` are not the app's; an app that is not newer than announced; a zip longer or shorter than announced), a refusal when Cordon installs by itself (no alert, the reason in the menu, the zip not asked for twice), then the update itself, twice: from Check for Updates… to Install, and by itself once a phone is unplugged, with no question and no alert. Each time the copy becomes the new build file for file, the old version quits, the new one opens and asks the server in its turn.

The test uses what only Debug builds have. A copy whose Info.plist has a `CordonUpdateTest` entry trusts the test key named there instead of the compiled one, reads its manifest from the address named there (`http://127.0.0.1:<port>` only), and leaves the USB ports alone. The entry is in the Info.plist and not in launch arguments because macOS drops the arguments when a sandboxed app opens another instance of itself: the version that opens after an update would no longer be a test. Five launch arguments drive a run: `--debug-update-install` (nobody clicks: the alerts are printed and answered with their first button), `--debug-update-check` (ask as Check for Updates… does), `--debug-update-skip-app-check` (hand the zip to the installer service unchecked), `--debug-menu` (print the menu) and `--debug-phone` (show a phone that shares, without the core, for a number of seconds or for good). None of this is compiled in a Release build, and `tools/release.sh` refuses an app in which it finds it.

Tried by hand against GitHub itself on 27 Dec 2026, before 0.1.2: a Release build of the new code numbered 0.1.0, in a temporary folder, found 0.1.1 in the real releases, checked it with Cordon's own key and became the published 0.1.1 by itself, down to its code directory hash, in 6 seconds. Once 0.1.2 was out, the same build numbered 0.1.1 became the published 0.1.2 the same way.

Not tried yet: the alerts and the progress window on screen, with a person clicking (the test reads their text, not their look); an update by itself of the Cordon installed in Applications, which the first version after 0.1.2 will be; an update asked from the menu while a phone is sharing; whether Open at Login stays on after an update.
