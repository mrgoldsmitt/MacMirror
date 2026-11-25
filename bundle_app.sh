#!/bin/zsh
set -euo pipefail

PROJECT_DIR="/Users/mrgoldsmitt/Projekte/MacMirror"
cd "$PROJECT_DIR"

echo "Building SMARTMirrorNative (Release arm64)..."
swift build -c release

APP_BUNDLE="$PROJECT_DIR/SMART Mirror Native.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
FRAMEWORKS_DIR="$CONTENTS_DIR/Frameworks"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR"

BIN_PATH="$(swift build -c release --show-bin-path)"
cp "$BIN_PATH/SMARTMirrorNative" "$MACOS_DIR/SMARTMirrorNative"
chmod +x "$MACOS_DIR/SMARTMirrorNative"

WEBRTC_SRC=""
if [ -d "$BIN_PATH/WebRTC.framework" ]; then
    WEBRTC_SRC="$BIN_PATH/WebRTC.framework"
elif [ -d "$PROJECT_DIR/.build/artifacts/webrtc/WebRTC/WebRTC.xcframework/macos-x86_64_arm64/WebRTC.framework" ]; then
    WEBRTC_SRC="$PROJECT_DIR/.build/artifacts/webrtc/WebRTC/WebRTC.xcframework/macos-x86_64_arm64/WebRTC.framework"
fi

if [ -n "$WEBRTC_SRC" ]; then
    echo "Embedding WebRTC.framework from $WEBRTC_SRC..."
    cp -R "$WEBRTC_SRC" "$FRAMEWORKS_DIR/"
    install_name_tool -add_rpath @executable_path/../Frameworks "$MACOS_DIR/SMARTMirrorNative" 2>/dev/null || true
else
    echo "ERROR: WebRTC.framework not found!" >&2
    exit 1
fi

if [ -d "$BIN_PATH/MacMirror_MacMirror.bundle" ]; then
    cp -R "$BIN_PATH/MacMirror_MacMirror.bundle" "$RESOURCES_DIR/"
fi

cp "$PROJECT_DIR/Sources/MacMirror/Resources/Assets/app-macos.icns" "$RESOURCES_DIR/app-macos.icns"

cat > "$CONTENTS_DIR/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>de</string>
    <key>CFBundleDisplayName</key>
    <string>SMART Mirror Native</string>
    <key>CFBundleExecutable</key>
    <string>SMARTMirrorNative</string>
    <key>CFBundleIconFile</key>
    <string>app-macos.icns</string>
    <key>CFBundleIdentifier</key>
    <string>com.smarttech.smartmirrorapp.native</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>SMART Mirror Native</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>2.49.1</string>
    <key>CFBundleVersion</key>
    <string>50573.1</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSCameraUsageDescription</key>
    <string>SMART Mirror Native benötigt Kamerazugriff für die Bild-in-Bild-Moderatorenansicht.</string>
    <key>NSMicrophoneUsageDescription</key>
    <string>SMART Mirror Native benötigt Mikrofonzugriff für die Audioübertragung an das SMART Board.</string>
    <key>NSScreenCaptureUsageDescription</key>
    <string>SMART Mirror Native nutzt ScreenCaptureKit, um deinen Bildschirm oder einzelne Fenster mit 60 FPS und Systemaudio zu teilen.</string>
    <key>NSLocalNetworkUsageDescription</key>
    <string>SMART Mirror Native sucht über Bonjour (_montage._tcp.local.) nach SMART Boards im lokalen Netzwerk.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_montage._tcp</string>
    </array>
</dict>
</plist>
EOF

codesign --force --deep --sign - "$FRAMEWORKS_DIR/WebRTC.framework"
codesign --force --deep --sign - "$APP_BUNDLE"
echo "Successfully built and signed: $APP_BUNDLE"
file "$MACOS_DIR/SMARTMirrorNative"
otool -L "$MACOS_DIR/SMARTMirrorNative"

# Build installable DMG with /Applications drag-and-drop symlink
DMG_STAGING="$PROJECT_DIR/.dmg_staging"
DMG_PATH="$PROJECT_DIR/SMART-Mirror-Native-macOS-arm64.dmg"

rm -rf "$DMG_STAGING" "$DMG_PATH"
mkdir -p "$DMG_STAGING"
cp -R "$APP_BUNDLE" "$DMG_STAGING/"
ln -s /Applications "$DMG_STAGING/Applications"

echo "Creating installable DMG at $DMG_PATH..."
hdiutil create \
    -volname "SMART Mirror Native" \
    -srcfolder "$DMG_STAGING" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

rm -rf "$DMG_STAGING"
echo "Successfully created DMG: $DMG_PATH"
ls -lh "$DMG_PATH"

