#!/usr/bin/env bash
# Builds Cordon.app into mac/build/, signed ad hoc, ready to open with a double click.
#
#   ./build.sh          Release
#   ./build.sh debug    Debug: another app for macOS (dev.sidali.cordon.debug), with its own settings
#
# Anything after that is handed to xcodebuild as build settings. tools/e2e-update.sh builds a
# second version that way: ./build.sh debug MARKETING_VERSION=0.1.1 CURRENT_PROJECT_VERSION=2
#
# Needs Xcode (xcodebuild) and Rust (cargo). XcodeGen is only needed after editing project.yml.
set -euo pipefail
cd "$(dirname "$0")"
config=Release
if [ "${1:-}" = "debug" ]; then
  config=Debug
  shift
fi

# The core, as a static library for each processor this Mac's Rust can target, merged into one.
export MACOSX_DEPLOYMENT_TARGET=14.0
# The compiler writes the paths of the sources into the library, for its error messages. They are
# renamed, so that the app says nothing of the computer it was built on, whoever builds it.
# The sources of the standard library get the name the compiler gives them when they are not
# installed, so that the app is the same whether they are or not. The last rule that matches wins.
core="$(cd ../core && pwd)"
sysroot="$(rustc --print sysroot)"
compiler="$(rustc -vV | sed -n 's/^commit-hash: //p')"
export RUSTFLAGS="${RUSTFLAGS:-} --remap-path-prefix=$core=core --remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=cargo --remap-path-prefix=${RUSTUP_HOME:-$HOME/.rustup}=rustup --remap-path-prefix=$sysroot/lib/rustlib/src/rust=/rustc/$compiler"
libs=()
for target in aarch64-apple-darwin x86_64-apple-darwin; do
  if rustup target list --installed 2>/dev/null | grep -qx "$target"; then
    cargo build --quiet --release --lib --manifest-path ../core/Cargo.toml --target "$target"
    libs+=("../core/target/$target/release/libcordon_core.a")
  fi
done
[ "${#libs[@]}" -gt 0 ] || { echo "no Rust target for macOS is installed (rustup target add aarch64-apple-darwin)"; exit 1; }
mkdir -p ../core/target/mac
lipo -create "${libs[@]}" -output ../core/target/mac/libcordon_core.a

if command -v xcodegen >/dev/null 2>&1 && { [ ! -d Cordon.xcodeproj ] || [ project.yml -nt Cordon.xcodeproj/project.pbxproj ]; }; then
  xcodegen generate --quiet
fi

archs=$(lipo -archs ../core/target/mac/libcordon_core.a)
xcodebuild -project Cordon.xcodeproj -scheme Cordon -configuration "$config" -derivedDataPath build \
  -destination "generic/platform=macOS" \
  CODE_SIGN_IDENTITY=- ARCHS="$archs" ONLY_ACTIVE_ARCH=NO "$@" -quiet build

rm -rf build/Cordon.app
ditto "build/Build/Products/$config/Cordon.app" build/Cordon.app
# The installer of updates travels inside the app (docs/UPDATES.md), and is verified with it.
[ -d build/Cordon.app/Contents/XPCServices/CordonUpdater.xpc ] || { echo "the update installer is missing from the app"; exit 1; }
codesign --verify --deep --strict build/Cordon.app
cdhash=$(codesign -dvvv build/Cordon.app 2>&1 | sed -n 's/^CDHash=//p')
version=$(defaults read "$PWD/build/Cordon.app/Contents/Info" CFBundleShortVersionString)
echo "build/Cordon.app: Cordon $version ($config, $archs), ad hoc signature, code directory hash $cdhash"
