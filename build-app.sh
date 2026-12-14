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

# Sign the app bundle (required for notifications to work).
#
# A stable signing identity matters beyond Gatekeeper: the keychain records the app's
# designated requirement when a token is stored, and matches it again on every read.
# Ad-hoc signatures have no identity, so their requirement degrades to `cdhash H"…"` —
# a hash of the binary that changes on every build. That is why reinstalling used to
# trigger a fresh "allow access to your keychain" prompt each time.
#
# tools/signing/bootstrap-identity.sh creates a local self-signed code-signing cert;
# signing with it yields `identifier "im.yufei.chuanyan" and certificate root = H"…"`,
# which survives rebuilds. CI has no such keychain and falls back to ad-hoc.
SIGN_IDENTITY="${CHUANYANX_SIGN_IDENTITY:-ChuanyanX Local Signing}"
SIGN_KEYCHAIN="${CHUANYANX_SIGN_KEYCHAIN:-$HOME/Library/Keychains/chuanyanx-signing.keychain-db}"
SIGN_PASS_FILE="${CHUANYANX_SIGN_PASS_FILE:-$HOME/.local/state/chuanyanx/signing-keychain.pass}"

echo "Signing app bundle..."
SIGN_ARGS=(--force --deep)
if security find-identity -p codesigning "$SIGN_KEYCHAIN" 2>/dev/null | grep -qF "\"$SIGN_IDENTITY\""; then
    if [ -r "$SIGN_PASS_FILE" ]; then
        security unlock-keychain -p "$(cat "$SIGN_PASS_FILE")" "$SIGN_KEYCHAIN" >/dev/null 2>&1 || true
    fi
    SIGN_ARGS+=(--sign "$SIGN_IDENTITY" --keychain "$SIGN_KEYCHAIN")
    echo "  identity: $SIGN_IDENTITY (stable — keychain authorization survives rebuilds)"
else
    SIGN_ARGS+=(--sign -)
    cat <<'WARN'
  [!] 没有找到固定签名身份「ChuanyanX Local Signing」，改用 ad-hoc 签名。
      ad-hoc 每次构建的签名指纹都不同，安装后钥匙串会反复要求授权令牌访问。
      执行一次 tools/signing/bootstrap-identity.sh 即可消除（详见 docs/signing.md）。
WARN
fi
codesign "${SIGN_ARGS[@]}" "$BUILD_DIR/$APP_BUNDLE"
codesign --verify --deep --strict "$BUILD_DIR/$APP_BUNDLE"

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
