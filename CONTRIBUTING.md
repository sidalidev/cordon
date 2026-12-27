# Contributing to Cordon

```bash
cd core && cargo test && cargo clippy --all-targets
```

That checks the core. Then, per part:

- Android: JDK 21, Android SDK 36. `cd android && ./gradlew :app:testDebugUnitTest :app:lintDebug :app:assembleDebug`.
- Rust: the version named in `rust-toolchain.toml`, which `rustup` installs by itself the first time.
- Mac: Xcode 26, macOS 14 or later, Rust with the `aarch64-apple-darwin` target. `cd mac && ./build.sh debug`. After editing `project.yml`, run `xcodegen generate`.
- Updates of the Mac app: `swift test --package-path mac/CordonUpdate`, `node --test tools/update-manifest.test.mjs`, and end to end on a Mac, without GitHub, `mac/tools/e2e-update.sh` (docs/UPDATES.md).
- The Mac's menu in each situation, without a phone: `mac/tools/e2e-menu.sh`.
- End to end, on an Android emulator: `tools/e2e.sh --avd <name>`, or `tools/e2e.sh` with one already running. It also stops sharing with a finger, in the app and from Quick Settings. The emulator has no USB port, so the debug app reaches the core through a test cable (docs/PROTOCOL.md, section 6).
- Repository checks: `bash .github/checks.sh` (after an Android release build).

A real phone is the only way to try the USB side. `cargo run --manifest-path core/Cargo.toml -- phones` says whether the phone that is plugged in answers, and `-- run --verbose` shares with it and prints what happens.

## Ground rules

- **The protocol is one document.** A change to a message or a number starts in [docs/PROTOCOL.md](docs/PROTOCOL.md), then the core and the Android app. `frame.rs` and `Frames.kt` carry the same tests.
- **No Internet permission on Android**, ever, and no new permission without a line in `docs/permissions.txt`. No analytics, no Google Play Services.
- **No administrator rights, no driver, no change to the system** on the computer.
- **Nothing about the traffic is written anywhere.** Debug output is opt-in and goes to the terminal.
- **No new dependency** without a strong reason. Today: `ipstack`, `nusb`, `tokio`, `socket2`, `futures-lite`, `serde_json`, `log` (core); AndroidX (Android); nothing outside Apple frameworks (Mac).
- **Colors, sizes and motion come from the token files** (`Tokens.kt`, `Tokens.swift`). The checks refuse `.dp`, `.sp` and `Color(0x` elsewhere in the Android sources.
- English only in the apps. Sentence case, one verb per button, no exclamation marks.
- Commits in English, authored `Sid <contact@sidali.dev>`.
