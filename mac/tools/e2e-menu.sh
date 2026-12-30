#!/usr/bin/env bash
# What the menu says in each situation, on this Mac, without a phone.
#
#   mac/tools/e2e-menu.sh
#
# It builds the Debug app and feeds it what the core would report (`Cordon --debug-play`): a phone
# found, asked, waiting, sharing, gone, and the user's yes or no. The menu is printed after each
# step and compared with what is written below. No USB, no network, nothing on screen.
#
# Needs: Xcode, Rust (through build.sh).
set -euo pipefail
export LANG=en_US.UTF-8
cd "$(dirname "$0")/.."
./build.sh debug >/dev/null
app="$PWD/build/Cordon.app/Contents/MacOS/Cordon"

phone() { printf '{"event":"phone","key":"K1","name":"Pixel","state":"%s"%s}\n' "$1" "${2:-}"; }
tablet() { printf '{"event":"phone","key":"K2","name":"Tablet","state":"%s"}\n' "$1"; }
# The top of the menu, down to Open at Login: the rest does not depend on the phones. Numbers are
# written with a point whatever this Mac's region.
top() {
  awk '
    /^cordon: asks / { if (seen) print ""; seen = 1; asked = 1; print; next }
    /^cordon: after / { if (seen && !asked) print ""; seen = 1; asked = 0; print; show = 1; next }
    /^cordon: menu: / {
      sub(/^cordon: menu: /, "  ")
      if ($0 ~ /^  Open at Login/) show = 0
      if (show && $0 != "  ---") print
    }' | sed -E 's/([0-9]),([0-9])/\1.\2/g'
}

got=$({
  echo
  phone found
  echo "yes K1"
  phone asking
  phone waiting
  phone sharing ',"app":"0.1.0"'
  echo '{"event":"traffic","up":34000,"down":1200000}'
  phone found
  phone gone
  phone found
  echo "no K1"
  phone gone
  phone found
  echo "yes K1"
  tablet found
  echo "yes K2"
} | "$app" --debug-play | top)

# Read without a command substitution: bash 3.2 miscounts the apostrophes of a here-document inside one.
IFS= read -r -d '' want <<'WANT' || true
cordon: after nothing
  No phone plugged in (disabled)
  Plug in an Android phone and unlock it (disabled)

cordon: asks about Pixel
cordon: after {"event":"phone","key":"K1","name":"Pixel","state":"found"}
  Pixel is plugged in (disabled)
  Share this Mac's Internet with
  Pixel

cordon: after yes K1
  Sharing with Pixel did not start (disabled)
  Unlock the phone and check the cable (disabled)
  Try Again
  Share this Mac's Internet with
  Pixel (on)

cordon: after {"event":"phone","key":"K1","name":"Pixel","state":"asking"}
  Connecting to Pixel (disabled)
  Share this Mac's Internet with
  Pixel (on)

cordon: after {"event":"phone","key":"K1","name":"Pixel","state":"waiting"}
  Waiting for Cordon on Pixel (disabled)
  Open Cordon on the phone, or install it first (disabled)
  Get Cordon for Android…
  Share this Mac's Internet with
  Pixel (on)

cordon: after {"event":"phone","key":"K1","name":"Pixel","state":"sharing","app":"0.1.0"}
  Sharing with Pixel (disabled)
  Received Zero KB, sent Zero KB (disabled)
  Share this Mac's Internet with
  Pixel (on)

cordon: after {"event":"traffic","up":34000,"down":1200000}
  Sharing with Pixel (disabled)
  Received 1.2 MB, sent 34 KB (disabled)
  Share this Mac's Internet with
  Pixel (on)

cordon: after {"event":"phone","key":"K1","name":"Pixel","state":"found"}
  Sharing with Pixel did not start (disabled)
  Unlock the phone and check the cable (disabled)
  Try Again
  Share this Mac's Internet with
  Pixel (on)

cordon: after {"event":"phone","key":"K1","name":"Pixel","state":"gone"}
  No phone plugged in (disabled)
  Plug in an Android phone and unlock it (disabled)

cordon: after {"event":"phone","key":"K1","name":"Pixel","state":"found"}
  Sharing with Pixel did not start (disabled)
  Unlock the phone and check the cable (disabled)
  Try Again
  Share this Mac's Internet with
  Pixel (on)

cordon: after no K1
  Pixel is plugged in (disabled)
  Share this Mac's Internet with
  Pixel

cordon: after {"event":"phone","key":"K1","name":"Pixel","state":"gone"}
  No phone plugged in (disabled)
  Plug in an Android phone and unlock it (disabled)

cordon: asks about Pixel
cordon: after {"event":"phone","key":"K1","name":"Pixel","state":"found"}
  Pixel is plugged in (disabled)
  Share this Mac's Internet with
  Pixel

cordon: after yes K1
  Sharing with Pixel did not start (disabled)
  Unlock the phone and check the cable (disabled)
  Try Again
  Share this Mac's Internet with
  Pixel (on)

cordon: asks about Tablet
cordon: after {"event":"phone","key":"K2","name":"Tablet","state":"found"}
  Sharing with Pixel did not start (disabled)
  Unlock the phone and check the cable (disabled)
  Try Again
  Share this Mac's Internet with
  Pixel (on)
  Tablet

cordon: after yes K2
  Sharing with 2 phones did not start (disabled)
  Unlock the phone and check the cable (disabled)
  Try Again
  Share this Mac's Internet with
  Pixel (on)
  Tablet (on)
WANT
want=${want%$'\n'}

if [ "$got" = "$want" ]; then
  echo "Menu: every situation reads as expected"
else
  echo "Menu: FAILED"
  diff <(echo "$want") <(echo "$got") || true
  exit 1
fi
