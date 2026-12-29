#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cargo rustc --locked --release --target wasm32-unknown-unknown --lib --crate-type cdylib
mkdir -p dist
cp -R web/. dist/
cp target/wasm32-unknown-unknown/release/kadry.wasm dist/
# Include the scope to isolate project caches hosted under the same Pages domain.
node scripts/cache.mjs
touch dist/.nojekyll
