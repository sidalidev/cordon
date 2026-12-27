# Assets

Everything Cordon ships that is not code, and its license.

| Asset | Where | Author | License |
|---|---|---|---|
| Bricolage Grotesque (variable: optical size, width, weight), the titles | `android/app/src/main/res/font/bricolage_grotesque.ttf` | The Bricolage Grotesque Project Authors, from github.com/google/fonts (`ofl/bricolagegrotesque`) | SIL Open Font License 1.1, [text](android/app/src/main/assets/licenses/BricolageGrotesque-OFL.txt), shipped in the app |
| Figtree (variable: weight), the text | `android/app/src/main/res/font/figtree.ttf` | The Figtree Project Authors, from github.com/google/fonts (`ofl/figtree`) | SIL Open Font License 1.1, [text](android/app/src/main/assets/licenses/Figtree-OFL.txt), shipped in the app |
| App icon and menu bar glyph: two cream plugs joined by a green cable, on ink | `android/app/src/main/res/drawable/ic_*.xml`, `mac/Cordon/Glyph.swift`, `mac/tools/make-icon.swift` | Sid, sidali.dev | Apache-2.0, like the apps |
| The drawing on the phone's home screen: a computer, a cable, a phone | `MainActivity.kt` (`Hero`) | Sid, sidali.dev | Apache-2.0 |

The Mac app also uses SF Symbols in its menu, drawn by macOS and not shipped by Cordon. No sound is shipped.

Code from others, built into the apps: the Rust crates listed in `core/Cargo.lock` (the IP stack `ipstack`, the USB library `nusb`, the runtime `tokio` and what they need), and the AndroidX and Kotlin libraries listed in `android/app/build.gradle.kts`.
