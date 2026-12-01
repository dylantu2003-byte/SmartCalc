#!/bin/bash
# Builds an unsigned SmartCalc.ipa: the iPhone app with the Apple Watch app inside it.
# A sideloading tool such as Sideloadly signs it with your own Apple ID when it installs it.
set -euo pipefail

OUT=build/Device
IPA_DIR=build/ipa
mkdir -p "$IPA_DIR"

build() {
  local scheme="$1" destination="$2" log="$3"
  if ! xcodebuild -project SmartCalc.xcodeproj -scheme "$scheme" -configuration Release \
      -destination "$destination" -derivedDataPath "$OUT" \
      CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
      build > "$log" 2>&1; then
    echo "::error::Building $scheme for a real device failed"
    grep -E "error:" "$log" | sort -u | head -50
    exit 1
  fi
  echo "Built $scheme for $destination"
}

build SmartCalc 'generic/platform=watchOS' build/ipa-watch.log
build SmartCalcPhone 'generic/platform=iOS' build/ipa-phone.log

PHONE_APP="$OUT/Build/Products/Release-iphoneos/SmartCalcPhone.app"
WATCH_APP="$OUT/Build/Products/Release-watchos/SmartCalc.app"
APP="$IPA_DIR/Payload/SmartCalc.app"

rm -rf "$IPA_DIR/Payload" "$IPA_DIR/SmartCalc.ipa"
mkdir -p "$IPA_DIR/Payload"
cp -R "$PHONE_APP" "$APP"
mkdir -p "$APP/Watch"
cp -R "$WATCH_APP" "$APP/Watch/SmartCalc.app"

# Inside an iPhone app, the watch app is a companion app rather than a watch-only one.
PHONE_ID=$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$APP/Info.plist")
WATCH_PLIST="$APP/Watch/SmartCalc.app/Info.plist"
/usr/libexec/PlistBuddy -c "Delete :WKWatchOnly" "$WATCH_PLIST" || true
/usr/libexec/PlistBuddy -c "Add :WKCompanionAppBundleIdentifier string $PHONE_ID" "$WATCH_PLIST"
/usr/libexec/PlistBuddy -c "Add :WKRunsIndependentlyOfCompanionApp bool true" "$WATCH_PLIST"

(cd "$IPA_DIR" && zip -qry SmartCalc.ipa Payload)

echo "iPhone app:  $PHONE_ID"
echo "Watch app:   $(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$WATCH_PLIST")"
echo "Watch binary: $(lipo -info "$APP/Watch/SmartCalc.app/SmartCalc" 2>&1)"
ls -la "$IPA_DIR/SmartCalc.ipa"
