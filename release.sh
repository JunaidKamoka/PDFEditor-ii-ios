#!/bin/bash
# One-command release build: ensures MuPDF slices + xcframework, archives, exports.
# Usage:  ./release.sh            # development .ipa (installs on registered devices)
#         ./release.sh appstore   # App Store .ipa (then upload via Transporter/altool)
set -euo pipefail
cd "$(dirname "$0")"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer

METHOD="${1:-development}"
PLIST="dist/ExportOptions-development.plist"
[ "$METHOD" = "appstore" ] && PLIST="dist/ExportOptions-appstore.plist"

# 1) Build MuPDF slices if missing, then (re)build the xcframework.
[ -f mupdf/build/ios-arm64/libmupdf.a ]     || ./build-ios-device.sh
[ -f mupdf/build/ios-sim-arm64/libmupdf.a ] || ./build-ios.sh
mkdir -p /tmp/xcf/dev /tmp/xcf/sim
libtool -static -o /tmp/xcf/dev/libmupdf.a mupdf/build/ios-arm64/libmupdf.a     mupdf/build/ios-arm64/libmupdf-third.a
libtool -static -o /tmp/xcf/sim/libmupdf.a mupdf/build/ios-sim-arm64/libmupdf.a mupdf/build/ios-sim-arm64/libmupdf-third.a
rm -rf Vendor/MuPDF.xcframework
xcodebuild -create-xcframework \
  -library /tmp/xcf/dev/libmupdf.a -headers mupdf/include \
  -library /tmp/xcf/sim/libmupdf.a -headers mupdf/include \
  -output Vendor/MuPDF.xcframework >/dev/null

# 2) Regenerate the project and archive in Release.
xcodegen generate >/dev/null
rm -rf build/PDFEditor.xcarchive
xcodebuild -project PDFEditor.xcodeproj -scheme PDFEditor -sdk iphoneos -configuration Release \
  -archivePath build/PDFEditor.xcarchive archive -allowProvisioningUpdates

# 3) Export the .ipa.
rm -rf dist/export
xcodebuild -exportArchive -archivePath build/PDFEditor.xcarchive \
  -exportOptionsPlist "$PLIST" -exportPath dist/export -allowProvisioningUpdates

echo ">>> Done. IPA:"; ls -lh dist/export/*.ipa
