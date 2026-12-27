#!/usr/bin/env bash
# Prepares a release of Cordon (docs/UPDATES.md), without sending anything anywhere:
#
#   tools/release.sh
#
# 1. Versions agree (core/Cargo.toml, Android versionName/versionCode, Mac MARKETING_VERSION/
#    CURRENT_PROJECT_VERSION), CHANGELOG.md has the section when the file exists, tests pass (core,
#    the update checks of the Mac app, the manifest tool, Android JVM).
# 2. Android: signed release APK (keystore in ~/.cordon), one signer, the certificate of
#    SECURITY.md, package and version checked with aapt2, no Internet permission, and the
#    repository checks when .github/checks.sh is there.
# 3. Mac: Release build signed ad hoc, with the update installer inside and none of the test
#    overrides of Debug builds, zipped with ditto, and unpacked again as the installer will and
#    as a person may.
# 4. update.json: SHA-256 and size of the zip, its Ed25519 signature and the one of the release
#    (the zip and the code directory hashes of the Mac app, per architecture; key
#    ~/.cordon/update-ed25519.pem, never in the repository), checked against the public key the
#    Mac app carries (Update.publicKey).
#
# Everything lands in build/release/<version>/: cordon-<v>.apk, cordon-mac-<v>.zip, their .sha256
# files, update.json and notes.md. Then tools/publish.sh puts them on GitHub.
#
# Environment: CORDON_JAVA_HOME (default: the JDK of Android Studio; Homebrew's JDK breaks
# Gradle), ANDROID_HOME (default ~/Library/Android/sdk).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAVA_HOME="${CORDON_JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
# Where GitHub serves the files of a release: the address compiled in the Mac app (Update.repository).
BASE_URL="https://github.com/sidalidev/cordon/releases/download"
KEYS="$HOME/.cordon"
UPDATE_KEY="$KEYS/update-ed25519.pem"
PINNED_CERT="3fc45200adb30240d8d98c14708937cec27d6c4dda003ef791d2eb6982d53bf4"

fail() { echo "Error: $*" >&2; exit 1; }
step() { echo "==> $*"; }
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Contents/Info.plist" 2> /dev/null || true; }

[ -x "$JAVA_HOME/bin/java" ] || fail "no JDK at $JAVA_HOME (set CORDON_JAVA_HOME)"
BUILD_TOOLS="$(ls -d "$ANDROID_HOME"/build-tools/* 2>/dev/null | sort -V | tail -1)"
APKSIGNER="$BUILD_TOOLS/apksigner"
AAPT2="$BUILD_TOOLS/aapt2"
[ -x "$APKSIGNER" ] && [ -x "$AAPT2" ] || fail "apksigner or aapt2 not found in $ANDROID_HOME/build-tools"
[ -f "$KEYS/keystore.properties" ] || fail "$KEYS/keystore.properties missing: the APK would not be signed"
[ -f "$UPDATE_KEY" ] || fail "$UPDATE_KEY missing: the Mac zip cannot be signed"
[ "$(stat -f %Lp "$UPDATE_KEY")" = 600 ] || fail "$UPDATE_KEY must be readable by you only (chmod 600)"
for tool in node cargo swift xcodebuild; do
  command -v "$tool" > /dev/null || fail "$tool not found"
done
[ -z "$(git -C "$ROOT" --no-optional-locks status --porcelain)" ] || echo "    warning: uncommitted changes, this build is not from a commit"

