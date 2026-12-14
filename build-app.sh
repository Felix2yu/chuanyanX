#!/bin/bash
set -e

echo "Building 传言 app bundle..."

# Build the executable. `-disable-sandbox` is required for the @Observable macro
# plugin when building under a restricted (sandboxed) SwiftPM environment.
swift build -c release -Xswiftc -disable-sandbox

# Create app bundle structure. Finder / Dock / 通知设置 display the bundle's directory name,
# so the bundle is named 传言.app while the executables inside keep their ASCII names.
APP_NAME="chuanyanX"
APP_BUNDLE="传言.app"
BUILD_DIR=".build/release"

rm -rf "$BUILD_DIR/$APP_BUNDLE"
# 旧包名的产物一并清掉，否则 .build/release/*.app 通配会把两份应用都传上去。
rm -rf "$BUILD_DIR/${APP_NAME}.app"
mkdir -p "$BUILD_DIR/$APP_BUNDLE/Contents/MacOS"
mkdir -p "$BUILD_DIR/$APP_BUNDLE/Contents/Resources"

# Copy executables. `chuanyanX` is the menu-bar GUI (and `serve` daemon); `chuanyanxctl` is the
# auth/sync/init command line tool shipped alongside it inside the bundle.
cp "$BUILD_DIR/$APP_NAME" "$BUILD_DIR/$APP_BUNDLE/Contents/MacOS/"
cp "$BUILD_DIR/chuanyanxctl" "$BUILD_DIR/$APP_BUNDLE/Contents/MacOS/"

# Copy Info.plist
cp "Resources/Info.plist" "$BUILD_DIR/$APP_BUNDLE/Contents/"

# Copy icon
cp "Resources/chuanyanX.icns" "$BUILD_DIR/$APP_BUNDLE/Contents/Resources/"

# Copy InfoPlist.strings localizations: macOS shows the localized CFBundleDisplayName in the
# menu-bar app menu and About panel, and falls back to the bundle name above everywhere else.
for lproj in Resources/*.lproj; do
    [ -d "$lproj" ] || continue
    cp -R "$lproj" "$BUILD_DIR/$APP_BUNDLE/Contents/Resources/"
    echo "Bundled localization: $(basename "$lproj")"
done

# Copy SwiftPM resource bundles (Localizable.xcstrings compiles into ChuanyanXCore's bundle;
# without it the app has no translation tables and every string falls back to Chinese).
for bundle in "$BUILD_DIR"/*.bundle; do
    [ -d "$bundle" ] || continue
    rm -rf "$BUILD_DIR/$APP_BUNDLE/Contents/Resources/$(basename "$bundle")"
    cp -R "$bundle" "$BUILD_DIR/$APP_BUNDLE/Contents/Resources/"
    echo "Bundled resources: $(basename "$bundle")"
done

# Ad-hoc sign the app bundle (required for notifications to work)
echo "Signing app bundle..."
codesign --force --deep --sign - "$BUILD_DIR/$APP_BUNDLE"

echo "✅ App bundle created at: $BUILD_DIR/$APP_BUNDLE"
echo ""
echo "To install:"
echo "  sudo cp -r $BUILD_DIR/$APP_BUNDLE /Applications/"
echo ""
echo "To run as a Dock app (opens the notification history window):"
echo "  open $BUILD_DIR/$APP_BUNDLE"
echo ""
echo "To run as a background service (menu bar only, no Dock icon):"
echo "  $BUILD_DIR/$APP_BUNDLE/Contents/MacOS/$APP_NAME serve"
echo ""
echo "The command line tool lives next to it:"
echo "  $BUILD_DIR/$APP_BUNDLE/Contents/MacOS/chuanyanxctl auth list"
