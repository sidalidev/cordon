#!/usr/bin/env bash
# End to end on an Android emulator: the debug app, the core, and real traffic through the tunnel.
#
# The emulator has no USB port, so the app reaches the core over TCP (the "test cable": TestCable.kt
# in the debug build, `cordon test-listen` on this computer). Everything else is the real thing:
# the frames, the tunnel on Android, the relay, name lookups, IPv4 and IPv6.
#
#   tools/e2e.sh                 with an emulator already running
#   tools/e2e.sh --avd NAME      starts that emulator without a window, read-only, and stops it after
#
# Needs: cargo, a JDK 21 in JAVA_HOME, the Android SDK (ANDROID_HOME, or ~/Library/Android/sdk).
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
adb="$sdk/platform-tools/adb"
port=31999
avd=""
[ "${1:-}" = "--avd" ] && avd="${2:?--avd needs a name}"

work=$(mktemp -d)
pids=()
cleanup() {
  # An emulator that was already running is left as it usually is: Wi-Fi and mobile data on.
  if [ -n "${serial:-}" ]; then
    "$adb" -s "$serial" shell svc wifi enable >/dev/null 2>&1 || true
    "$adb" -s "$serial" shell svc data enable >/dev/null 2>&1 || true
    "$adb" -s "$serial" reverse --remove "tcp:$port" >/dev/null 2>&1 || true
  fi
  for pid in "${pids[@]:-}"; do kill "$pid" 2>/dev/null || true; done
  rm -rf "$work"
}
trap cleanup EXIT

echo "Building the core and the debug app"
cargo build --quiet --manifest-path core/Cargo.toml
(cd android && ./gradlew -q ${GRADLE_FLAGS:-} :app:assembleDebug)

if [ -n "$avd" ]; then
  echo "Starting the emulator $avd"
  "$sdk/emulator/emulator" -avd "$avd" -no-window -no-audio -no-boot-anim -read-only -no-snapshot >"$work/emulator.log" 2>&1 &
  pids+=($!)
fi
serial=$("$adb" devices | awk '/^emulator-[0-9]+[[:space:]]/ {print $1; exit}')
for _ in $(seq 1 90); do
  [ -n "$serial" ] && [ "$("$adb" -s "$serial" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" = "1" ] && break
  sleep 2
  serial=$("$adb" devices | awk '/^emulator-[0-9]+[[:space:]]/ {print $1; exit}')
done
[ -n "$serial" ] || { echo "FAIL: no emulator"; exit 1; }
emu() { "$adb" -s "$serial" "$@"; }

# An emulator that has just started comes up on its mobile network and moves to Wi-Fi a little
# later. Android then closes whatever was opened on the first one, the test cable included, which
# reads as an unplugged cable in the middle of the checks. So it is put on Wi-Fi alone first.
on_wifi() { emu shell ip route get 1.1.1.1 2>/dev/null | grep -q 'dev wlan'; }
emu shell svc wifi enable
emu shell svc data disable
for _ in $(seq 1 45); do on_wifi && break; sleep 2; done
on_wifi || { echo "FAIL: the emulator has no Wi-Fi"; exit 1; }

core/target/debug/cordon test-listen "$port" >"$work/core.log" 2>&1 &
core=$!
pids+=($core)
sleep 1

# A release build left on the emulator is signed with another key: it makes way.
emu install -r android/app/build/outputs/apk/debug/app-debug.apk >/dev/null 2>&1 || {
  emu uninstall dev.sidali.cordon >/dev/null 2>&1 || true
  emu install android/app/build/outputs/apk/debug/app-debug.apk >/dev/null
}
# What a person does once on a phone: answer Android's request.
emu shell appops set dev.sidali.cordon.debug ACTIVATE_VPN allow 2>/dev/null || emu shell appops set dev.sidali.cordon ACTIVATE_VPN allow
emu shell am force-stop dev.sidali.cordon
emu logcat -c
emu shell am start -n dev.sidali.cordon/.MainActivity --ei test_port "$port" >/dev/null

fail=0
check() { if [ "$2" = "ok" ]; then echo "ok    $1"; else echo "FAIL  $1: $2"; fail=1; fi; }
# No answer is an empty line, not the end of this script.
head_of() { emu shell "timeout 12 sh -c '(printf \"HEAD / HTTP/1.0\r\nHost: $2\r\n\r\n\"; sleep 3) | toybox nc $1 80 | head -1'" | tr -d '\r' || true; }

