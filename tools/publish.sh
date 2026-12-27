#!/usr/bin/env bash
# Publishes a release prepared by tools/release.sh (docs/UPDATES.md):
#
#   tools/publish.sh <version>
#
# 1. Creates the GitHub release v<version> with the APK, the zip, their .sha256 files and
#    update.json, notes from CHANGELOG.md. gh uploads the files to a draft and publishes it once
#    they are all there: update.json is never online without the zip it names.
# 2. Checks online that the latest release serves this update.json, and its zip with the right
#    checksum, at the addresses the Mac app asks. It waits for GitHub, which takes a minute or two
#    to send releases/latest/ to a new release.
#
# From then on the Mac apps find the version (releases/latest/download/update.json), and Obtainium
# finds the APK. A version is published once: the apps check a file by its checksum, so a file
# never changes under the same name. To fix a release, publish the next version.
#
# Needs gh, signed in to an account that may publish on the repository, and a committed, pushed tree.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="${1:?usage: tools/publish.sh <version>}"
OUT="$ROOT/build/release/$VERSION"
# The repository the Mac app reads its updates from (Update.repository): not a setting.
REPO="sidalidev/cordon"
RELEASES="https://github.com/$REPO/releases"
APK="cordon-$VERSION.apk"
ZIP="cordon-mac-$VERSION.zip"

fail() { echo "Error: $*" >&2; exit 1; }
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "x.y.z expected, got $VERSION"
for f in "$APK" "$ZIP" "$APK.sha256" "$ZIP.sha256" update.json notes.md; do
  [ -f "$OUT/$f" ] || fail "$OUT/$f missing: run tools/release.sh first"
done
command -v gh > /dev/null || fail "gh not found"
command -v node > /dev/null || fail "node not found"
[ -z "$(git -C "$ROOT" --no-optional-locks status --porcelain)" ] || fail "uncommitted changes: commit and push before publishing"
(cd "$OUT" && shasum -a 256 -c "$APK.sha256" "$ZIP.sha256" > /dev/null) || fail "the files changed since tools/release.sh"
ZIP_SHA="$(cut -d' ' -f1 "$OUT/$ZIP.sha256")"

# update.json must be the one of this zip, at the address GitHub will give it.
field() { node -e 'const m = require(process.argv[1]); console.log(process.argv[2].split(".").reduce((o, k) => o[k], m));' "$OUT/update.json" "$1"; }
[ "$(field version)" = "$VERSION" ] && [ "$(field mac.version)" = "$VERSION" ] || fail "update.json is not the manifest of $VERSION"
[ "$(field mac.sha256)" = "$ZIP_SHA" ] || fail "update.json does not name this zip"
[ "$(field mac.url)" = "$RELEASES/download/v$VERSION/$ZIP" ] || fail "update.json names another address: $(field mac.url)"

echo "==> GitHub release v$VERSION"
if gh release view "v$VERSION" -R "$REPO" > /dev/null 2>&1; then
  fail "v$VERSION is already on GitHub: a published file never changes, publish the next version"
fi
# The tag is put on the commit this tree is at, which must be on GitHub already.
gh release create "v$VERSION" -R "$REPO" --target "$(git -C "$ROOT" rev-parse HEAD)" --latest \
  --title "Cordon $VERSION" --notes-file "$OUT/notes.md" \
  "$OUT/$APK" "$OUT/$APK.sha256" "$OUT/$ZIP" "$OUT/$ZIP.sha256" "$OUT/update.json"

echo "==> Online check"
# GitHub takes a minute or two to send releases/latest/ to a release it has just published.
served=""
for _ in $(seq 30); do
  curl -fsSL -H 'Cache-Control: no-cache' "$RELEASES/latest/download/update.json" | cmp -s - "$OUT/update.json" && served=yes && break
  sleep 10
done
[ -n "$served" ] || fail "five minutes on, the latest release does not serve this update.json: the Mac apps will not see $VERSION"
[ "$(curl -fsSL "$RELEASES/download/v$VERSION/$ZIP" | shasum -a 256 | cut -d' ' -f1)" = "$ZIP_SHA" ] || fail "the zip served online has another checksum"
echo "    $RELEASES/latest/download/update.json and /download/v$VERSION/$ZIP: OK"
gh release view "v$VERSION" -R "$REPO" --json url -q .url
