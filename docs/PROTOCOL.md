# Cordon protocol, version 1

How a computer gives its Internet connection to an Android phone through the USB cable. Two programs speak it: the core on the computer (`core/`, used by the Mac app and the command line) and the Android app (`android/`).

Nothing here is secret or encrypted: the cable is the only link, and what travels on it is the phone's own traffic, as on any network the phone joins.

## 1. Reaching the app: accessory mode

Android phones accept a few vendor requests on USB, whatever their settings, as long as the port carries data (Android Open Accessory). The computer uses them to ask the phone to come back as an "accessory" that the Cordon app handles. USB debugging is not needed and stays off.

Requests, all of type vendor, to the device:

| Request | Direction | What |
|---|---|---|
| 51 | in, 2 bytes | The accessory protocol the phone speaks, little endian. 0 or an error: not an Android phone. |
| 52 | out, index 0 to 5 | One identity string, UTF-8, ending with a zero byte. |
| 53 | out, no data | Start: the phone leaves the bus and returns in accessory mode. |

The identity the computer gives:

| Index | Field | Value |
|---|---|---|
| 0 | manufacturer | `sidali.dev` |
| 1 | model | `Cordon` |
| 2 | description | `Internet from your computer, through the cable` |
| 3 | version | `1` |
| 4 | address | `https://github.com/sidalidev/cordon` |
| 5 | serial | empty |

The phone comes back a second or two later with vendor id `18d1` and a product id from `2d00` to `2d05` (`2d01` when USB debugging is on). Its first interface is the accessory: two bulk endpoints, one each way.

On the phone, Android looks for an app whose accessory filter matches manufacturer, model and version (`android/app/src/main/res/xml/accessory_filter.xml`). The first time, it asks whether to open Cordon for this accessory, and offers to always do so. With no such app installed, it shows the description and the address instead. When the app is opened by hand while the cable is already plugged in, it asks Android for the accessory itself.

Rules on the computer:

- Only devices whose USB vendor is a phone maker are sent request 51 (the list is in `core/src/aoa.rs`), so keyboards and drives never get a request they do not know. Phone makers sell keyboards and mice too, under the same vendor: what a device says it is tells them apart before anything is sent to it. A hub, and a device with the kind of interface keyboards and mice have (HID), are not phones.
- Requests 52 and 53 are only sent to a phone the user said yes to. A phone that is not allowed is told nothing.
- A phone that does not take the request, or does not come back as an accessory within 8 seconds, is asked again 2 seconds later. After three attempts in 30 seconds it is left alone until the user asks: a phone that keeps leaving accessory mode is not asked for ever.
- A phone in accessory mode whose pipe closes while it is still plugged in gets its pipe opened again: after 1 second, then 2, 4, 8, 15, and every 30 seconds from then on, for as long as it is plugged in. Opening the pipe sends the phone nothing it has to act on, so this never stops. The waits start short again once the phone has shared.
- A phone is told apart from another by a hash of its serial number. The serial number itself is not kept.

The version in the identity is the protocol version. A computer that speaks another version presents another one, and an app that does not know it is not opened.

## 2. Frames

The pipe carries **transfers**: what one USB bulk transfer holds, 16 384 bytes at most, because that is what one read returns on Android.

A transfer is a sequence of **frames**. A frame is a length on 2 bytes, big endian, followed by that many bytes, the payload. The largest payload is 16 000 bytes. A length of zero is padding.

The first byte of a payload says what it is:

| First byte | Payload |
|---|---|
| `4x` or `6x` | An IP packet, version 4 or 6, whole. |
| `01` | HELLO, followed by JSON. |
| `02` | BYE. |
| `03` | PING. |
| `04` | AGAIN, from the computer only. |

Anything else is ignored.

Two rules keep both ends in step with no resynchronisation:

1. **A transfer holds whole frames.** A frame never continues in the next transfer. A receiver that meets a length that does not fit in what is left of the transfer drops the rest of that transfer.
2. **A transfer never ends on a full USB packet.** A transfer whose length is a multiple of 512 gets a padding frame (two zero bytes). The phone's read only returns when a short packet arrives, and Android reports a zero-length packet to the app as the end of the stream.

The computer's first transfer on a pipe is an empty one, a single padding frame. Its program may have been stopped in the middle of a transfer the last time, which the phone is still reading: the empty transfer ends that one, so that the next is read on its own.

The computer fills its transfers: the phone's driver takes one transfer at a time, and a full one costs the cable barely more than a nearly empty one. A transfer that is not full only leaves when no other is on its way; full ones may queue, four at most.

## 3. The session

The app speaks first, as soon as it has the pipe.

**HELLO from the phone**: `01` then `{"v":1,"mtu":10000,"app":"0.1.0"}`.

- `v`: the protocol version.
- `mtu`: the largest packet the phone takes in its tunnel.
- `app`: the version of the app, shown on the computer.

**HELLO from the computer**, in answer: `01` then `{"v":1,"mtu":8188,"ipv6":false,"core":"0.1.0"}`.

- `mtu`: the packet size to use, at most the phone's. The computer asks for 8188: two full packets fill one transfer exactly.
- `ipv6`: whether the computer can reach the IPv6 Internet.
- `core`: the version of the core.

