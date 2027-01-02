# Privacy

Cordon has no account and no server. There is nobody to send your data to.

## What leaves your phone

**While Cordon shares**, everything your phone's apps send and receive goes through the USB cable to the computer you plugged it into, and from there to the Internet like the computer's own traffic. It goes nowhere else. When sharing stops, the phone is back on its own network.

**What the computer can see** is what any network you join can see: the addresses your phone talks to, the names it looks up, and the content of connections that are not encrypted. The Cordon app on the computer looks at none of it beyond what it takes to pass it on, and writes none of it anywhere. Plug into computers you trust.

**Name lookups** are answered by the computer's own resolver, the one it uses for itself.

**The Android app itself** has no Internet permission. It opens no connection, sends no statistics, contains no tracker, and its only third-party code is the AndroidX and Kotlin libraries it is built with. It reads whether the phone has a network of its own, to tell Android that the tunnel is the network when it has none; that reading stays on the phone. Links on its About screens open in your browser, only when you tap them.

## What is kept

- **On the phone**: one setting, whether Android's question about notifications was already put. No history, no log of traffic. The app is left out of Android backups and device transfers.
- **On the Mac**: the list of phones you chose to share with, each as a hash of its USB serial number (the serial number itself is not kept), whether to update automatically, and the version of Cordon that ran last, to say once in the menu that an update happened. No history, no log of traffic.
- **In memory, while sharing**: two counters, bytes received and bytes sent, shown on both screens and forgotten when sharing stops.
- **Notifications**: the ones Cordon shows (a phone online, its connection lost, back) name the phone and say nothing about its traffic. They stay in the notification list of the phone or the Mac until you clear them, like any other app's.

Debug output exists for developers. It is off unless the computer's app is started with `CORDON_VERBOSE` set, it goes to the terminal that started it, and it names the addresses the phone talks to.

## Updates

**Android**: the app cannot go online, so it does not check for updates. Obtainium, or you, fetch new versions from GitHub.

**Mac**: the app asks GitHub for the latest release, at launch and once a day, and installs a newer one by itself when no phone is plugged in, unless you turn off Update Automatically in its menu. The requests carry no identifier: no cookie, no device or installation number. GitHub sees the address it comes from, as for any request. How an update is checked before it is installed: [docs/UPDATES.md](docs/UPDATES.md).

## Permissions

Android: [docs/permissions.txt](docs/permissions.txt), with the reason for each. Mac: the App Sandbox with the entitlements in [docs/entitlements-mac.txt](docs/entitlements-mac.txt).

## Your rights

There is no data about you held by the author, so there is nothing to ask for, correct or delete. To remove what the apps keep: uninstall the Android app; on the Mac, quit Cordon and delete it, and its settings with `defaults delete dev.sidali.cordon`.

## Contact

contact@sidali.dev
