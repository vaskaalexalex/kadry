#!/usr/bin/env bash
# Build the arm64 payload without a distribution identity. iLoader signs at install time.
set -euo pipefail
cd "$(dirname "$0")/.."
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
cargo rustc --locked --release --target aarch64-apple-ios --lib --crate-type staticlib
mkdir -p build
work="$(mktemp -d "$PWD/build/ipa.XXXXXXXX")"
app="$work/Payload/Kadry.app"
mkdir -p "$app"
cp ios/{Info.plist,PrivacyInfo.xcprivacy,Icon60@2x.png} "$app/"
cp web/assets/apple-touch-icon.png "$app/Icon60@3x.png"
cp web/assets/{alps,coast,surf}.jpg "$app/"
plutil -lint "$app/Info.plist" "$app/PrivacyInfo.xcprivacy"
xcrun --sdk iphoneos swiftc -sdk "$sdk" -target arm64-apple-ios17.0 \
  -swift-version 5 -parse-as-library -O -whole-module-optimization \
  -module-name Kadry -import-objc-header ios/Core.h ios/*.swift \
  target/aarch64-apple-ios/release/libkadry.a -Xlinker -dead_strip \
  -Xlinker -no_adhoc_codesign -o "$app/Kadry"
test -x "$app/Kadry"
xcrun lipo "$app/Kadry" -verify_arch arm64
xcrun vtool -show-build "$app/Kadry" | grep -E 'platform +IOS$'
(cd "$work" && /usr/bin/zip -q -X -r Kadry.ipa Payload)
mv "$work/Kadry.ipa" build/Kadry.ipa
unzip -t build/Kadry.ipa
(cd build && shasum -a 256 Kadry.ipa > Kadry.ipa.sha256)