Unknown fields are ignored. A HELLO with another `v` is not answered.

The phone opens its tunnel when the answer arrives, and from then on IP packets flow both ways. While it has no tunnel, the phone sends HELLO again every 6 seconds. A new HELLO starts a new session on the computer: the connections of the previous one are closed.

**PING**: each side sends it when it has sent nothing for 2 seconds.

**Silence**: a side that has received nothing for 6 seconds considers the other one gone. The phone drops its tunnel, which puts it back on its own network, keeps the pipe open and goes back to sending HELLO. The computer closes the session and its connections. This is what happens when the computer sleeps, when its app quits without a word, or when the cable fails without the system noticing.

**AGAIN**, from the computer: it has no session with this phone, which is to drop its tunnel and send HELLO at once. The computer sends it when it opens the pipe, and when an IP packet arrives outside a session, once a second at most. This is what puts things right when the computer's program is restarted with the cable still plugged in: it comes back faster than the 6 seconds of silence, the phone keeps hearing PING, and without AGAIN it would keep a tunnel that leads nowhere. A phone without a tunnel that sent HELLO less than a second ago ignores AGAIN: the answer is on its way. Otherwise AGAIN also ends the wait that follows the computer's BYE, so a computer whose program quit and came back, after an update for instance, shares again at once.

**BYE**:

- From the computer: drop the tunnel now. Sent when the user stops sharing with this phone or quits the app. The computer does not answer a HELLO after its BYE; the phone waits 6 seconds before it asks again.
- From the phone: the user tapped Stop. The computer closes the session.

Unplugging needs no message: both sides see the pipe close.

A pipe that fails while the cable is still plugged in is not the end either. On the computer it is opened again (section 1). On the phone, a transfer the pipe refuses is lost, like a packet on any network, and the pipe is given a second; after five in a row, or when reading fails, the app closes the pipe and opens it again, trying for as long as the cable is plugged in. Opening it again starts a new session.

## 4. The tunnel

On the phone, the tunnel is a `VpnService` interface:

| | IPv4 | IPv6, when `ipv6` is true |
|---|---|---|
| Phone | `10.111.222.2/32` | `fd00:c0d0::2/128` |
| Route | `0.0.0.0/0` | `::/0` |
| Name server | `10.111.222.1` | `fd00:c0d0::1` |

When `ipv6` is false, no IPv6 address or route is set, and Android refuses IPv6 for as long as the tunnel is up: apps fall back to IPv4 at once, and nothing leaves through the phone's own network.

While the phone has no network of its own (airplane mode, or neither Wi-Fi nor mobile data), the app declares the tunnel as carried by itself (`setUnderlyingNetworks`). Android then tells apps that ask whether the phone is online that it is, the old way of asking included. Apps ask when Android announces a network, so the declaration is made from the tunnel's birth: just before building it, the app builds a scout tunnel at `10.111.222.3/32`, with no route and only Cordon itself inside, which shows the number Android gives the next network. The scout is closed as soon as the tunnel is built. If the phone loses its own network while the tunnel is up, the tunnel is built again the same way. With a network of its own, nothing is declared, and Android describes that network as usual.

On the computer, the core runs an IP stack in the program itself and turns what the phone opens into ordinary sockets:

- A **TCP connection** to an address becomes a TCP connection from the computer to that address.
- A **UDP flow** becomes a UDP socket, kept 120 seconds after its last packet.
- A connection is carried each way until that way ends. One side closing leaves the other way open. A destination that drops the connection after its answer, instead of closing it, still has its whole answer handed to the phone first.
- **Name lookups**: TCP or UDP to port 53 of the name server address go to the computer's own resolver, the first `nameserver` of `/etc/resolv.conf` that is not link-local, or Quad9 (`9.9.9.9`) when there is none. So the phone resolves the names the computer resolves. Any other port on that address is refused.
- **Refused destinations**: loopback, the unspecified address, multicast, broadcast, the phone's own tunnel address, and the IPv4 forms of these written as IPv6 (`::ffff:127.0.0.1`). The phone does not reach the services that listen only on the computer itself.
- **Not carried**: ICMP (so `ping` does not answer) and any protocol other than TCP and UDP. They would need raw sockets, so administrator rights.

The phone therefore has the computer's place on the network: the same public address, the same local network, the same VPN if the computer uses one.

Other numbers: an idle TCP connection is kept 2 hours and 4 minutes; a name lookup flow 5 seconds; a connection that the destination does not accept is given up after 15 seconds; 512 KiB may be on their way to the phone per connection.

The core counts the bytes each way while it shares, to show them. Nothing else about the traffic is kept or written anywhere.

## 5. Versions

This is version 1: the `version` string of the accessory identity and `v` in HELLO. A change that an older program would misread takes version 2 in both places. New fields in the HELLO messages do not need a new version.

## 6. The test cable

The Android emulator has no USB port. Debug builds of the app can reach the core over TCP instead (`android/app/src/debug`, `cordon test-listen` on the computer, `tools/e2e.sh`): each transfer is sent as a length on 4 bytes, big endian, followed by its bytes. Everything above the transfers is the same. The released app has neither this code nor the Internet permission it needs.
