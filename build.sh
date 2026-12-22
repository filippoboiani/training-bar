#!/bin/bash
# Builds build/Training Bar.app (Apple silicon and Intel) and build/TrainingBar.zip.
# Needs macOS 14 or later and the Xcode command line tools (xcode-select --install).
set -eu
cd "$(dirname "$0")"
APP="build/Training Bar.app"
rm -rf "$APP" build/TrainingBar.zip
mkdir -p "$APP/Contents/MacOS"
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos14" Sources/*.swift -o "build/TrainingBar-$arch"
done
lipo -create build/TrainingBar-arm64 build/TrainingBar-x86_64 -output "$APP/Contents/MacOS/TrainingBar"
rm build/TrainingBar-arm64 build/TrainingBar-x86_64
"$APP/Contents/MacOS/TrainingBar" --selftest
cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Training Bar</string>
  <key>CFBundleDisplayName</key><string>Training Bar</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID:-local.training-bar}</string>
  <key>CFBundleExecutable</key><string>TrainingBar</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
</dict></plist>
PL
# Ad-hoc signature. To share without the Gatekeeper warning, sign with a Developer ID and notarize (see README).
codesign --force --sign "${SIGN_ID:--}" --options runtime "$APP"
ditto -c -k --keepParent "$APP" build/TrainingBar.zip
echo "Built $APP and build/TrainingBar.zip"
