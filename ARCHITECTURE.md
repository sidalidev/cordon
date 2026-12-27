# Architecture

Three parts, one protocol ([docs/PROTOCOL.md](docs/PROTOCOL.md)).

```
core/      Rust. The computer's side: USB, the session, the IP stack, the sockets.
mac/       Swift, AppKit. The menu bar app. Links the core as a static library.
android/   Kotlin, Compose. The app on the phone: a tunnel and two copying threads.
tools/     End to end test on an emulator, release scripts.
docs/      The protocol, updates, permissions, security reviews.
```

## core

| File | What it does |
|---|---|
| `aoa.rs` | Asks a phone to switch to accessory mode, and opens the pipe. |
| `cable.rs` | The pipe, one transfer at a time: USB, or TCP for the tests. |
| `frame.rs` | Frames inside a transfer. Mirrored by `Frames.kt`, with the same tests. |
| `link.rs` | One phone: HELLO, PING, BYE, silence, and the loop that fills transfers. |
| `pipe.rs` | Hands IP packets between the link and the IP stack. |
| `relay.rs` | Accepts what the phone opens and makes it a socket of this computer. Decides what may not be reached. |
| `dns.rs` | Finds the computer's own resolver. |
| `ports.rs` | Decides what to do about each phone: who is allowed, when to ask, when to try again, what to report. No USB in it, so every sequence is tested, including random ones. |
| `host.rs` | Watches the USB ports and carries out what `ports.rs` decides: asks phones to switch, starts and stops links. |
| `ffi.rs` | The four C functions the Mac app calls (`include/cordon.h`). |
| `trace.rs` | Debug output, off unless asked for. |
| `main.rs` | The command line: `run`, `phones`, `test-listen`. |

Events leave the core as lines of JSON (`host::Event::to_json`): a phone found, asked, waiting, sharing, gone, and the byte counters.

## mac

`Core.swift` wraps the C functions and delivers events on the main queue. `AppModel.swift` holds the phones and the user's choices. `StatusItem.swift` draws the menu. `CordonApp.swift` asks the one question.

Updates ([docs/UPDATES.md](docs/UPDATES.md)) are three pieces: `CordonUpdate/`, a small Swift package with every check an update must pass, used by both of the others and tested on its own; `Cordon/Updater.swift`, which asks GitHub, downloads and checks, by itself when no phone is plugged in; and `CordonUpdater/`, a service outside the sandbox that checks again and swaps the app. `tools/release.sh` and `tools/publish.sh` make and publish a release.

## android

`AttachActivity` is what Android opens when the cable is plugged in: it starts `LinkService` and leaves. `LinkService` is the `VpnService`: one thread reads the cable and writes to the tunnel, one does the reverse, and a watchdog drops the tunnel when the computer falls silent. `MainActivity` shows the state and puts Android's questions the first time. `About.kt` is About and "What leaves your device".

## Invariants

- The Android app has no Internet permission, and the released app has no code that would need one.
- A phone is sent nothing before its user said yes on the computer.
- The tunnel only exists while the computer is heard.
- Nothing about the traffic is written anywhere; debug output is opt-in and goes to the terminal.
- Sizes and colors come from the token files (`Tokens.kt`, `Tokens.swift`).

## Where to start

Read the protocol, then `core/src/link.rs` and `android/.../LinkService.kt` side by side: they are the two ends of the same conversation.
