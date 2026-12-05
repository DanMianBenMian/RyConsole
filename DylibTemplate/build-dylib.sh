#!/bin/bash
# 在 macOS runner 上把 dylib_template.m 交叉编译成 iOS arm64 dylib
set -euo pipefail
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
CC="$(xcrun --sdk iphoneos --find clang)"
OUT="${OUT:-RyConsoleDylib.dylib}"

"$CC" -dynamiclib \
  -isysroot "$SDK" \
  -arch arm64 \
  -miphoneos-version-min=16.0 \
  -fobjc-arc \
  -fmodules \
  -framework Foundation \
  -framework JavaScriptCore \
  -o "$OUT" \
  dylib_template.m

echo "built $OUT"
file "$OUT"