for _ in $(seq 1 15); do grep -q '"state":"sharing"' "$work/core.log" && break; sleep 1; done
grep -q '"state":"sharing"' "$work/core.log" && check "the app and the core agree on sharing" ok || check "the app and the core agree on sharing" "$(grep -v traffic "$work/core.log" | tail -1)"
# The core speaks first; the phone opens its tunnel a moment later.
log=""
for _ in $(seq 1 10); do log=$(emu logcat -d -s Cordon:I); grep -q "state: Sharing" <<<"$log" && break; sleep 1; done
grep -q "state: Sharing" <<<"$log" && check "the tunnel is up on Android" ok || check "the tunnel is up on Android" "no Sharing state in logcat"

line=$(head_of 1.1.1.1 one.one.one.one)
case "$line" in HTTP/1.*) check "TCP to an IPv4 address" ok ;; *) check "TCP to an IPv4 address" "got '$line'" ;; esac
line=$(head_of example.com example.com)
case "$line" in HTTP/1.*) check "a name lookup, then TCP" ok ;; *) check "a name lookup, then TCP" "got '$line'" ;; esac
if curl -g -6 -s -m 4 -o /dev/null "http://[2606:4700:4700::1111]/" 2>/dev/null; then
  line=$(head_of 2606:4700:4700::1111 one.one.one.one)
  case "$line" in HTTP/1.*) check "TCP to an IPv6 address" ok ;; *) check "TCP to an IPv6 address" "got '$line'" ;; esac
else
  echo "skip  TCP to an IPv6 address: this computer has no IPv6"
fi
# The site sends the 5 MB and, as the phone is slow to hang up, drops the connection a moment
# later. The cable is slower than the computer's own connection, so the end of the answer is
# still on its way when that happens: it must arrive all the same. Three times, since whether it
# shows depends on which of the two is ahead.
short=""
for _ in 1 2 3; do
  bytes=$(emu shell "timeout 40 sh -c '(printf \"GET /__down?bytes=5000000 HTTP/1.0\r\nHost: speed.cloudflare.com\r\n\r\n\"; sleep 12) | toybox nc speed.cloudflare.com 80 | head -c 5000200 | wc -c'" | tr -d '\r ')
  [ "${bytes:-0}" -ge 5000000 ] || short="$short ${bytes:-0}"
done
[ -z "$short" ] && check "5 MB downloads arrive whole, three times" ok || check "5 MB downloads arrive whole, three times" "got$short bytes"

# The computer's side forgets the session, as its program does when it is restarted with the cable
# still plugged in. The phone still has its tunnel: it must find out, and start over.
sessions() { grep -c '"state":"sharing"' "$work/core.log" || true; }
received() { grep '"event":"traffic"' "$work/core.log" | tail -1 | sed -E 's/.*"down":([0-9]+).*/\1/'; }
before=$(sessions)
kill -USR1 "$core"
for _ in $(seq 1 20); do
  [ "$(sessions)" -gt "$before" ] && break
  emu shell "toybox nc -w 1 1.1.1.1 80 </dev/null >/dev/null 2>&1" || true
  sleep 1
done
[ "$(sessions)" -gt "$before" ] && check "the phone starts over when the computer forgot the session" ok || check "the phone starts over when the computer forgot the session" "no new session"
for _ in $(seq 1 10); do [ "$(emu logcat -d -s Cordon:I | grep -c 'state: Sharing')" -ge 2 ] && break; sleep 1; done
# Android takes a moment to send the apps through a tunnel that has just come back. Until then
# they use the phone's own network, which on an emulator reaches the Internet too.
sleep 4
through=$(received)
line=$(head_of 1.1.1.1 one.one.one.one)
sleep 2
case "$line" in
  HTTP/1.*) [ "$(received)" -gt "${through:-0}" ] && check "and its traffic goes through the cable again" ok || check "and its traffic goes through the cable again" "the answer came another way" ;;
  *) check "and its traffic goes through the cable again" "got '$line'" ;;
esac

# Stopping from the phone, as a person does: with a finger. The middle of what is on screen under
# a text or a description, as "x y".
middle_of() {
  emu shell uiautomator dump /sdcard/cordon-screen.xml >/dev/null 2>&1 || true
  emu shell cat /sdcard/cordon-screen.xml 2>/dev/null | tr '<' '\n' | grep -E "(text|content-desc)=\"$1\"" | head -1 \
    | sed -E 's/.*bounds="\[([0-9]+),([0-9]+)\]\[([0-9]+),([0-9]+)\]".*/\1 \2 \3 \4/' | awk 'NF == 4 { print int(($1 + $3) / 2), int(($2 + $4) / 2) }'
}
stops() { emu logcat -d -s Cordon:I | grep -c 'stop: Off' || true; }
left() { grep -c '"state":"gone"' "$work/core.log" || true; }
stopped_by() {
  local before at
  before=$(stops)
  at=$(middle_of "$2" || true)
  [ -n "$at" ] || { check "$1" "nothing on screen reads '$2'"; return; }
  # shellcheck disable=SC2086
  emu shell input tap $at
  for _ in $(seq 1 10); do [ "$(stops)" -gt "$before" ] && break; sleep 1; done
  [ "$(stops)" -gt "$before" ] && check "$1" ok || check "$1" "still sharing"
}

