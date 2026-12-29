#!/usr/bin/env bash
# ImageRenderer needs a working Metal device. Run on a Mac with a GPU.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
work="$(mktemp -d "$PWD/build/frames.XXXXXXXX")"
swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx14.0" \
  ios/PhotoFrame.swift tests/FrameCheck.swift -o "$work/check-frames"
"$work/check-frames"
