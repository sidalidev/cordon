# Changelog

What changed for the people who use Cordon. The technical history is in the commits.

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
