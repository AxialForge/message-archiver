#!/bin/zsh
# Builds "build/Message Archiver.app". Set UNIVERSAL=1 to include Intel Macs.
set -e -o pipefail
cd "$(dirname "$0")"
# Its own scratch folder, so it can run next to `swift test`.
FLAGS=(-c release --product MessageArchiverApp --scratch-path .build/app)
[[ -n "$UNIVERSAL" ]] && FLAGS+=(--arch arm64 --arch x86_64)
swift build "${FLAGS[@]}"
BIN=$(swift build "${FLAGS[@]}" --show-bin-path)
APP="build/Message Archiver.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MessageArchiverApp" "$APP/Contents/MacOS/MessageArchiver"
# The debug symbols name every source file with its full path, which has the builder's user name in it.
strip -S "$APP/Contents/MacOS/MessageArchiver"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The licenses of everything inside. The app shows this file from its Help menu.
{
  echo "Message Archiver\n"; cat LICENSE
  echo "\n\nSQLCipher\n"; cat Sources/CSQLCipher/LICENSE.md
  for NAME in swift-crypto swift-asn1; do
    for FILE in .build/app/checkouts/$NAME/(LICENSE|NOTICE).txt; do echo "\n\n$NAME, ${FILE:t:r}\n"; cat "$FILE"; done
  done
} > "$APP/Contents/Resources/Licenses.txt"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Message Archiver</string>
  <key>CFBundleIdentifier</key><string>io.github.axialforge.message-archiver</string>
  <key>CFBundleExecutable</key><string>MessageArchiver</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.10.3</string>
  <key>CFBundleVersion</key><string>8</string>
  <key>LSUIElement</key><true/>
  <key>NSHumanReadableCopyright</key><string>© 2026 AxialForge</string>
  <key>LSMinimumSystemVersion</key><string>14.4</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSContactsUsageDescription</key><string>Shows names instead of phone numbers. Contacts are never stored in the archive or sent anywhere.</string>
</dict></plist>
PLIST
# Always the same identity: macOS ties Full Disk Access and the Keychain item to it.
ID=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}')
[[ -z "$ID" ]] && echo "No Developer ID found: signing ad hoc. Full Disk Access must be granted again after every build."
# Notarizing needs a timestamp from Apple.
STAMP=(); [[ -n "$UNIVERSAL" ]] && STAMP=(--timestamp)
codesign --force "${STAMP[@]}" --options runtime --entitlements Config/App.entitlements --sign "${ID:--}" "$APP"
echo "Built $APP"
