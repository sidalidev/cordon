# Cordon

**Your computer's Internet, on your phone, through the cable.**

Cordon gives an Android phone (GrapheneOS first) the Internet connection of the Mac it is plugged into. Plug the USB-C cable in: the phone uses the Mac's connection, Ethernet included. Unplug it: the phone is back on its own network within seconds.

No account, no server, no administrator rights on the Mac, and USB debugging stays off on the phone. The Android app has no Internet permission: the phone's traffic leaves through the cable, and the app itself cannot send anything anywhere.

| Plugged in, light | Plugged in, dark | Not plugged in | What leaves your device |
|---|---|---|---|
| ![The phone uses the computer's Internet](docs/screenshots/android/light-sharing.png) | ![The same screen in dark](docs/screenshots/android/dark-sharing.png) | ![Before the cable is plugged in](docs/screenshots/android/light-home.png) | ![What leaves your device](docs/screenshots/android/light-leaves.png) |

> **Status: 0.1.0.** Works end to end between a Mac (Apple silicon, macOS 26) and a Pixel 10 Pro under GrapheneOS (Android 17), and on the Android emulator through a test cable (`tools/e2e.sh`). Measured on a USB 2 cable: about 100 Mbit/s down and 60 to 110 Mbit/s up, on a line that gives the Mac 330 down and 215 up. That is what the cable carries on this phone, whatever the size of the packets. Not tried yet: other phones, Intel Macs, a USB 3 cable, Linux.

## Principles

- Your data belongs to you.
- No account. No tracking. No ads.
- Nothing leaves your phone except through the cable you plugged in.
- The code is open, so anyone can check this.

Audit status: internal review only ([docs/security](docs/security)), no external audit yet.

## What it does

- **Plug and it works.** The Mac app lives in the menu bar. The first time a phone is plugged in, it asks once whether to share with it. After that the cable is enough, also after a restart: Cordon opens at login.
- **Airplane mode is fine.** Apps are told the phone is online, with neither Wi-Fi nor mobile data on: no radio needed.
- **You know it works.** The Mac says when a phone is online through it. On the phone, the notification is green while it is online, red when the connection is lost, and a chip in the status bar reads Online (Android 16 and later). If the connection is lost for more than ten seconds, both say so, and say when it is back.
- **Unplug and it stops.** The phone drops the tunnel when the cable goes, and within 6 seconds when the Mac sleeps, quits Cordon or stops answering. It is never left without a network.
- **The whole phone.** Every app uses the Mac's connection, and names are looked up by the Mac's own resolver. IPv6 too, when the Mac has it.
- **A Stop button at hand.** On the phone, in the notification while it shares, in the app, and as a tile in Quick Settings. On the Mac, a switch per phone in the menu.
- **Nothing kept.** Two byte counters while sharing, in memory.

## How it works

1. The Mac asks the phone to switch its USB port to accessory mode (Android Open Accessory), saying it is Cordon. That needs neither USB debugging nor a driver.
2. Android opens the Cordon app, after asking the first time, and hands it a pipe to the Mac.
3. The app opens a tunnel on the phone (Android asks once) and copies every packet between the tunnel and the pipe.
4. On the Mac, each connection the phone opens becomes an ordinary connection of the Cordon app. No routing change, no address translation, no administrator rights, and whatever VPN or firewall the Mac uses applies to the phone too.

The protocol: [docs/PROTOCOL.md](docs/PROTOCOL.md). The code on one page: [ARCHITECTURE.md](ARCHITECTURE.md).

## Install

**Android** (Android 12 or later, no Google services needed): install with [Obtainium](https://github.com/ImranR98/Obtainium): add an app, paste `https://github.com/sidalidev/cordon`, and install. Obtainium also brings the updates, since the app cannot go online to fetch them. Or download `cordon-<version>.apk` from the [latest release](https://github.com/sidalidev/cordon/releases/latest) and check it against its `.sha256` file and the signing certificate in [SECURITY.md](SECURITY.md).

**Mac** (macOS 14 or later, Apple silicon): download `cordon-mac-<version>.zip` from the [latest release](https://github.com/sidalidev/cordon/releases/latest), unzip it and move `Cordon.app` to Applications. It lives in the menu bar (no Dock icon) and updates itself, when no phone is plugged in ([docs/UPDATES.md](docs/UPDATES.md)). It is signed ad hoc (no Apple Developer ID yet): if macOS says it cannot check the app, open System Settings, Privacy & Security, and choose Open Anyway.

Then plug the phone in and unlock it:

1. On the Mac, answer **Share** to "Share this Mac's Internet with your phone?".
2. On the phone, let Android open Cordon for this accessory (tick Always), then accept its connection request.

That is all. From then on, plugging the cable in is enough.

## Good to know

- **One VPN at a time.** Android runs a single VPN app at once, and Cordon's tunnel counts as one. While Cordon shares, another VPN app on the phone is disconnected, and an always-on VPN has to be turned off for Cordon to start. What the Mac reaches through its own VPN, the phone reaches too.
- **The phone takes the Mac's place on the network.** It reaches the Internet and the devices of the Mac's local network, as the Mac does. It does not reach the services that listen only on the Mac itself (localhost).
- **Airplane mode.** While the phone has neither Wi-Fi nor mobile data, Android has no network of the phone's own to tell apps about, and answers "no network" to apps that ask it the way they did for years. So Cordon tells Android that the tunnel is the network, and apps are told the phone is online. An app that wants to see Wi-Fi or mobile data itself still says it is offline: turn mobile data on for it, the traffic stays on the cable. Without Wi-Fi, Android also counts the cable as a metered connection, so apps set to save mobile data hold back, and updates set to wait for Wi-Fi wait.
- **`ping` does not answer** through the cable: ICMP is not carried.
- **GrapheneOS** blocks new USB connections while the phone is locked (its default): plug the cable in with the phone unlocked, or unlock it once it is plugged in.
- **Speed** depends on the cable. A charging cable is often USB 2, which is where the numbers above come from.
- **Developers:** with USB debugging on, `adb` stops answering while the phone is in accessory mode (seen on macOS). Stop sharing to use `adb` over the same cable.

What Cordon will not do, and why: [NON_GOALS.md](NON_GOALS.md). What it protects and what it does not: [THREAT_MODEL.md](THREAT_MODEL.md). What leaves the phone: [PRIVACY.md](PRIVACY.md).

## Build from source

**Mac** (Xcode 26, Rust 1.88 or later):

```bash
cd mac && ./build.sh          # Release: build/Cordon.app
cd mac && ./build.sh debug    # Debug: another app for macOS, with its own settings
```

**Android**:

```bash
export JAVA_HOME=<JDK 21>     # Android Studio's bundled runtime works
cd android && ./gradlew :app:assembleDebug          # app/build/outputs/apk/debug/app-debug.apk
```

**Command line**, on a Mac (it should build on Linux too, not tried):

```bash
cargo run --release --manifest-path core/Cargo.toml -- run
```

**Tests**: `cd core && cargo test`, `cd android && ./gradlew :app:testDebugUnitTest`, and end to end on an emulator with `tools/e2e.sh --avd <name>`. More in [CONTRIBUTING.md](CONTRIBUTING.md).

## If this project stops

There is nothing to shut down: no server, no account. The two apps keep working as they are. The protocol is written down in [docs/PROTOCOL.md](docs/PROTOCOL.md), and the code is under the Apache License 2.0.

## License

[Apache License 2.0](LICENSE). Fonts and other assets: [ASSETS.md](ASSETS.md).
