#!/bin/zsh
# Makes everything a release needs in build/release. Publishes nothing: the last lines say how.
set -e -o pipefail
cd "$(dirname "$0")"
VERSION=$(sed -nE 's/.*CFBundleShortVersionString<\/key><string>([^<]+)<.*/\1/p' build-app.sh)
NOTES="docs/releases/v$VERSION.md" APP="build/Message Archiver.app" OUT=build/release DMG=build/release/MessageArchiver.dmg
[[ -f "$NOTES" ]] || { echo "Missing release notes: $NOTES"; exit 1; }
DEVID=$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/{print $2; exit}')
[[ -n "$DEVID" ]] || { echo "A release needs a Developer ID Application certificate."; exit 1; }

swift test
UNIVERSAL=1 ./build-app.sh
lipo -archs "$APP/Contents/MacOS/MessageArchiver" | grep -q "x86_64" || { echo "The app is not universal."; exit 1; }
codesign -d --entitlements - "$APP" 2>/dev/null | grep -q get-task-allow && { echo "This is a debug build."; exit 1; }

# Raw bytes, because `strings` skips parts of a program file.
LC_ALL=C grep -rqaE "/Users/|$(id -un)" "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Info.plist" && { echo "The app contains a path or user name from this Mac."; exit 1; }

rm -rf "$OUT" build/dmg; mkdir -p "$OUT" build/dmg
ditto "$APP" "build/dmg/Message Archiver.app"; ln -s /Applications build/dmg/Applications
hdiutil create -volname "Message Archiver" -srcfolder build/dmg -ov -format UDZO "$DMG" >/dev/null
rm -rf build/dmg
codesign --force --timestamp --sign "$DEVID" "$DMG"
# One-time setup, you type the password: xcrun notarytool store-credentials <profile> --apple-id <you> --team-id <team>
PROFILE=${NOTARY_PROFILE:-huddle-notary}
echo "Sending the disk image to Apple to be notarized. This usually takes a few minutes."
xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait | tee build/notary.log
grep -q "status: Accepted" build/notary.log || { echo "Not accepted. See: xcrun notarytool log <id> --keychain-profile $PROFILE"; exit 1; }
xcrun stapler staple -q "$DMG"
xcrun stapler validate -q "$DMG" && spctl -a -t open --context context:primary-signature "$DMG"
cp "$DMG" "$OUT/MessageArchiver-$VERSION.dmg"
(cd "$OUT" && shasum -a 256 *.dmg > SHA256SUMS.txt && cat SHA256SUMS.txt)

echo "\nMessage Archiver $VERSION is ready in $OUT. To publish it:"
echo "  gh release create v$VERSION $OUT/*.dmg $OUT/SHA256SUMS.txt --title \"Message Archiver $VERSION\" --notes-file $NOTES"
