#!/bin/bash
# Build PadMod.framework (arm64, iOS 16+).
# Linux: set IOS_SDK to an iPhoneOS SDK and have clang + ld64.lld available.
# macOS: uses the Xcode iPhoneOS SDK.
set -euo pipefail
cd "$(dirname "$0")"

if [ -z "${IOS_SDK:-}" ] && command -v xcrun >/dev/null 2>&1; then
  IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
fi
: "${IOS_SDK:?set IOS_SDK to an iPhoneOS SDK path}"
CLANG="${CLANG:-clang}"
OUT="build/PadMod.framework"
mkdir -p "$OUT" build

cargo build --manifest-path rust/Cargo.toml --release --target aarch64-apple-ios
CORE="rust/target/aarch64-apple-ios/release/libpadcore.a"

"$CLANG" -x objective-c++ -target arm64-apple-ios16.0 -isysroot "$IOS_SDK" \
  -Oz -fobjc-arc -fvisibility=hidden -c objc/PadMod.mm -o build/PadMod.o

LINK_FLAGS=(-target arm64-apple-ios16.0 -isysroot "$IOS_SDK" -shared
  -Wl,-arch,arm64 -Wl,-platform_version,ios,16.0,16.5
  -Wl,-install_name,@rpath/PadMod.framework/PadMod
  -Wl,-dead_strip -Wl,-exported_symbols_list,objc/exports.txt
  -framework Foundation -framework UIKit -framework CoreGraphics -framework QuartzCore -lc++)
if [ "$(uname)" = "Linux" ]; then
  ln -sf "$(command -v ld64.lld || command -v ld64.lld-23)" /tmp/ld64.lld
  LINK_FLAGS+=(-fuse-ld=/tmp/ld64.lld)
fi
"$CLANG" "${LINK_FLAGS[@]}" -o "$OUT/PadMod" build/PadMod.o "$CORE"

if command -v llvm-strip >/dev/null 2>&1; then
  llvm-strip -x "$OUT/PadMod"
elif command -v llvm-strip-23 >/dev/null 2>&1; then
  llvm-strip-23 -x "$OUT/PadMod"
fi
cp objc/Info.plist "$OUT/Info.plist"
mkdir -p "$OUT/MenuIconFrames"
python3 - "$OUT/MenuIconFrames" <<'PYEOF'
import base64, pathlib, sys
out = pathlib.Path(sys.argv[1])
for f in sorted(pathlib.Path("objc/MenuIconFrames").glob("*.png.b64")):
    (out / f.name[:-4]).write_bytes(base64.b64decode(f.read_text()))
PYEOF
ls -lh "$OUT/PadMod"