emu shell am start -n dev.sidali.cordon/.MainActivity >/dev/null
sleep 2
gone=$(left)
stopped_by "Stop in the app ends the sharing" "Stop"
for _ in $(seq 1 20); do [ "$(left)" -gt "$gone" ] && break; sleep 1; done
[ "$(left)" -gt "$gone" ] && check "and the computer sees the phone leave" ok || check "and the computer sees the phone leave" "no gone event"

# The same from Quick Settings, with sharing started again first.
before=$(sessions)
emu shell am start -n dev.sidali.cordon/.MainActivity --ei test_port "$port" >/dev/null
for _ in $(seq 1 15); do [ "$(sessions)" -gt "$before" ] && break; sleep 1; done
emu shell cmd statusbar add-tile dev.sidali.cordon/dev.sidali.cordon.ShareTile >/dev/null 2>&1 || true
emu shell cmd statusbar expand-settings >/dev/null 2>&1 || true
sleep 3
[ "$(sessions)" -gt "$before" ] && stopped_by "the tile in Quick Settings stops it too" "Cordon(, [A-Za-z ]+)?" || check "the tile in Quick Settings stops it too" "sharing did not start again"
emu shell cmd statusbar collapse >/dev/null 2>&1 || true

# A cable that fails one way only: what the phone sends is refused while what the computer sends
# still arrives. The app must not wait on such a cable for ever: it lets go of it, takes it again
# and asks for a new tunnel.
taken() { emu logcat -d -s Cordon:I | grep -c 'taking it again' || true; }
before=$(sessions)
emu shell am start -n dev.sidali.cordon/.MainActivity --ei test_port "$port" --ei test_refuse 5 >/dev/null
for _ in $(seq 1 15); do [ "$(sessions)" -gt "$before" ] && break; sleep 1; done
first=$(sessions)
for _ in $(seq 1 45); do
  [ "$(taken)" -ge 1 ] && [ "$(sessions)" -gt "$first" ] && break
  emu shell "toybox nc -w 1 1.1.1.1 80 </dev/null >/dev/null 2>&1" || true
  sleep 1
done
if [ "$first" -gt "$before" ] && [ "$(taken)" -ge 1 ] && [ "$(sessions)" -gt "$first" ]; then
  check "a cable that fails one way is taken again, and sharing comes back" ok
else
  check "a cable that fails one way is taken again, and sharing comes back" "taken again $(taken) times, $(sessions) sessions (was $before, then $first)"
fi
sleep 4
through=$(received)
line=$(head_of 1.1.1.1 one.one.one.one)
sleep 2
case "$line" in
  HTTP/1.*) [ "$(received)" -gt "${through:-0}" ] && check "and traffic goes through it" ok || check "and traffic goes through it" "the answer came another way" ;;
  *) check "and traffic goes through it" "got '$line'" ;;
esac

emu shell am force-stop dev.sidali.cordon