step "Versions"
VERSION="$(sed -nE 's/^[[:space:]]*versionName = "([^"]+)".*/\1/p' "$ROOT/android/app/build.gradle.kts")"
CODE="$(sed -nE 's/^[[:space:]]*versionCode = ([0-9]+).*/\1/p' "$ROOT/android/app/build.gradle.kts")"
MAC_VERSION="$(sed -nE 's/^[[:space:]]*MARKETING_VERSION: "([^"]+)".*/\1/p' "$ROOT/mac/project.yml" | head -1)"
MAC_BUILD="$(sed -nE 's/^[[:space:]]*CURRENT_PROJECT_VERSION: "([^"]+)".*/\1/p' "$ROOT/mac/project.yml" | head -1)"
CORE_VERSION="$(sed -nE 's/^version = "([^"]+)".*/\1/p' "$ROOT/core/Cargo.toml" | head -1)"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "unexpected versionName: $VERSION"
[[ "$CODE" =~ ^[0-9]+$ ]] || fail "unexpected versionCode: $CODE"
[ "$VERSION" = "$MAC_VERSION" ] && [ "$VERSION" = "$CORE_VERSION" ] || fail "versions differ: android $VERSION, mac $MAC_VERSION, core $CORE_VERSION"
[ "$CODE" = "$MAC_BUILD" ] || fail "Android versionCode $CODE and Mac CURRENT_PROJECT_VERSION $MAC_BUILD differ"
echo "    Cordon $VERSION ($CODE)"

OUT="$ROOT/build/release/$VERSION"
rm -rf "$OUT" && mkdir -p "$OUT"
if [ -f "$ROOT/CHANGELOG.md" ]; then
  awk -v v="$VERSION" '/^## /{inside = ($0 == "## " v || index($0, "## " v " ") == 1)} inside' "$ROOT/CHANGELOG.md" | tail -n +2 > "$OUT/notes.md"
  grep -q '[^[:space:]]' "$OUT/notes.md" || fail "CHANGELOG.md has no section for $VERSION"
else
  : > "$OUT/notes.md"
fi

step "Tests: core, the Mac app's update checks, the manifest tool, Android"
(cd "$ROOT/core" && cargo test > "$OUT/core-tests.log" 2>&1) || fail "core tests failed (see $OUT/core-tests.log)"
(cd "$ROOT/mac/CordonUpdate" && swift test > "$OUT/swift-tests.log" 2>&1) || fail "swift tests failed (see $OUT/swift-tests.log)"
node --test "$ROOT/tools/update-manifest.test.mjs" > "$OUT/tool-tests.log" 2>&1 || fail "manifest tool tests failed (see $OUT/tool-tests.log)"
(cd "$ROOT/android" && ./gradlew -q :app:testDebugUnitTest) || fail "Android tests failed"

step "Android: signed release APK"
(cd "$ROOT/android" && ./gradlew -q :app:assembleRelease)
RAW="$ROOT/android/app/build/outputs/apk/release/app-release.apk"
[ -f "$RAW" ] || fail "release APK not found: $RAW"
BADGING="$("$AAPT2" dump badging "$RAW" | sed -n '1p')"
[ "$(sed -E "s/.*package: name='([^']+)'.*/\1/" <<< "$BADGING")" = "dev.sidali.cordon" ] || fail "unexpected package"
[ "$(sed -E "s/.*versionCode='([0-9]+)'.*/\1/" <<< "$BADGING")" = "$CODE" ] || fail "APK versionCode differs"
[ "$(sed -E "s/.*versionName='([^']+)'.*/\1/" <<< "$BADGING")" = "$VERSION" ] || fail "APK versionName differs"
# The app cannot go online, which is why it does not update itself: Obtainium brings its updates.
[ "$("$AAPT2" dump permissions "$RAW" | grep -c 'android\.permission\.INTERNET' || true)" = 0 ] || fail "the APK asks for the Internet permission"
CERTS="$("$APKSIGNER" verify --print-certs "$RAW" 2> /dev/null)" || fail "invalid APK signature"
[ "$(grep -c '^Signer #[0-9]* certificate SHA-256 digest:' <<< "$CERTS" || true)" = 1 ] || fail "one signer expected"
CERT="$(sed -nE 's/^Signer #1 certificate SHA-256 digest: ([0-9a-f]{64})$/\1/p' <<< "$CERTS")"
[ "$CERT" = "$PINNED_CERT" ] || fail "the APK is not signed with the release key of SECURITY.md ($CERT)"
APK="$OUT/cordon-$VERSION.apk"
cp "$RAW" "$APK"

if [ -f "$ROOT/.github/checks.sh" ]; then
  step "Repository checks"
  bash "$ROOT/.github/checks.sh"
fi

step "Mac: Release build, signed ad hoc"
(cd "$ROOT/mac" && ./build.sh)
APP="$ROOT/mac/build/Cordon.app"
SERVICE="$APP/Contents/XPCServices/CordonUpdater.xpc"
[ "$(plist "$APP" CFBundleIdentifier)" = "dev.sidali.cordon" ] || fail "not the Release app"
[ "$(plist "$APP" CFBundleShortVersionString)" = "$VERSION" ] || fail "Mac version differs"
[ "$(plist "$APP" CFBundleVersion)" = "$CODE" ] || fail "Mac build differs"
[ -d "$SERVICE" ] || fail "the update installer is missing from the app"
codesign --verify --deep --strict "$APP" || fail "invalid code signature"
# What Debug builds have for mac/tools/e2e-update.sh (a test key and a local manifest named in the
# Info.plist, launch arguments) must not exist in what is published.
[ -z "$(plist "$APP" CordonUpdateTest)" ] || fail "the app's Info.plist names a test key"
for binary in "$APP/Contents/MacOS/Cordon" "$SERVICE/Contents/MacOS/CordonUpdater"; do
  [ "$(strings -a "$binary" | grep -cE 'CordonUpdateTest|debug-update|debug-play|debug-menu|debug-events|debug-phone|Test phone' || true)" = 0 ] || fail "a test override is compiled in $(basename "$binary")"
done
ZIP="$OUT/cordon-mac-$VERSION.zip"
# Without extended attributes (macOS puts one on every file it builds): ditto would store them as
# "._" entries, which plain unzip leaves as files inside the app, where they break its signature.
(cd "$(dirname "$APP")" && ditto -c -k --keepParent --norsrc --noextattr Cordon.app "$ZIP")
CDHASH="$(codesign -dvvv "$APP" 2>&1 | sed -n 's/^CDHash=//p')"
# One code directory hash per architecture: the installer accepts only these.
CDHASHES=""
for arch in $(lipo -archs "$APP/Contents/MacOS/Cordon"); do
  h="$(codesign -dvvv --arch "$arch" "$APP" 2>&1 | sed -n 's/^CDHash=//p')"
  [[ "$h" =~ ^[0-9a-f]{40}$ ]] || fail "no code directory hash for $arch"
  CDHASHES="${CDHASHES:+$CDHASHES,}$h"
done
# Unpacked the way the installer does it (ditto), and the way a person may (unzip), the app must
# still be the one that was signed.
UNPACKED="$(mktemp -d)"
mkdir "$UNPACKED/ditto" "$UNPACKED/unzip"
ditto -x -k "$ZIP" "$UNPACKED/ditto"
unzip -q "$ZIP" -d "$UNPACKED/unzip"
for way in ditto unzip; do
  [ "$(ls -A "$UNPACKED/$way")" = "Cordon.app" ] && codesign --verify --deep --strict "$UNPACKED/$way/Cordon.app" \
    && [ "$(codesign -dvvv "$UNPACKED/$way/Cordon.app" 2>&1 | sed -n 's/^CDHash=//p')" = "$CDHASH" ] || fail "the zip does not unpack to the signed app (with $way)"
done
rm -rf "$UNPACKED"

step "update.json (zip signed with the update key)"
PUBLIC="$(sed -nE 's/.*public static let publicKey = "([^"]+)".*/\1/p' "$ROOT/mac/CordonUpdate/Sources/CordonUpdate/Update.swift")"
node "$ROOT/tools/update-manifest.mjs" --version "$VERSION" --base "$BASE_URL" --out "$OUT" --notes "$OUT/notes.md" \
  --zip "$ZIP" --mac-build "$CODE" --min-macos "$(plist "$APP" LSMinimumSystemVersion)" --cdhashes "$CDHASHES" \
  --key "$UPDATE_KEY" --public-key "$PUBLIC"
(cd "$OUT" && shasum -a 256 "cordon-$VERSION.apk" > "cordon-$VERSION.apk.sha256" \
  && shasum -a 256 "cordon-mac-$VERSION.zip" > "cordon-mac-$VERSION.zip.sha256")
rm -f "$OUT"/*-tests.log

echo
echo "Ready in $OUT:"
ls -1 "$OUT" | sed 's/^/    /'
echo "    APK certificate  $CERT"
echo "    Mac cdhash       $CDHASH (all architectures: $CDHASHES)"
echo "Next: tools/publish.sh $VERSION   (GitHub release)"
