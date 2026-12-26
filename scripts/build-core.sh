#!/bin/sh
# Builds the Rust core as build/lib/libst.a (and macst-cli).
#   scripts/build-core.sh              this Mac's architecture
#   PROFILE=quick scripts/build-core.sh  the same, in seconds, and a little slower to run
#   UNIVERSAL=1 scripts/build-core.sh  Apple silicon and Intel
set -e
cd "$(dirname "$0")/.."
export MACOSX_DEPLOYMENT_TARGET=26.0
mkdir -p build/lib build/bin
if [ -n "$UNIVERSAL" ]; then
    for t in aarch64-apple-darwin x86_64-apple-darwin; do cargo build --release --target $t -p st-ffi -p macst-cli; done
    lipo -create target/aarch64-apple-darwin/release/libst.a target/x86_64-apple-darwin/release/libst.a -output build/lib/libst.new
    lipo -create target/aarch64-apple-darwin/release/macst-cli target/x86_64-apple-darwin/release/macst-cli -output build/bin/macst-cli
else
    PROFILE=${PROFILE:-release}
    cargo build --profile "$PROFILE" -p st-ffi -p macst-cli
    cp "target/$PROFILE/libst.a" build/lib/libst.new
    cp "target/$PROFILE/macst-cli" build/bin/
fi
# SwiftPM doesn't notice when a library it links changes, so make it link again.
if cmp -s build/lib/libst.new build/lib/libst.a; then
    rm build/lib/libst.new
else
    mv build/lib/libst.new build/lib/libst.a
    rm -f .build/out/Products/*/MacST .build/out/Products/*/macst-mcp
    rm -rf .build/out/Products/*/*.xctest
fi
