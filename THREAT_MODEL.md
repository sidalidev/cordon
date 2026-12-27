# Threat model

What Cordon protects, what it does not, and what it assumes. Written for version 0.1.0, updated for 0.1.2.

## What Cordon is, from a security point of view

While it shares, the computer is the phone's network. Cordon adds nothing on top of that, and takes nothing away: no encryption of its own, no filtering. The questions that matter are who decides that sharing happens, what the phone can reach, and what is left behind.

## What is protected

- **Sharing needs a yes on both sides.** On the computer, the user says once per phone that it may share. On the phone, Android asks before it opens Cordon for a computer, and asks once before Cordon may carry the traffic. Without all three, nothing flows.
- **The app cannot leak on its own.** The Android app has no Internet permission, so it cannot open a connection. What it carries leaves through the cable or not at all.
- **The tunnel ends with the cable.** Unplugged, the tunnel drops at once. If the computer sleeps, quits or freezes, the phone drops it after 6 seconds of silence and is back on its own network. Android also refuses IPv6 while a tunnel without IPv6 is up, so nothing takes the phone's own network on the side.
- **The computer's own services stay out of reach.** The phone cannot connect to localhost on the computer, in any spelling of the address. Development servers, databases and the like that listen only there are not exposed to the phone's apps.
- **Nothing is left behind.** No log of traffic, addresses or names on either side. The computer keeps a hash of the serial number of the phones it shares with, not the number.
- **No change to the computer.** No administrator rights, no driver, no routing or firewall change. Quitting the app undoes everything.

## What is not protected

- **The computer sees the phone's traffic**, as any network does: addresses, names looked up, and the content of what is not encrypted. A computer that is not yours can observe or tamper with what passes, like a Wi-Fi network that is not yours.
- **The phone has the computer's place on the network.** Its apps reach the Internet from the computer's address, the devices of the computer's local network, and what the computer reaches through its own VPN. Android's own limits on apps reaching the phone's local network do not apply to what goes through the tunnel. Services of the computer that listen on its network address, not only on localhost, are reachable too.
- **One VPN at a time.** Cordon's tunnel takes the place of another VPN app on the phone for as long as it shares. If you rely on that VPN for privacy, the computer's connection is used without it.
- **Another app on the phone can start sharing** when a computer running Cordon is plugged in and already accepted, by opening Cordon's screens. It cannot make Cordon share with a computer the user did not accept, and the notification shows that sharing is on.
- **Whoever can plug into the computer.** A device that presents the serial number of a phone the user allowed is shared with, without a question. That takes access to the computer's port while it is on, and knowing that serial number.
- **A phone or a computer already under someone else's control.**
- **The Mac app trusts its update key.** It installs by itself what that key signed, from this repository's releases ([docs/UPDATES.md](docs/UPDATES.md)). Taking over the repository is not enough to install anything; the key and the repository together would be. The key stays on the publisher's computer, and "Update Automatically" in the menu turns automatic installs off.

## Assumptions

- The USB cable is a private link between two devices the same person controls.
- Android enforces what it promises: an app without the Internet permission has no network, the accessory and tunnel requests cannot be answered by another app.
- macOS enforces the App Sandbox of the Mac app.

## Post-quantum

Nothing to break: Cordon encrypts nothing. The connections your apps make keep whatever protection they have.

## Regulation

Cordon is free, open source and not sold. As such it is outside the scope of the European Cyber Resilience Act. This will be looked at again if that changes.
