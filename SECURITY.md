# Security policy

## Reporting a vulnerability

Use GitHub's private vulnerability reporting on this repository (Security, Report a vulnerability), or write to **contact@sidali.dev** with "Cordon security issue" in the subject. Please do not post the issue anywhere public first. You will get an answer within a week. The Android app's About screen has a "Report a security issue" button that opens the same form.

Include what an attacker can do, the steps to reproduce, and the version or commit.

## Scope

In scope: anything that lets the phone reach the services that listen only on the computer itself; that makes the computer share with a phone its user did not allow; that makes the Android app send anything other than through the cable; that keeps the tunnel up after the cable is gone or the computer has gone silent; that writes traffic, addresses or serial numbers anywhere; that lets a file other than a release signed with Cordon's keys be installed as an update.

Out of scope: what the computer can see of the phone's traffic by design, and what the phone can reach on the computer's network by design (see [THREAT_MODEL.md](THREAT_MODEL.md)); a computer or a phone that is already under someone else's control.

## Design notes

- Specification: [docs/PROTOCOL.md](docs/PROTOCOL.md). No cryptography of its own: the cable is the only link.
- Android permissions: exactly [docs/permissions.txt](docs/permissions.txt). There is no Internet permission; the repository checks refuse a release build that asks for one.
- Mac: App Sandbox with the entitlements in [docs/entitlements-mac.txt](docs/entitlements-mac.txt) (USB, outgoing connections), hardened runtime. No administrator rights, no driver, no change to the system's network settings.
- The part that parses what comes from the cable and from the network is written in Rust, and the frame parsers on both sides are tested with the same cases.
- Reviews: [docs/security](docs/security).

## Release signing

Android releases on [GitHub](https://github.com/sidalidev/cordon/releases) are signed with this certificate, the same for every version:

```
SHA-256: 3F:C4:52:00:AD:B3:02:40:D8:D9:8C:14:70:89:37:CE:C2:7D:6C:4D:DA:00:3E:F7:91:D2:EB:69:82:D5:3B:F4
```

Check a downloaded APK with `apksigner verify --print-certs cordon-<version>.apk`, or compare with the fingerprint that the About screen shows for the installed app. Each APK and zip in a release comes with a `.sha256` file.

The Mac app is signed ad hoc for now (no Apple Developer ID). Its automatic updates are signed with an Ed25519 key whose public half is compiled in the app:

```
Ed25519 (base64): hMzrlAkUIAh72Izuh7H3sMau/tZyjDOpFrezRBssmPA=
```

How updates are checked: [docs/UPDATES.md](docs/UPDATES.md).
