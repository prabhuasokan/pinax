#!/bin/zsh
# Builds Tape.app from main.swift and installs it to ~/Applications.
# It is assembled and signed outside ~/Documents because files there pick up
# extended attributes that codesign rejects.
set -euo pipefail
cd "$(dirname "$0")"
WORK="$(mktemp -d)"
APP="$WORK/Tape.app"
DEST="$HOME/Applications/Tape.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -O -swift-version 5 -target "$(uname -m)-apple-macos14" -parse-as-library main.swift -o "$APP/Contents/MacOS/Tape"
swift icon.swift "$WORK/Tape.iconset"
iconutil -c icns "$WORK/Tape.iconset" -o "$APP/Contents/Resources/Tape.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleExecutable</key><string>Tape</string>
	<key>CFBundleIdentifier</key><string>com.prabhuasokan.tape</string>
	<key>CFBundleName</key><string>Tape</string>
	<key>CFBundleIconFile</key><string>Tape</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>1.0</string>
	<key>CFBundleVersion</key><string>1</string>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>LSApplicationCategoryType</key><string>public.app-category.music</string>
	<key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST
xattr -cr "$APP"
codesign --force --sign - "$APP"
mkdir -p "$HOME/Applications"
rm -rf "$DEST"
cp -R "$APP" "$DEST"
rm -rf "$WORK"
echo "Installed $DEST"
