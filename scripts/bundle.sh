#!/bin/zsh
# Builds dist/Sidelight.app.
#
# Signs ad hoc by default. macOS ties permissions to the signature, so an ad-hoc build must be allowed again after every
# rebuild. To avoid that, pass a certificate from your keychain:  SIGN_IDENTITY="Apple Development: …" scripts/bundle.sh
set -euo pipefail
cd "${0:A:h}/.."
config="${CONFIG:-release}"  # CONFIG=debug builds much faster
flags=(-c "$config" --product Sidelight --disable-index-store)
if (( $(sysctl -n hw.memsize) <= 8589934592 )); then flags+=(-j 2); fi
swift build "${flags[@]}"
bin="$(swift build -c "$config" --show-bin-path)/Sidelight"
app="dist/Sidelight.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/Sidelight"
cp scripts/Info.plist "$app/Contents/Info.plist"
codesign --force --options runtime --entitlements scripts/Sidelight.entitlements --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict "$app"
echo "Built $app"
