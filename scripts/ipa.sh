#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "$PWD/.build-lens.XXXXXX")"
dest="$PWD/dist"
mkdir -p "$dest" "$work/Payload"
xcodebuild -version
xcodebuild -project Lens.xcodeproj -scheme Lens -configuration Release \
  -destination 'generic/platform=iOS' -sdk iphoneos -derivedDataPath "$work/DerivedData" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" COMPILER_INDEX_STORE_ENABLE=NO ONLY_ACTIVE_ARCH=NO build
app="$work/DerivedData/Build/Products/Release-iphoneos/Lens.app"
for name in Lens Info.plist PrivacyInfo.xcprivacy Capture.js Tools/Observe.js Tools/Traffic.js Tools/GameLog.js Tools/Blur.js Tools/Standalone.js Tools/Status.js Tools/Health.js Tools/Storage.js Tools/SiteAssets.js Tools/Modules.js Tools/Workbench.js Tools/Outline/manifest.json Tools/Outline/outline.css Inspector/index.html Inspector/inspector.js Inspector/style.css Assets.car; do
  test -s "$app/$name" || { echo "Missing bundle resource $name"; exit 1; }
done
plutil -lint "$app/Info.plist"
test "$(plutil -extract NSAppTransportSecurity.NSAllowsArbitraryLoadsInWebContent raw -o - "$app/Info.plist")" = true
test "$(plutil -extract CFBundleExecutable raw -o - "$app/Info.plist")" = Lens
xcrun lipo "$app/Lens" -verify_arch arm64
if codesign -d "$app" 2>/dev/null || test -e "$app/embedded.mobileprovision" || test -d "$app/_CodeSignature"; then
  echo "Unexpected signature or profile in the development build."
  exit 1
fi
ditto "$app" "$work/Payload/Lens.app"
(cd "$work" && /usr/bin/zip -qry Lens-unsigned.ipa Payload)
mv "$work/Lens-unsigned.ipa" "$dest/"
cd "$dest"
unzip -tq Lens-unsigned.ipa
shasum -a 256 Lens-unsigned.ipa | tee Lens-unsigned.ipa.sha256
