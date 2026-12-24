#!/bin/zsh
# Builds the Mac app with Apple's Command Line Tools alone; Xcode is not needed. Usage: ./build-mac.sh
# Makes build/M3U Loader.app, for both Apple silicon and Intel, and a zip of it to share.
set -e
cd "${0:A:h}"
VERSION=$(cat ../VERSION); MIN=13.0; OUT=build; APP="$OUT/M3U Loader.app"; NAME="M3U Loader"
rm -rf "$APP" "$OUT"/*.zip(N); mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OUT/AppIcon.iconset"

for arch in arm64 x86_64; do
  xcrun swiftc -O -whole-module-optimization -swift-version 5 -parse-as-library -module-name M3ULoader -target $arch-apple-macos$MIN Sources/*.swift -o $OUT/loader-$arch &
  jobs+=($!)
done
for job in $jobs; do wait $job; done
lipo -create $OUT/loader-arm64 $OUT/loader-x86_64 -output "$APP/Contents/MacOS/$NAME"; rm $OUT/loader-*

sed -e "s/\$(EXECUTABLE_NAME)/$NAME/" -e 's/$(PRODUCT_BUNDLE_IDENTIFIER)/app.m3uloader/' -e "s/\$(MARKETING_VERSION)/$VERSION/" -e "s/\$(CURRENT_PROJECT_VERSION)/$VERSION/" Info.plist > "$APP/Contents/Info.plist"
plutil -insert CFBundleIconFile -string AppIcon "$APP/Contents/Info.plist"
plutil -insert LSMinimumSystemVersion -string $MIN "$APP/Contents/Info.plist"
for key in UIBackgroundModes UILaunchScreen UIApplicationSceneManifest UISupportedInterfaceOrientations "UISupportedInterfaceOrientations~ipad" LSSupportsOpeningDocumentsInPlace; do plutil -remove "$key" "$APP/Contents/Info.plist"; done
icons=Resources/Assets.xcassets/AppIcon.appiconset
for size in 16 32 128 256 512; do cp $icons/icon-mac-$size.png $OUT/AppIcon.iconset/icon_${size}x$size.png; cp $icons/icon-mac-$((size * 2)).png $OUT/AppIcon.iconset/icon_${size}x$size@2x.png; done
iconutil -c icns $OUT/AppIcon.iconset -o "$APP/Contents/Resources/AppIcon.icns"; rm -r $OUT/AppIcon.iconset

codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
ditto -c -k --norsrc --noextattr --keepParent "$APP" $OUT/M3U-Loader-mac.zip
echo "Made $APP and $OUT/M3U-Loader-mac.zip, version $VERSION"
