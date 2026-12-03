#!/usr/bin/env bash
set -euo pipefail

export PATH="$HOME/.cargo/bin:$PATH"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
CRATE_DIR="$SCRIPT_DIR/manga_core"
OUT_XCFW="$ROOT_DIR/ios/Runner/Rust/MangaCore.xcframework"

echo "Using rustc: $(command -v rustc) ($(rustc --version))"
echo "Using cargo: $(command -v cargo) ($(cargo --version))"

cd "$CRATE_DIR"

cargo rustc --release --lib --crate-type staticlib --target aarch64-apple-ios
cargo rustc --release --lib --crate-type staticlib --target x86_64-apple-ios

rm -rf "$OUT_XCFW"
mkdir -p "$(dirname "$OUT_XCFW")"

xcodebuild -create-xcframework \
  -library "$CRATE_DIR/target/aarch64-apple-ios/release/libmanga_core.a" \
  -headers "$CRATE_DIR/include" \
  -library "$CRATE_DIR/target/x86_64-apple-ios/release/libmanga_core.a" \
  -headers "$CRATE_DIR/include" \
  -output "$OUT_XCFW"

echo "Built $OUT_XCFW successfully."
