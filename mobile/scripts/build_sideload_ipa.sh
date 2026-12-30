#!/usr/bin/env bash
# Builds an IPA for sideloading tools such as SideStore, which sign it with a personal Apple ID.
# Runs on macOS, from any directory, after the dependencies and the generated code are in place.
set -euo pipefail

BUNDLE_ID="${SIDELOAD_BUNDLE_ID:-app.immich.multiaccount}"
GROUP_ID="${SIDELOAD_GROUP_ID:-group.app.immich.multiaccount}"
APP_NAME="${SIDELOAD_APP_NAME:-Immich Multi}"

cd "$(dirname "$0")/.."

# A separate bundle ID lets this app sit next to the one from the App Store
cat > ios/Signing.local.xcconfig <<EOF
IMMICH_BUNDLE_ID_PROD = $BUNDLE_ID
IMMICH_GROUP_ID = $GROUP_ID
EOF

# There is nobody to confirm the Swift macros in CI
defaults write com.apple.dt.Xcode IDESkipMacroFingerprintValidation -bool YES

flutter build ios --release --no-codesign

out="$PWD/build/sideload"
app="$out/Payload/Runner.app"
rm -rf "$out"
mkdir -p "$out/Payload"
cp -R build/ios/iphoneos/Runner.app "$app"

# Each extension takes up one of the 10 App IDs that a free Apple ID can register
rm -rf "$app/PlugIns"
/usr/libexec/PlistBuddy -c "Set :CFBundleDisplayName $APP_NAME" "$app/Info.plist"

# Sideloading tools read the wanted app group from the existing signature, so an ad-hoc one is needed
cat > "$out/entitlements.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>com.apple.security.application-groups</key>
  <array><string>$GROUP_ID</string></array>
</dict>
</plist>
EOF
find "$app/Frameworks" -maxdepth 1 \( -name '*.framework' -o -name '*.dylib' \) -exec codesign --force --sign - {} \;
codesign --force --sign - --entitlements "$out/entitlements.plist" "$app"

(cd "$out" && zip -qry ImmichMulti.ipa Payload)
echo "Built $out/ImmichMulti.ipa"
