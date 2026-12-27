# What Cordon will not do

Cordon does one thing: the phone uses the computer's connection through the cable. Each of these was left out on purpose.

- **Sharing the other way.** The phone giving its connection to the computer is USB tethering, and Android already does it.
- **Sharing over Wi-Fi or Bluetooth.** The cable is the point: nothing on the air, nothing to pair, and it ends when you unplug.
- **Looking at the traffic.** No filtering, no ad blocking, no statistics per app or per site, no capture. The computer's app passes packets on and counts bytes.
- **Accounts, telemetry, crash reports.** There is no server to send them to.
- **Choosing which apps go through the cable.** The whole phone does, so there is no doubt about what uses which network.
- **Ping.** Carrying ICMP would need administrator rights on the computer. Cordon asks for none.
- **Root on the phone, or a driver on the computer.** Everything is done with what Android and macOS allow an ordinary app.
- **iPhone.** iOS has no accessory mode that an app like this could use.
- **A store release that needs Google services.** The app works on a phone without them, and is published where such phones get their apps.

Asked for and not ruled out: a Linux app, Windows, an Intel Mac build, an option to keep the phone away from the computer's local network.
