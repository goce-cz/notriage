#!/bin/sh
# Builds the menu bar app in release mode and assembles build/Notriage.app (no Xcode needed).
# Run the result with:  open build/Notriage.app            (live, needs `gh auth login`)
#                       open build/Notriage.app --args --demo
set -eu
cd "$(dirname "$0")/.."

VERSION=0.1.0
BUNDLE_ID=cz.goce.notriage
APP=build/Notriage.app

swift build -c release --product NotriageApp
BIN="$(swift build -c release --show-bin-path)/NotriageApp"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Notriage"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Notriage</string>
  <key>CFBundleDisplayName</key><string>Notriage</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleExecutable</key><string>Notriage</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF
printf 'APPL????' > "$APP/Contents/PkgInfo"

codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
codesign --verify "$APP"
echo "$(pwd)/$APP"
