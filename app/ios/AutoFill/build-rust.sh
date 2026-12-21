#!/bin/sh
# The extension's own copy of the Rust library (app/rust, with src/ext_ffi.rs), built
# before its Swift is compiled: the app's copy is linked into the app, which an
# extension cannot use. Xcode runs this from the AutoFill target's first build phase.
set -eu
export PATH="$HOME/.cargo/bin:$PATH"
case "${PLATFORM_NAME:-iphoneos}" in
  iphonesimulator) target=aarch64-apple-ios-sim ;;
  *) target=aarch64-apple-ios ;;
esac
case "${CONFIGURATION:-Release}" in
  Debug) flags=""; dir=debug ;;
  *) flags="--release"; dir=release ;;
esac
cd "$SRCROOT/../rust"
# shellcheck disable=SC2086 # $flags is empty or one word
cargo build --lib --locked --target "$target" $flags
mkdir -p "$BUILT_PRODUCTS_DIR"
cp "target/$target/$dir/librust_lib_cozysafe.a" "$BUILT_PRODUCTS_DIR/libcozysafe_autofill.a"