# A phone with neither Wi-Fi nor mobile data, which is what the cable is for. The emulator's own
# network carried the test cable until now, so the cable moves to adb itself, which needs neither.
# What Android tells apps about the network is printed (Probe.kt): this app goes through the
# tunnel like any other, and is told what they are told.
told() {
  emu shell am broadcast -n dev.sidali.cordon/.Probe >/dev/null
  sleep 1
  emu logcat -d -s Cordon:I | sed -n 's/.*probe: //p' | tail -1
}
emu reverse "tcp:$port" "tcp:$port" >/dev/null
emu shell svc wifi disable
for _ in $(seq 1 20); do emu shell dumpsys connectivity | grep -q 'Active default network: none' && break; sleep 1; done
if emu shell dumpsys connectivity | grep -q 'Active default network: none'; then
  # An app that listens to Android's announcements, as many do, and asks the old way when one comes
  # (Probe.kt). It lives in Cordon's process, which also hears the scout tunnel: only the last
  # announcement counts.
  emu logcat -c
  emu shell am broadcast -n dev.sidali.cordon/.Probe --ez watch true >/dev/null
  sleep 1
  heard() { emu logcat -d -s Cordon:I | sed -n 's/.*heard: //p' | tail -1; }
  births() { emu logcat -d -s Cordon:I | grep -c 'the tunnel was born carried by itself' || true; }
  before=$(sessions)
  emu shell am start -n dev.sidali.cordon/.MainActivity --ei test_port "$port" --es test_host 127.0.0.1 >/dev/null
  for _ in $(seq 1 20); do [ "$(sessions)" -gt "$before" ] && break; sleep 1; done
  sleep 4
  through=$(received)
  line=$(head_of 1.1.1.1 one.one.one.one)
  sleep 2
  case "$line" in
    HTTP/1.*) [ "$(received)" -gt "${through:-0}" ] && check "a phone with neither Wi-Fi nor mobile data uses the computer's Internet" ok || check "a phone with neither Wi-Fi nor mobile data uses the computer's Internet" "the answer came another way" ;;
    *) check "a phone with neither Wi-Fi nor mobile data uses the computer's Internet" "got '$line'" ;;
  esac
  line=$(head_of example.com example.com)
  case "$line" in HTTP/1.*) check "and looks names up through it" ok ;; *) check "and looks names up through it" "got '$line'" ;; esac
  [ "$(births)" -ge 1 ] && check "with no network of its own, the tunnel is born declared as the network" ok || check "with no network of its own, the tunnel is born declared as the network" "$(emu logcat -d -s Cordon:I | grep -E 'tunnel|scout' | tail -1)"
  now=$(heard)
  [ "$now" = "VPN connected=true" ] && check "an app that listens is told the phone is online when the tunnel comes up" ok || check "an app that listens is told the phone is online when the tunnel comes up" "it heard '$now'"
  now=$(told)
  case "$now" in "old way: VPN connected=true"*) check "an app that asks the old way is told the phone is online" ok ;; *) check "an app that asks the old way is told the phone is online" "told '$now'" ;; esac
  echo "note  Android tells apps, with the cable alone: $now"

  # Mobile data turned on while the cable shares: Android then has a network of the phone's own
  # to tell apps about, and the traffic must stay on the cable.
  emu shell svc data enable
  for _ in $(seq 1 30); do emu shell dumpsys connectivity | grep -q 'Active default network: [0-9]' && break; sleep 1; done
  sleep 4
  echo "note  Android tells apps, with mobile data on too: $(told)"
  through=$(received)
  line=$(head_of 1.1.1.1 one.one.one.one)
  sleep 2
  case "$line" in
    HTTP/1.*) [ "$(received)" -gt "${through:-0}" ] && check "with mobile data turned on, the traffic stays on the cable" ok || check "with mobile data turned on, the traffic stays on the cable" "the answer came another way" ;;
    *) check "with mobile data turned on, the traffic stays on the cable" "got '$line'" ;;
  esac

  # Airplane mode turned on while the cable shares: the phone loses its own network, apps are told
  # it has none, and the tunnel is born again so that they hear it is online.
  was=$(births)
  before=$(sessions)
  emu shell svc data disable
  for _ in $(seq 1 30); do [ "$(births)" -gt "$was" ] && break; sleep 1; done
  sleep 3
  [ "$(births)" -gt "$was" ] && check "when the phone loses its own network, the tunnel is born again, declared" ok || check "when the phone loses its own network, the tunnel is born again, declared" "$(emu logcat -d -s Cordon:I | grep -E 'tunnel|network' | tail -1)"
  now=$(heard)
  [ "$now" = "VPN connected=true" ] && check "and an app that listens is told the phone is still online" ok || check "and an app that listens is told the phone is still online" "it heard '$now'"
  through=$(received)
  line=$(head_of 1.1.1.1 one.one.one.one)
  sleep 2
  case "$line" in
    HTTP/1.*) [ "$(received)" -gt "${through:-0}" ] && check "and the traffic goes through the cable" ok || check "and the traffic goes through the cable" "the answer came another way" ;;
    *) check "and the traffic goes through the cable" "got '$line'" ;;
  esac
  emu shell am force-stop dev.sidali.cordon
else
  check "a phone with neither Wi-Fi nor mobile data uses the computer's Internet" "the emulator kept a network of its own"
fi

if [ "$fail" != 0 ]; then
  echo "--- what the core said"
  grep -v '"event":"traffic"' "$work/core.log" | tail -8 || true
  echo "--- what the app said"
  emu logcat -d -s Cordon:I AndroidRuntime:E | tail -12 || true
fi
# To look into a failure: CORDON_E2E_KEEP=<folder> keeps what the core printed and the phone's log.
if [ -n "${CORDON_E2E_KEEP:-}" ]; then
  mkdir -p "$CORDON_E2E_KEEP"
  cp "$work/core.log" "$CORDON_E2E_KEEP/core.log"
  emu logcat -d -v threadtime >"$CORDON_E2E_KEEP/logcat.txt" 2>/dev/null || true
fi
[ "$fail" = 0 ] && echo "End to end: all checks passed" || echo "End to end: FAILED"
exit "$fail"
