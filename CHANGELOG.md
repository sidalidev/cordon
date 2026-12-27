# Changelog

What changed for the people who use Cordon. The technical history is in the commits.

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
