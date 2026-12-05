#!/bin/bash
# 在 macOS runner 上把 test_dylib.m 编成 arm64 iOS dylib
set -euo pipefail
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
CC="$(xcrun --sdk iphoneos --find clang)"
OUT="${OUT:-RyConsoleTestDylib.dylib}"

"$CC" -dynamiclib \
  -isysroot "$SDK" \
  -arch arm64 \
  -miphoneos-version-min=16.0 \
  -fobjc-arc \
  -fmodules \
  -framework Foundation \
  -framework JavaScriptCore \
  -o "$OUT" \
  test_dylib.m

echo "built $OUT"
file "$OUT"
# 列出依赖，确认只有系统框架（rpath 依赖会导致 dlopen 失败）
otool -L "$OUT"
