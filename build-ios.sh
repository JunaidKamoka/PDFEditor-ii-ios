#!/bin/bash
# Cross-compile libmupdf for the iOS Simulator (arm64).
# Produces: mupdf/build/ios-sim-arm64/libmupdf.a and libmupdf-third.a
set -euo pipefail

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

MIN_IOS=15.0
SDK_PATH="$(xcrun --sdk iphonesimulator --show-sdk-path)"
TARGET="arm64-apple-ios${MIN_IOS}-simulator"
OUT="build/ios-sim-arm64"

cd "$(dirname "$0")/mupdf"

JOBS="$(sysctl -n hw.ncpu)"

echo ">>> SDK:    $SDK_PATH"
echo ">>> TARGET: $TARGET"
echo ">>> OUT:    $OUT  (jobs=$JOBS)"

# Clean the slice so every fitz object picks up the OCR defines. Changing make
# variables (USE_TESSERACT) does NOT invalidate existing .o files, so a stale
# incremental build would silently leave OCR_DISABLED baked in. Always clean.
rm -rf "$OUT"

# ARCHFLAGS is read by Makerules to disable libcrypto on cross builds.
# USE_TESSERACT/USE_LEPTONICA compile Tesseract + Leptonica from thirdparty/ so
# fz_new_pdfocr_writer produces a real searchable text layer (OCR tool).
make -j"$JOBS" libs \
  build=release \
  OS=Darwin \
  OUT="$OUT" \
  ARCHFLAGS="-arch arm64" \
  CC="clang" \
  CXX="clang++" \
  XCFLAGS="-target ${TARGET} -isysroot ${SDK_PATH} -arch arm64 -mios-simulator-version-min=${MIN_IOS} -fvisibility=hidden -DTARGET_OS_IPHONE=1" \
  USE_TESSERACT=yes \
  USE_LEPTONICA=yes \
  HAVE_LIBCRYPTO=no \
  HAVE_GLUT=no \
  HAVE_X11=no \
  HAVE_PTHREAD=yes \
  verbose=no

echo ">>> DONE. Artifacts:"
ls -lh "$OUT"/libmupdf*.a
