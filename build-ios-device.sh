#!/bin/bash
# Cross-compile libmupdf for a real iOS device (arm64, iphoneos platform).
# Produces: mupdf/build/ios-arm64/libmupdf.a and libmupdf-third.a
set -euo pipefail

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

MIN_IOS=15.0
SDK_PATH="$(xcrun --sdk iphoneos --show-sdk-path)"
TARGET="arm64-apple-ios${MIN_IOS}"
OUT="build/ios-arm64"

cd "$(dirname "$0")/mupdf"
JOBS="$(sysctl -n hw.ncpu)"

echo ">>> SDK:    $SDK_PATH"
echo ">>> TARGET: $TARGET   OUT: $OUT  (jobs=$JOBS)"

# Clean the slice so every fitz object picks up the OCR defines (changing
# USE_TESSERACT does not invalidate stale .o files — see build-ios.sh).
rm -rf "$OUT"

# USE_TESSERACT/USE_LEPTONICA compile Tesseract + Leptonica for the OCR tool.
make -j"$JOBS" libs \
  build=release \
  OS=Darwin \
  OUT="$OUT" \
  ARCHFLAGS="-arch arm64" \
  CC="clang" \
  CXX="clang++" \
  XCFLAGS="-target ${TARGET} -isysroot ${SDK_PATH} -arch arm64 -miphoneos-version-min=${MIN_IOS} -fvisibility=hidden -DTARGET_OS_IPHONE=1" \
  USE_TESSERACT=yes \
  USE_LEPTONICA=yes \
  HAVE_LIBCRYPTO=no \
  HAVE_GLUT=no \
  HAVE_X11=no \
  HAVE_PTHREAD=yes \
  verbose=no

echo ">>> DONE. Artifacts:"
ls -lh "$OUT"/libmupdf*.a
