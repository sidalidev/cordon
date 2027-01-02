# Changelog

What changed for the people who use Cordon. The technical history is in the commits.

## 0.1.5

**Improved**

- The phone's notification takes the colour of the connection: green while the phone uses the computer's Internet, red when it lost it, amber while the computer has not answered yet.
- After a loss, the same notification says "Back online" in green for a few seconds, instead of a second notification that Android bundled with the first.
- Nothing changes in the Mac app: its 0.1.5 only keeps the same number as the phone's.

**Known issues**

- An app that wants to see Wi-Fi or mobile data itself, not just a network, still says it is offline without them. Turning mobile data on satisfies it, and the traffic stays on the cable.
- Without Wi-Fi on the phone, Android counts the cable as a metered connection: apps set to save mobile data hold back, and updates set to wait for Wi-Fi wait.
- A cable that loses transfers makes the tunnel start over each time. Cordon always comes back, but the connections of the phone are cut each time.
- While Cordon shares, another VPN app on the phone is disconnected: Android runs one at a time.
- `ping` does not answer through the cable.
- With USB debugging on, `adb` stops answering while the phone is in accessory mode.
- Apple silicon Macs only for now.

## 0.1.4

**Improved**

- When Cordon is updated on the phone while the cable is plugged in, it takes the cable back by itself. Until now the phone stayed without the computer's Internet until the cable was plugged in again.
- When macOS keeps Cordon's notifications off, because the question went away unanswered or the answer was no, the Mac menu offers Turn On Notifications, which opens System Settings at Cordon.

**Known issues**

- An app that wants to see Wi-Fi or mobile data itself, not just a network, still says it is offline without them. Turning mobile data on satisfies it, and the traffic stays on the cable.
- Without Wi-Fi on the phone, Android counts the cable as a metered connection: apps set to save mobile data hold back, and updates set to wait for Wi-Fi wait.
- A cable that loses transfers makes the tunnel start over each time. Cordon always comes back, but the connections of the phone are cut each time.
- While Cordon shares, another VPN app on the phone is disconnected: Android runs one at a time.
- `ping` does not answer through the cable.
- With USB debugging on, `adb` stops answering while the phone is in accessory mode.
- Apple silicon Macs only for now.

## 0.1.3

**New**

- Apps know the phone is online in airplane mode. With neither Wi-Fi nor mobile data on, Android told the apps that ask it the way they did for years that there was no network, although everything went through the cable, and some said they were offline, banking apps and Instagram among them. Cordon now tells Android that the tunnel is the network, from the moment it starts, and again when the phone loses its own network while it shares.
- The Mac says when a phone is online through it, when a phone that is still plugged in has been without its connection for ten seconds, and when it is back. Nothing is said when a phone is unplugged. macOS asks once whether Cordon may show notifications.
- The phone says it too: after ten seconds without the computer, a notification with a sound says the connection is lost, and a quiet one says when it is back, or that the cable was unplugged. On Android 16 and later, the notification stays in the status bar as a small chip that reads Online.

**Improved**

- An answer no longer loses its end when the site drops the connection right after sending it. Through the cable, the last kilobytes of a download or of a page could never arrive, and the app that asked for them went on waiting.
- Cordon no longer gives up on a phone that is plugged in. A link that fails is opened again after 1 second, then 2, 4, 8, 15, and every 30 seconds from then on. Until now three failures in a row stopped the sharing until the cable was plugged in again.
- On the phone, a cable that stops taking what the phone sends is let go and taken again by itself. It could leave the app waiting for the computer for ever.
- A mouse, a keyboard or a headset with buttons made by a phone maker is no longer taken for a phone.
- "Try Again" in the Mac menu acts on every phone whose sharing did not start.

**Known issues**

- An app that wants to see Wi-Fi or mobile data itself, not just a network, still says it is offline without them. Turning mobile data on satisfies it, and the traffic stays on the cable.
- Without Wi-Fi on the phone, Android counts the cable as a metered connection: apps set to save mobile data hold back, and updates set to wait for Wi-Fi wait.
- A cable that loses transfers makes the tunnel start over each time. Cordon now always comes back, but the connections of the phone are cut each time.
- While Cordon shares, another VPN app on the phone is disconnected: Android runs one at a time.
- `ping` does not answer through the cable.
- With USB debugging on, `adb` stops answering while the phone is in accessory mode.
- Apple silicon Macs only for now.

## 0.1.2

**Improved**

- The Mac app installs its updates by itself, as soon as no phone is plugged in: no question, no window. Until now a newer version waited for a click in the menu. The first time the menu opens after an update, it names the version that is installed, with a link to what is new.
- While a phone is plugged in, the menu still offers the update to whoever wants it at once, and says that the phone loses its connection for a moment.
- Nothing changes in the Android app: its 0.1.2 only keeps the same number as the Mac's.

**Known issues**

- While Cordon shares, another VPN app on the phone is disconnected: Android runs one at a time.
- `ping` does not answer through the cable.
- With USB debugging on, `adb` stops answering while the phone is in accessory mode.
- Apple silicon Macs only for now.

## 0.1.1

**Improved**

- Sharing shows at a glance on the phone: the cable turns green, with beads that travel along it, and the dot next to the state no longer fades out. In the dark theme the green was close to invisible.
- A new look: ink, and one green kept for the cable when it carries the connection. The icons of both apps follow.
- On the About screen, each line that opens something ends with a mark that says where it leads.

**Known issues**

- While Cordon shares, another VPN app on the phone is disconnected: Android runs one at a time.
- `ping` does not answer through the cable.
- With USB debugging on, `adb` stops answering while the phone is in accessory mode.
- Apple silicon Macs only for now.

## 0.1.0

First version.

**New**

- The phone uses the Mac's Internet connection through the USB-C cable, as soon as it is plugged in. USB debugging stays off, and the Mac asks for no administrator rights.
- The Mac asks once per phone before it shares. The phone asks once before it accepts.
- Unplug the cable and the phone is back on its own network at once. If the Mac sleeps or Cordon quits, within 6 seconds.
- Stop from the phone in three places: the notification, the app, and a tile in Quick Settings. A switch per phone in the Mac's menu.
- If sharing does not start, the Mac's menu says so and offers to try again.
- The Mac app updates itself. The Android app, which cannot go online, is updated by Obtainium.

**Known issues**

- While Cordon shares, another VPN app on the phone is disconnected: Android runs one at a time.
- `ping` does not answer through the cable.
- With USB debugging on, `adb` stops answering while the phone is in accessory mode.
- Apple silicon Macs only for now.
