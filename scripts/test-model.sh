#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cargo rustc --locked --lib --release --crate-type staticlib
mkdir -p build
work="$(mktemp -d "$PWD/build/test.XXXXXXXX")"
swiftc -swift-version 5 -parse-as-library -D MOCK_LIBRARY \
  -target "$(uname -m)-apple-macosx14.0" -import-objc-header ios/Core.h \
  ios/ReviewModel.swift tests/MockLibrary.swift target/release/libkadry.a \
  -o "$work/check"
(cd "$work" && ./check)
swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
  ios/PhotoFrame.swift tests/FrameCheck.swift -o "$work/check-frames"
"$work/check-frames"
